//! 手写零依赖 QR Code 编码器（方案 B · v1.4.28）。
//!
//! 覆盖：字节模式（Byte mode, UTF-8）、版本 1~10 自动选择、四档纠错
//! L/M/Q/H、GF(256) Reed–Solomon 纠错、码字交织、功能图案（finder /
//! separator / timing / alignment）、format / version info（BCH）、8 种掩码
//! 及 N1~N4 罚分择优、zigzag 数据放置。
//!
//! 设计红线：**真实编码、可被标准解码器解出**，绝不返回固定/随机/伪造矩阵。
//! 矩阵本身不含 quiet zone（前端绘制时补 4 模块白边），尺寸严格为
//! `4 * version + 17`。表数据经 python-qrcode 权威实现逐项交叉验证。

/// 每块 RS 纠错码字数，`[ecc][version]`；`version = 0` 为占位，版本 1~10 有效。
/// ecc 索引：0=L, 1=M, 2=Q, 3=H（与 C ABI 契约一致）。
const ECC_CODEWORDS_PER_BLOCK: [[usize; 11]; 4] = [
    [0, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18], // L
    [0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26], // M
    [0, 13, 22, 18, 26, 18, 24, 18, 22, 20, 24], // Q
    [0, 17, 28, 22, 16, 22, 28, 26, 26, 24, 28], // H
];

/// RS 纠错块数量，`[ecc][version]`。
const NUM_ERROR_CORRECTION_BLOCKS: [[usize; 11]; 4] = [
    [0, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4], // L
    [0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5], // M
    [0, 1, 1, 2, 2, 4, 4, 6, 6, 8, 8], // Q
    [0, 1, 1, 2, 4, 4, 4, 5, 6, 8, 8], // H
];

/// format info 中的 2-bit ECL 值（ISO/IEC 18004 定义，与 ecc 编号不同）。
const ECC_FORMAT_BITS: [u32; 4] = [1, 0, 3, 2];
const ECC_LABEL: [char; 4] = ['L', 'M', 'Q', 'H'];
const MAX_VERSION: usize = 10;

/// 真实 QR 编码结果；`modules` 为 `size × size` 的 0/1 矩阵，不含 quiet zone。
#[derive(Debug)]
pub struct Qr {
    pub version: usize,
    pub size: usize,
    pub ecc: usize,
    pub modules: Vec<Vec<u8>>,
}

impl Qr {
    /// 序列化为 C ABI 成功 JSON：
    /// `{"ok":true,"version":N,"size":S,"ecc":"L","modules":[[0,1,...],...]}`
    pub fn to_json(&self) -> String {
        let mut s = String::with_capacity(self.size * self.size * 2 + 96);
        s.push_str("{\"ok\":true,\"version\":");
        s.push_str(&self.version.to_string());
        s.push_str(",\"size\":");
        s.push_str(&self.size.to_string());
        s.push_str(",\"ecc\":\"");
        s.push(ECC_LABEL[self.ecc]);
        s.push_str("\",\"modules\":[");
        for (i, row) in self.modules.iter().enumerate() {
            if i > 0 {
                s.push(',');
            }
            s.push('[');
            for (j, &v) in row.iter().enumerate() {
                if j > 0 {
                    s.push(',');
                }
                s.push(if v == 1 { '1' } else { '0' });
            }
            s.push(']');
        }
        s.push_str("]}");
        s
    }
}

// ---------------------------------------------------------------- GF(256) / RS

/// GF(2^8) 乘法，本原多项式 0x11D。用 u32 中间量避免 u8 左移溢出。
fn gf_mul(x: u8, y: u8) -> u8 {
    let (x, y) = (x as u32, y as u32);
    let mut z: u32 = 0;
    for i in (0..8).rev() {
        z = (z << 1) ^ ((z >> 7) * 0x11d);
        z ^= ((y >> i) & 1) * x;
    }
    z as u8
}

/// 生成 `degree` 次 RS 除式 `(x-α^0)(x-α^1)...` 的系数（去掉最高次项）。
fn rs_divisor(degree: usize) -> Vec<u8> {
    let mut result = vec![0u8; degree];
    result[degree - 1] = 1;
    let mut root: u8 = 1;
    for _ in 0..degree {
        for j in 0..degree {
            result[j] = gf_mul(result[j], root);
            if j + 1 < degree {
                result[j] ^= result[j + 1];
            }
        }
        root = gf_mul(root, 0x02);
    }
    result
}

/// 计算 `data` 对 `divisor` 的 RS 余式（即纠错码字）。
fn rs_remainder(data: &[u8], divisor: &[u8]) -> Vec<u8> {
    let mut result = vec![0u8; divisor.len()];
    for &b in data {
        let factor = b ^ result[0];
        result.copy_within(1.., 0);
        *result.last_mut().unwrap() = 0;
        for (i, &d) in divisor.iter().enumerate() {
            result[i] ^= gf_mul(d, factor);
        }
    }
    result
}

// ---------------------------------------------------------------- 容量 / 版本

/// 可用于数据的原始模块总数（含 remainder bits），Nayuki 公式，已与标准表核对。
fn raw_data_modules(version: usize) -> usize {
    let mut result = (16 * version + 128) * version + 64;
    if version >= 2 {
        let num_align = version / 7 + 2;
        result -= (25 * num_align - 10) * num_align - 55;
        if version >= 7 {
            result -= 36;
        }
    }
    result
}

fn total_codewords(version: usize) -> usize {
    raw_data_modules(version) / 8
}

fn data_codewords(version: usize, ecc: usize) -> usize {
    total_codewords(version)
        - ECC_CODEWORDS_PER_BLOCK[ecc][version] * NUM_ERROR_CORRECTION_BLOCKS[ecc][version]
}

/// 字节模式字符计数字段位宽：版本 1~9 为 8 bit，10~40 为 16 bit。
fn char_count_bits(version: usize) -> usize {
    if version <= 9 {
        8
    } else {
        16
    }
}

/// 该版本该纠错等级可容纳的字节数（字节模式）。
fn byte_capacity(version: usize, ecc: usize) -> usize {
    let capacity_bits = data_codewords(version, ecc) * 8;
    (capacity_bits - 4 - char_count_bits(version)) / 8
}

fn choose_version(num_bytes: usize, ecc: usize) -> Option<usize> {
    (1..=MAX_VERSION).find(|&v| num_bytes <= byte_capacity(v, ecc))
}

// ---------------------------------------------------------------- 数据码字

/// 简易 bit 写入器，MSB-first 打包成字节。
struct Bits {
    data: Vec<u8>,
    len: usize,
}

impl Bits {
    fn new() -> Self {
        Bits {
            data: Vec::new(),
            len: 0,
        }
    }

    #[allow(clippy::manual_is_multiple_of)]
    fn put(&mut self, value: u32, count: usize) {
        for k in (0..count).rev() {
            let bit = (value >> k) & 1;
            if self.len % 8 == 0 {
                self.data.push(0);
            }
            if bit == 1 {
                let last = self.data.len() - 1;
                self.data[last] |= 0x80 >> (self.len % 8);
            }
            self.len += 1;
        }
    }
}

/// 生成数据码字：mode(4) + count(8/16) + UTF-8 字节 + terminator + 补齐 +
/// 交替填充 0xEC/0x11，长度恰为 `data_codewords(version, ecc)` 字节。
fn make_data_codewords(bytes: &[u8], version: usize, ecc: usize) -> Vec<u8> {
    let capacity_bits = data_codewords(version, ecc) * 8;
    let mut bw = Bits::new();
    bw.put(0b0100, 4); // 字节模式
    bw.put(bytes.len() as u32, char_count_bits(version));
    for &b in bytes {
        bw.put(b as u32, 8);
    }
    let terminator = 4.min(capacity_bits - bw.len);
    bw.put(0, terminator);
    let pad_to_byte = (8 - bw.len % 8) % 8;
    bw.put(0, pad_to_byte);
    let mut pad = 0xecu8;
    while bw.len < capacity_bits {
        bw.put(pad as u32, 8);
        pad = if pad == 0xec { 0x11 } else { 0xec };
    }
    bw.data
}

/// 分块 → 每块算 RS 纠错 → 按标准交织（先所有块的第 i 个数据码字，再所有块的
/// 第 i 个纠错码字）；短块在前、长块在后。
fn interleaved_codewords(data: &[u8], version: usize, ecc: usize) -> Vec<u8> {
    let raw = total_codewords(version);
    let num_blocks = NUM_ERROR_CORRECTION_BLOCKS[ecc][version];
    let ecc_len = ECC_CODEWORDS_PER_BLOCK[ecc][version];
    let short_total = raw / num_blocks;
    let num_long = raw % num_blocks;
    let num_short = num_blocks - num_long;
    let short_data = short_total - ecc_len;
    let divisor = rs_divisor(ecc_len);

    let mut data_blocks: Vec<Vec<u8>> = Vec::with_capacity(num_blocks);
    let mut ecc_blocks: Vec<Vec<u8>> = Vec::with_capacity(num_blocks);
    let mut k = 0usize;
    for i in 0..num_blocks {
        let dlen = short_data + usize::from(i >= num_short);
        let d = data[k..k + dlen].to_vec();
        k += dlen;
        let e = rs_remainder(&d, &divisor);
        data_blocks.push(d);
        ecc_blocks.push(e);
    }
    debug_assert_eq!(k, data.len());

    let max_data = short_data + usize::from(num_long > 0);
    let mut out = Vec::with_capacity(raw);
    for i in 0..max_data {
        for block in &data_blocks {
            if i < block.len() {
                out.push(block[i]);
            }
        }
    }
    for i in 0..ecc_len {
        for block in &ecc_blocks {
            out.push(block[i]);
        }
    }
    debug_assert_eq!(out.len(), raw);
    out
}

// ---------------------------------------------------------------- 矩阵画布

/// `modules[y][x]`：true = 深色；`function[y][x]`：功能模块（不参与掩码/数据）。
struct Canvas {
    size: usize,
    modules: Vec<Vec<bool>>,
    function: Vec<Vec<bool>>,
}

impl Canvas {
    fn new(size: usize) -> Self {
        Canvas {
            size,
            modules: vec![vec![false; size]; size],
            function: vec![vec![false; size]; size],
        }
    }

    /// `x` = 列，`y` = 行。
    fn set_function(&mut self, x: usize, y: usize, dark: bool) {
        self.modules[y][x] = dark;
        self.function[y][x] = true;
    }
}

fn draw_finder(c: &mut Canvas, x: isize, y: isize) {
    for dy in -4isize..=4 {
        for dx in -4isize..=4 {
            let dist = dx.abs().max(dy.abs());
            let (xx, yy) = (x + dx, y + dy);
            if xx >= 0 && xx < c.size as isize && yy >= 0 && yy < c.size as isize {
                c.set_function(xx as usize, yy as usize, dist != 2 && dist != 4);
            }
        }
    }
}

fn draw_alignment(c: &mut Canvas, x: usize, y: usize) {
    for dy in -2isize..=2 {
        for dx in -2isize..=2 {
            let dist = dx.abs().max(dy.abs());
            let (xx, yy) = ((x as isize + dx) as usize, (y as isize + dy) as usize);
            c.set_function(xx, yy, dist != 1);
        }
    }
}

fn alignment_positions(version: usize, size: usize) -> Vec<usize> {
    if version == 1 {
        return Vec::new();
    }
    let num_align = version / 7 + 2;
    let step = if version == 32 {
        26
    } else {
        (version * 4 + num_align * 2 + 1) / (num_align * 2 - 2) * 2
    };
    let mut result = vec![0usize; num_align];
    result[0] = 6;
    let mut pos = size - 7;
    for i in (1..num_align).rev() {
        result[i] = pos;
        pos -= step;
    }
    result
}

/// 写 15-bit format info（BCH(15,5) + XOR 0x5412），两份拷贝 + 固定黑模块。
fn draw_format_bits(c: &mut Canvas, ecc: usize, mask: usize) {
    let data = (ECC_FORMAT_BITS[ecc] << 3) | mask as u32;
    let mut rem = data;
    for _ in 0..10 {
        rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    }
    let bits = ((data << 10) | rem) ^ 0x5412;
    let get = |i: u32| ((bits >> i) & 1) != 0;
    let size = c.size;
    for i in 0..=5u32 {
        c.set_function(8, i as usize, get(i));
    }
    c.set_function(8, 7, get(6));
    c.set_function(8, 8, get(7));
    c.set_function(7, 8, get(8));
    for i in 9..15u32 {
        c.set_function(14 - i as usize, 8, get(i));
    }
    for i in 0..8u32 {
        c.set_function(size - 1 - i as usize, 8, get(i));
    }
    for i in 8..15u32 {
        c.set_function(8, size - 15 + i as usize, get(i));
    }
    c.set_function(8, size - 8, true); // 固定黑模块 dark module
}

/// 版本 >= 7 写 18-bit version info（BCH(18,6) + 0x1F25）。
fn draw_version_bits(c: &mut Canvas, version: usize) {
    if version < 7 {
        return;
    }
    let mut rem = version as u32;
    for _ in 0..12 {
        rem = (rem << 1) ^ ((rem >> 11) * 0x1f25);
    }
    let bits = ((version as u32) << 12) | rem;
    let size = c.size;
    for i in 0..18u32 {
        let bit = ((bits >> i) & 1) != 0;
        let a = size - 11 + i as usize % 3;
        let b = i as usize / 3;
        c.set_function(a, b, bit);
        c.set_function(b, a, bit);
    }
}

fn draw_function_patterns(c: &mut Canvas, version: usize, ecc: usize) {
    let size = c.size;
    for i in 0..size {
        c.set_function(6, i, i % 2 == 0);
        c.set_function(i, 6, i % 2 == 0);
    }
    draw_finder(c, 3, 3);
    draw_finder(c, size as isize - 4, 3);
    draw_finder(c, 3, size as isize - 4);

    let pos = alignment_positions(version, size);
    let n = pos.len();
    for (i, &py) in pos.iter().enumerate() {
        for (j, &px) in pos.iter().enumerate() {
            // 跳过与三个 finder 角重叠的对齐图案位置。
            let top_left = i == 0 && j == 0;
            let top_right = i == 0 && j == n - 1;
            let bottom_left = i == n - 1 && j == 0;
            if top_left || top_right || bottom_left {
                continue;
            }
            draw_alignment(c, px, py);
        }
    }
    // 先用 dummy mask=0 占位（保留 format 区域），最终掩码选定后再重写真值。
    draw_format_bits(c, ecc, 0);
    draw_version_bits(c, version);
}

/// zigzag 放置码字位；非功能模块依次填，跳过功能模块；remainder bits 保持 0。
fn draw_codewords(c: &mut Canvas, codewords: &[u8]) {
    let size = c.size;
    let total_bits = codewords.len() * 8;
    let mut i = 0usize;
    let mut right: isize = size as isize - 1;
    while right >= 1 {
        if right == 6 {
            right = 5; // 跳过第 6 列 timing pattern
        }
        let upward = ((right + 1) & 2) == 0;
        for vert in 0..size {
            for j in 0..2isize {
                let x = (right - j) as usize;
                let y = if upward { size - 1 - vert } else { vert };
                if !c.function[y][x] && i < total_bits {
                    let bit = (codewords[i >> 3] >> (7 - (i & 7))) & 1;
                    c.modules[y][x] = bit == 1;
                    i += 1;
                }
            }
        }
        right -= 2;
    }
    debug_assert_eq!(i, total_bits, "not all codeword bits were placed");
}

// ---------------------------------------------------------------- 掩码 / 罚分

// `% N == 0` 保持对所有 rustc 版本可移植（含 arm64 交叉编译工具链），
// 故对 1.87+ 才有的 `is_multiple_of` 样式提示做窄范围抑制。
#[allow(clippy::manual_is_multiple_of)]
fn mask_invert(mask: usize, x: usize, y: usize) -> bool {
    match mask {
        0 => (x + y) % 2 == 0,
        1 => y % 2 == 0,
        2 => x % 3 == 0,
        3 => (x + y) % 3 == 0,
        4 => (x / 3 + y / 2) % 2 == 0,
        5 => (x * y) % 2 + (x * y) % 3 == 0,
        6 => ((x * y) % 2 + (x * y) % 3) % 2 == 0,
        7 => ((x + y) % 2 + (x * y) % 3) % 2 == 0,
        _ => false,
    }
}

fn apply_mask(c: &mut Canvas, mask: usize) {
    for y in 0..c.size {
        for x in 0..c.size {
            if !c.function[y][x] && mask_invert(mask, x, y) {
                c.modules[y][x] = !c.modules[y][x];
            }
        }
    }
}

/// N1：一行/列中连续 >=5 同色，罚 `3 + (run - 5)`。
fn n1_line<F: Fn(usize) -> bool>(len: usize, get: F) -> i64 {
    if len == 0 {
        return 0;
    }
    let mut pen = 0i64;
    let mut run = 1i64;
    let mut prev = get(0);
    for i in 1..len {
        let cur = get(i);
        if cur == prev {
            run += 1;
        } else {
            if run >= 5 {
                pen += 3 + (run - 5);
            }
            prev = cur;
            run = 1;
        }
    }
    if run >= 5 {
        pen += 3 + (run - 5);
    }
    pen
}

/// N3：finder-like 11 模块窗口 `10111010000` / `00001011101`，每个罚 40。
fn finder_like(w: &[bool; 11]) -> bool {
    const P1: [bool; 11] = [
        true, false, true, true, true, false, true, false, false, false, false,
    ];
    const P2: [bool; 11] = [
        false, false, false, false, true, false, true, true, true, false, true,
    ];
    *w == P1 || *w == P2
}

#[allow(clippy::needless_range_loop)]
fn penalty(c: &Canvas) -> i64 {
    let size = c.size;
    let mut result = 0i64;
    // N1（行 + 列）
    for row in &c.modules {
        result += n1_line(size, |i| row[i]);
    }
    for x in 0..size {
        result += n1_line(size, |i| c.modules[i][x]);
    }
    // N2：2x2 同色块
    for y in 0..size - 1 {
        for x in 0..size - 1 {
            let v = c.modules[y][x];
            if c.modules[y][x + 1] == v
                && c.modules[y + 1][x] == v
                && c.modules[y + 1][x + 1] == v
            {
                result += 3;
            }
        }
    }
    // N3（行 + 列）
    for y in 0..size {
        for x in 0..=size - 11 {
            let mut w = [false; 11];
            for (k, slot) in w.iter_mut().enumerate() {
                *slot = c.modules[y][x + k];
            }
            if finder_like(&w) {
                result += 40;
            }
        }
    }
    for x in 0..size {
        for y in 0..=size - 11 {
            let mut w = [false; 11];
            for (k, slot) in w.iter_mut().enumerate() {
                *slot = c.modules[y + k][x];
            }
            if finder_like(&w) {
                result += 40;
            }
        }
    }
    // N4：深色比例偏离 50% 每 5% 罚 10
    let mut dark = 0i64;
    for row in &c.modules {
        for &v in row {
            if v {
                dark += 1;
            }
        }
    }
    let total = (size * size) as i64;
    let percent = dark * 100 / total;
    let k = (percent - 50).abs() / 5;
    result += k * 10;
    result
}

// ---------------------------------------------------------------- 组装

fn build_canvas(bytes: &[u8], version: usize, ecc: usize) -> Canvas {
    let data = make_data_codewords(bytes, version, ecc);
    let codewords = interleaved_codewords(&data, version, ecc);
    let mut c = Canvas::new(4 * version + 17);
    draw_function_patterns(&mut c, version, ecc);
    draw_codewords(&mut c, &codewords);
    c
}

fn finalize(mut c: Canvas, version: usize, ecc: usize, mask: usize) -> Qr {
    apply_mask(&mut c, mask);
    draw_format_bits(&mut c, ecc, mask);
    let size = c.size;
    let modules: Vec<Vec<u8>> = c
        .modules
        .iter()
        .map(|row| row.iter().map(|&d| u8::from(d)).collect())
        .collect();
    Qr {
        version,
        size,
        ecc,
        modules,
    }
}

/// 顶层入口：校验入参 → 选版本 → 编码 → 8 掩码择优 → 生成矩阵。
/// 失败仅返回 `Err(String)`，绝不 panic。
pub fn encode(text: &str, ecc: i32) -> Result<Qr, String> {
    if !(0..=3).contains(&ecc) {
        return Err("ecc out of range (expect 0=L,1=M,2=Q,3=H)".to_string());
    }
    let ecc = ecc as usize;
    let bytes = text.as_bytes();
    if bytes.is_empty() {
        return Err("empty text".to_string());
    }
    let version = choose_version(bytes.len(), ecc)
        .ok_or_else(|| "data too long for max version 10".to_string())?;

    let mut c = build_canvas(bytes, version, ecc);
    let (mut best_mask, mut best_pen) = (0usize, i64::MAX);
    for m in 0..8 {
        apply_mask(&mut c, m);
        draw_format_bits(&mut c, ecc, m);
        let p = penalty(&c);
        apply_mask(&mut c, m); // undo：掩码是对合运算，应用两次回到原状
        if p < best_pen {
            best_pen = p;
            best_mask = m;
        }
    }
    Ok(finalize(c, version, ecc, best_mask))
}

/// 测试用：固定版本与掩码，便于与标准参考矩阵逐点比对。
#[cfg(test)]
fn encode_fixed(text: &str, version: usize, ecc: usize, mask: usize) -> Qr {
    finalize(build_canvas(text.as_bytes(), version, ecc), version, ecc, mask)
}

// ---------------------------------------------------------------- 单元测试

#[cfg(test)]
mod tests {
    use super::*;

    /// 与 python-qrcode 独立实现逐点一致的官方等价参考矩阵
    /// （text="HELLO WORLD", 字节模式, v1, ecc=L, mask=0, 不含 quiet zone）。
    const REF_V1_L_MASK0: [&str; 21] = [
        "111111100101101111111",
        "100000100111001000001",
        "101110101101101011101",
        "101110100101001011101",
        "101110100010101011101",
        "100000100000101000001",
        "111111101010101111111",
        "000000001101100000000",
        "111011111111011000100",
        "100110000010001100010",
        "011111101010110111111",
        "111000010110000010010",
        "110110111010111110100",
        "000000001001010000110",
        "111111101011000110111",
        "100000101001100100001",
        "101110101001001010100",
        "101110100101001110110",
        "101110101000101010101",
        "100000101001000010010",
        "111111101001101100111",
    ];

    fn rows(q: &Qr) -> Vec<String> {
        q.modules
            .iter()
            .map(|r| r.iter().map(|&v| if v == 1 { '1' } else { '0' }).collect())
            .collect()
    }

    #[test]
    fn rejects_bad_inputs() {
        assert!(encode("", 0).is_err(), "空文本必须拒绝");
        assert!(encode("AGN", -1).is_err(), "负 ecc 必须拒绝");
        assert!(encode("AGN", 4).is_err(), "ecc=4 越界必须拒绝");
        assert!(encode("AGN", 100).is_err(), "ecc=100 越界必须拒绝");
    }

    #[test]
    fn version_selection_boundaries() {
        // v1-L 字节模式容量 17 字节；18 字节应升到 v2。
        assert_eq!(byte_capacity(1, 0), 17);
        assert_eq!(choose_version(17, 0), Some(1));
        assert_eq!(choose_version(18, 0), Some(2));
        // 与 python-qrcode 容量表一致：各 ecc 在 v1 的容量。
        assert_eq!(byte_capacity(1, 1), 14); // M
        assert_eq!(byte_capacity(1, 2), 11); // Q
        assert_eq!(byte_capacity(1, 3), 7); // H
        assert_eq!(encode("AGN", 0).unwrap().version, 1);
    }

    #[test]
    fn matrix_size_formula_and_values() {
        for &(text, ecc) in &[("AGN", 0), ("HELLO WORLD", 1), ("中文 UTF-8", 2), ("https://x/y", 3)] {
            let q = encode(text, ecc).unwrap();
            assert_eq!(q.size, 4 * q.version + 17, "尺寸公式");
            assert_eq!(q.modules.len(), q.size, "行数");
            for row in &q.modules {
                assert_eq!(row.len(), q.size, "列数");
                assert!(row.iter().all(|&v| v == 0 || v == 1), "仅 0/1");
            }
        }
    }

    #[test]
    fn finder_pattern_corners() {
        let q = encode("AGN", 0).unwrap();
        let m = &q.modules;
        let s = q.size;
        // 三个角落的 7x7 finder：外框全 1、内 3x3 全 1、间隔环全 0。
        let check = |ox: usize, oy: usize| {
            for dy in 0..7 {
                for dx in 0..7 {
                    // 到中心 (3,3) 的切比雪夫距离：0/1/3 深色，2 浅色。
                    let cd = (dx as isize - 3).abs().max((dy as isize - 3).abs());
                    let expect = cd != 2;
                    let got = m[oy + dy][ox + dx] == 1;
                    assert_eq!(got, expect, "finder @ ({ox},{oy}) cell ({dx},{dy})");
                }
            }
        };
        check(0, 0);
        check(s - 7, 0);
        check(0, s - 7);
    }

    #[test]
    fn timing_pattern_alternates() {
        let q = encode("AGN", 0).unwrap();
        let m = &q.modules;
        let s = q.size;
        // 仅检查不被三个 finder / separator 覆盖的中间段（按矩阵坐标断言，用迭代器避免索引 lint）。
        for (i, row) in m.iter().enumerate().skip(8).take(s - 16) {
            let expected = if i % 2 == 0 { 1 } else { 0 };
            assert_eq!(m[6][i], expected, "水平 timing 行 6");
            assert_eq!(row[6], expected, "垂直 timing 列 6");
        }
    }

    #[test]
    fn no_quiet_zone() {
        let q = encode("AGN", 0).unwrap();
        // 尺寸恰为 4*version+17（含 quiet zone 会是 +8）。
        assert_eq!(q.size, 21);
        assert_eq!(q.modules.len(), 21);
        // 左上角即为深色 finder，而非 4 模块全白边框。
        assert_eq!(q.modules[0][0], 1);
        assert_eq!(q.modules[0][6], 1);
        // 第 7 列/行是白色分隔带（separator），证明边界紧贴 QR 本体。
        assert_eq!(q.modules[0][7], 0);
        assert_eq!(q.modules[7][0], 0);
    }

    #[test]
    fn matches_reference_matrix() {
        let q = encode_fixed("HELLO WORLD", 1, 0, 0);
        let got = rows(&q);
        assert_eq!(got.len(), 21);
        for (i, expect) in REF_V1_L_MASK0.iter().enumerate() {
            assert_eq!(got[i], *expect, "参考矩阵第 {i} 行不一致");
        }
    }

    #[test]
    fn rejects_oversized_input() {
        // v10-L 字节模式容量 271 字节；272 字节 + 更多文本都必须如实报错。
        assert_eq!(byte_capacity(10, 0), 271);
        assert!(encode(&"a".repeat(271), 0).is_ok(), "边界内应成功");
        let err = encode(&"a".repeat(272), 0).unwrap_err();
        assert_eq!(err, "data too long for max version 10");
        assert!(encode(&"x".repeat(100_000), 3).is_err(), "超长文本必须拒绝");
    }

    #[test]
    fn utf8_and_ecc_variants() {
        let q = encode("AGN Studios 中文", 0).unwrap();
        assert_eq!(q.version, 2);
        assert_eq!(q.size, 25);
        // 不同 ecc 生成不同矩阵（真实编码，非固定模板）。
        let l = rows(&encode("AGN Studios", 0).unwrap()).join("");
        let h = rows(&encode("AGN Studios", 3).unwrap()).join("");
        assert_ne!(l, h);
        // 确定性：同输入同输出。
        assert_eq!(rows(&encode("AGN Studios", 0).unwrap()).join(""), l);
    }

    #[test]
    fn all_versions_render_without_panic() {
        // 用接近各版本 L 容量的数据强制升版，覆盖 v1~10 的 RS 分块 / 交织 /
        // 对齐图案 / version info（>=7）与 remainder bits 全部路径。
        for v in 1..=MAX_VERSION {
            let n = byte_capacity(v, 0);
            let q = encode(&"A".repeat(n), 0).unwrap();
            assert_eq!(q.version, v, "n={n} 应落在 v{v}");
            assert_eq!(q.size, 4 * v + 17);
            let json = q.to_json();
            assert!(json.starts_with("{\"ok\":true,\"version\":"));
            assert!(json.contains("\"modules\":[["));
        }
    }

    #[test]
    fn to_json_shape() {
        let q = encode("AGN", 0).unwrap();
        let j = q.to_json();
        assert!(j.contains("\"ok\":true"));
        assert!(j.contains("\"ecc\":\"L\""));
        assert!(j.contains("\"size\":21"));
        assert!(j.contains("\"version\":1"));
        assert!(j.ends_with("]]}"));
        // modules 为整数二维数组，不是 bool / 字符串。
        assert!(j.contains("[["));
        let start = j.find("\"modules\":[").unwrap() + "\"modules\":".len();
        let modules_part = &j[start..];
        assert!(!modules_part.contains("true"));
        assert!(!modules_part.contains("false"));
        assert!(!modules_part.contains('"'));
    }
}
