/* agn-core C ABI 外部冒烟：用真实 C 编译并链接 libagn_core.so，
   视角与 Dart FFI / JNI 完全一致（而不是 Rust 内部单元测试）。
   构建脚本在 release .so 生成后编译运行本文件；任一断言失败返回非 0。 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>

char* agn_version(void);
uint32_t agn_abi_version(void);
uint64_t agn_token_estimate(const char* p);
char* agn_sse_collect(const char* p);
char* agn_sha256_hex(const char* p);
char* agn_hmac_sha256_hex(const char* k, const char* m);
char* agn_base64_encode(const char* p);
char* agn_base64_decode(const char* p);
char* agn_fnv1a64_hex(const char* p);
uint32_t agn_crc32(const char* p);
char* agn_health_json(void);
uint64_t agn_bench(const char* name, uint64_t iters);
char* agn_last_error(void);
void agn_string_free(char* p);
char* agn_qr_matrix(const char* text, int ecc); /* v1.4.28 追加：真实 QR 矩阵 JSON */
/* v1.4.29 追加：统一原生原语分派（op + payload_json -> 完整响应 JSON） */
char* agn_native_dispatch(const char* op, const char* payload_json);
char* agn_native_ops(void);

static int failures = 0;

static void check(int ok, const char* what) {
    printf("  [%s] %s\n", ok ? "OK" : "FAIL", what);
    if (!ok) failures++;
}

static int has(const char* hay, const char* needle) {
    return hay && strstr(hay, needle) != NULL;
}

int main(void) {
    printf("agn-core C ABI smoke\n");

    char* v = agn_version();
    /* 具体版本随每版推进；此处校验 1.4.x 系列格式（精确值由 AOT 冒烟按版校验）。 */
    check(v && strncmp(v, "1.4.", 4) == 0 && strlen(v) > 4,
          "agn_version 为 1.4.x 系列");
    agn_string_free(v);

    check(agn_abi_version() == 1, "agn_abi_version == 1");

    check(agn_token_estimate("中文") == 2, "agn_token_estimate(CJK) == 2");

    char* sha = agn_sha256_hex("abc");
    check(sha && strcmp(sha,
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad") == 0,
        "agn_sha256_hex(abc) 与标准向量一致");
    agn_string_free(sha);

    char* mac = agn_hmac_sha256_hex("key", "msg");
    check(mac && strlen(mac) == 64, "agn_hmac_sha256_hex 长度 64");
    agn_string_free(mac);

    char* fnv = agn_fnv1a64_hex("agn");
    check(fnv && strlen(fnv) == 16, "agn_fnv1a64_hex 长度 16");
    agn_string_free(fnv);

    check(agn_crc32("123456789") == 0xcbf43926u, "agn_crc32 标准向量");

    const char* sse =
        "data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\n"
        "data: {\"choices\":[{\"delta\":{\"content\":\"世界\"}}]}\n"
        "data: [DONE]\n";
    char* j = agn_sse_collect(sse);
    check(has(j, "\"chunks\":2") && has(j, "\"done\":true") && has(j, "你好世界"),
        "agn_sse_collect 归并 content 与 DONE");
    agn_string_free(j);

    char* enc = agn_base64_encode("AGN 中文");
    char* dec = agn_base64_decode(enc ? enc : "");
    check(has(dec, "AGN 中文") && has(dec, "\"ok\":true"), "base64 编解码往返");
    agn_string_free(enc);
    agn_string_free(dec);

    char* bad = agn_base64_decode("***");
    check(has(bad, "\"ok\":false"), "非法 base64 返回明确错误");
    agn_string_free(bad);

    char* h = agn_health_json();
    check(has(h, "\"engine\":\"agn-core\""), "agn_health_json 引擎标识");
    agn_string_free(h);

    check(agn_bench("token", 200) > 0, "agn_bench(token) 返回正耗时");
    check(agn_bench("unknown", 10) == 0, "未知 bench 名返回 0");

    check(agn_token_estimate(NULL) == 0, "null 入参不崩溃、返回 0");
    char* err = agn_last_error();
    check(err && strlen(err) > 0, "agn_last_error 记录 null 参数原因");
    agn_string_free(err);
    agn_string_free(NULL); /* 必须安全 */

    /* ---- QR 二维码（v1.4.28 追加；真实 C 链接调用，保留上方 16 项） ---- */
    char* qr_ok = agn_qr_matrix("AGN", 0);
    check(qr_ok && has(qr_ok, "\"ok\":true") && has(qr_ok, "\"version\":1")
          && has(qr_ok, "\"size\":21") && has(qr_ok, "\"modules\":[["),
          "agn_qr_matrix(AGN,L) 成功：v1 / 21x21 / modules 整数数组");
    agn_string_free(qr_ok);

    char* qr_utf8 = agn_qr_matrix("AGN Studios 中文", 0);
    check(qr_utf8 && has(qr_utf8, "\"ok\":true") && has(qr_utf8, "\"size\":25"),
          "agn_qr_matrix(UTF-8) 自动升版本 v2 / 25x25");
    agn_string_free(qr_utf8);

    char* qr_h = agn_qr_matrix("https://agn.studios/x?y=1", 3);
    check(qr_h && has(qr_h, "\"ok\":true") && has(qr_h, "\"ecc\":\"H\""),
          "agn_qr_matrix(ecc=H) 成功且标注纠错等级");
    agn_string_free(qr_h);

    char* qr_bad_ecc = agn_qr_matrix("AGN", 99);
    check(qr_bad_ecc && has(qr_bad_ecc, "\"ok\":false"),
          "ecc 越界返回非 null 的 ok:false 失败 JSON");
    agn_string_free(qr_bad_ecc);

    char* qr_null = agn_qr_matrix(NULL, 0);
    check(qr_null && has(qr_null, "\"ok\":false"),
          "null 文本返回非 null 的 ok:false（永不返回 null）");
    agn_string_free(qr_null);

    char* qr_empty = agn_qr_matrix("", 0);
    check(qr_empty && has(qr_empty, "\"ok\":false"),
          "空文本返回 ok:false");
    agn_string_free(qr_empty);

    char* big = (char*)malloc(5000);
    memset(big, 'x', 4999);
    big[4999] = '\0';
    char* qr_long = agn_qr_matrix(big, 0);
    check(qr_long && has(qr_long, "\"ok\":false")
          && has(qr_long, "data too long for max version 10"),
          "超长文本如实返回 data too long for max version 10");
    agn_string_free(qr_long);
    free(big);

    char* qr_free1 = agn_qr_matrix("HELLO WORLD", 0);
    char* qr_free2 = agn_qr_matrix(NULL, 0);
    agn_string_free(qr_free1); /* 成功返回值可安全释放 */
    agn_string_free(qr_free2); /* 失败返回值可安全释放 */
    agn_string_free(NULL);     /* 再次 free(null) 依旧安全 */
    check(1, "QR 成功/失败返回字符串均经 agn_string_free 安全释放");

    /* ---- 原生原语统一分派（v1.4.29 追加；真实 C 链接调用） ---- */
    char* nops = agn_native_ops();
    check(nops && has(nops, "workflow.dag.topo")
          && has(nops, "pty.ansi.strip")
          && has(nops, "a11y.tree.flatten")
          && has(nops, "gguf.header.parse"),
          "agn_native_ops 列出 11 个已注册原语（含各族代表 op）");
    agn_string_free(nops);

    /* workflow DAG：无环应 ok:true + data.order */
    char* n1 = agn_native_dispatch("workflow.dag.topo",
        "{\"nodes\":[{\"id\":\"a\"},{\"id\":\"b\"}],\"edges\":[{\"from\":\"a\",\"to\":\"b\"}]}");
    check(n1 && has(n1, "\"ok\":true") && has(n1, "\"op\":\"workflow.dag.topo\"")
          && has(n1, "\"data\":{") && has(n1, "\"order\""),
          "agn_native_dispatch workflow.dag.topo 返回完整响应+拓扑序");
    agn_string_free(n1);

    /* PTY ANSI 清理：中文保留，op/data 结构完整 */
    char* n2 = agn_native_dispatch("pty.ansi.strip",
        "{\"text\":\"\\u001b[31m\\u4f60\\u597d\\u001b[0m\"}");
    check(n2 && has(n2, "\"ok\":true") && has(n2, "\"op\":\"pty.ansi.strip\"")
          && has(n2, "\"data\":{"),
          "agn_native_dispatch pty.ansi.strip 返回完整响应");
    agn_string_free(n2);

    /* proot 校验：would_execute 恒 false（绝不真执行） */
    char* n3 = agn_native_dispatch("proot.cmd.check",
        "{\"cmd\":\"proot -r /rootfs /bin/sh -c ls\"}");
    check(n3 && has(n3, "\"ok\":true") && has(n3, "\"would_execute\":false"),
          "agn_native_dispatch proot.cmd.check 只静态校验、would_execute=false");
    agn_string_free(n3);

    /* 无障碍树扁平化 */
    char* n4 = agn_native_dispatch("a11y.tree.flatten",
        "{\"tree\":{\"id\":\"r\",\"text\":\"root\",\"clickable\":true,"
        "\"children\":[{\"id\":\"c1\",\"text\":\"child\"}]}}");
    check(n4 && has(n4, "\"ok\":true") && has(n4, "\"nodes\":["),
          "agn_native_dispatch a11y.tree.flatten 返回扁平节点数组");
    agn_string_free(n4);

    /* 未知 op -> ok:false + available 列表，永不返回 null */
    char* n5 = agn_native_dispatch("no.such.op", "{}");
    check(n5 && has(n5, "\"ok\":false") && has(n5, "unknown native op")
          && has(n5, "\"available\":["),
          "未知 op 返回非 null 的 ok:false + 可用 op 列表");
    agn_string_free(n5);

    /* null 参数 -> ok:false，不崩 */
    char* n6 = agn_native_dispatch(NULL, "{}");
    check(n6 && has(n6, "\"ok\":false"),
          "null op 返回非 null 的 ok:false（永不返回 null）");
    agn_string_free(n6);
    char* n7 = agn_native_dispatch("pty.ansi.strip", NULL);
    check(n7 && has(n7, "\"ok\":false"),
          "null payload 返回非 null 的 ok:false（永不返回 null）");
    agn_string_free(n7);

    /* 成功/失败返回字符串均可安全释放 */
    char* f1 = agn_native_dispatch("store.patch.merge", "{\"base\":{},\"patch\":{}}");
    char* f2 = agn_native_dispatch("bad", "{}");
    agn_string_free(f1);
    agn_string_free(f2);
    agn_string_free(NULL);
    check(1, "原生原语成功/失败返回字符串均经 agn_string_free 安全释放");

    /* ---------------- v1.4.30：代码 Diff / 变更追踪 3 个原语 ---------------- */
    char* ops = agn_native_ops();
    check(ops && has(ops, "code.diff.lines") && has(ops, "code.diff.stat")
          && has(ops, "code.patch.apply"),
          "agn_native_ops 如实列出 v1.4.30 三个代码 Diff 原语");
    agn_string_free(ops);

    /* 行级 LCS diff：完整最终响应（只包装一次 op）+ ops/hunks/统计 */
    char* d1 = agn_native_dispatch("code.diff.lines",
        "{\"a\":\"alpha\\nbeta\",\"b\":\"alpha\\ngamma\",\"context\":3}");
    check(d1 && has(d1, "\"ok\":true") && has(d1, "\"op\":\"code.diff.lines\"")
          && has(d1, "\"data\":{") && has(d1, "\"ops\":[")
          && has(d1, "\"added\":1") && has(d1, "\"removed\":1"),
          "code.diff.lines 返回 LCS 变更序列 + 统计");
    agn_string_free(d1);

    /* 变更统计 */
    char* d2 = agn_native_dispatch("code.diff.stat",
        "{\"a\":\"a\\nb\",\"b\":\"a\\nc\"}");
    check(d2 && has(d2, "\"ok\":true") && has(d2, "\"op\":\"code.diff.stat\"")
          && has(d2, "\"lines_a\":2") && has(d2, "\"lines_b\":2"),
          "code.diff.stat 返回行数统计");
    agn_string_free(d2);

    /* patch 还原：ops 序列 → 文本（与 lines 输出闭环） */
    char* d3 = agn_native_dispatch("code.patch.apply",
        "{\"ops\":[{\"kind\":\"equal\",\"text\":\"a\"},"
        "{\"kind\":\"insert\",\"text\":\"b\"},"
        "{\"kind\":\"delete\",\"text\":\"old\"}]}");
    check(d3 && has(d3, "\"ok\":true") && has(d3, "\"op\":\"code.patch.apply\"")
          && has(d3, "\"data\":{") && has(d3, "\"text\""),
          "code.patch.apply 从 ops 还原文本并跳过 delete");
    agn_string_free(d3);

    /* 顶层非对象 payload -> ok:false，绝不伪造结果 */
    char* d4 = agn_native_dispatch("code.diff.lines", "[]");
    check(d4 && has(d4, "\"ok\":false"),
          "code.diff.lines 顶层非对象 payload 如实报错");
    agn_string_free(d4);

    /* 成功/失败返回字符串均可安全释放 */
    agn_string_free(agn_native_dispatch("code.diff.stat", "{\"a\":\"x\",\"b\":\"y\"}"));
    agn_string_free(agn_native_dispatch("code.no.such.op", "{}"));
    check(1, "代码 Diff 原语成功/失败返回字符串均经 agn_string_free 安全释放");

    /* ===== v1.4.31：JS 子集搜索原语（Rust 零依赖，不是 QuickJS/JNI） ===== */
    char* jops = agn_native_ops();
    check(jops && has(jops, "js.expr.eval") && has(jops, "js.query.path")
          && has(jops, "js.search.text"),
          "agn_native_ops 如实列出 v1.4.31 三个 JS 子集原语");
    agn_string_free(jops);

    char* j1 = agn_native_dispatch("js.expr.eval",
        "{\"expr\":\"user.tags[1] == 'beta' && user.name.length > 2\","
        "\"context\":{\"user\":{\"name\":\"Ada\",\"tags\":[\"alpha\",\"beta\"]}}}");
    check(j1 && has(j1, "\"ok\":true") && has(j1, "\"op\":\"js.expr.eval\"")
          && has(j1, "\"value\":true"),
          "js.expr.eval 路径/索引/.length/短路逻辑真实求值");
    agn_string_free(j1);

    char* j2 = agn_native_dispatch("js.query.path",
        "{\"path\":\"a.b[1].c\",\"data\":{\"a\":{\"b\":[{\"c\":0},{\"c\":\"命中\"}]}}}");
    check(j2 && has(j2, "\"ok\":true") && has(j2, "\"found\":true") && has(j2, "命中"),
          "js.query.path 按路径取值（含中文）");
    agn_string_free(j2);

    char* j3 = agn_native_dispatch("js.search.text",
        "{\"text\":\"alpha\\nERROR beta\\nok\\nERROR gamma\","
        "\"expr\":\"contains(lower, 'error') && line > 1\",\"max_matches\":10}");
    check(j3 && has(j3, "\"ok\":true") && has(j3, "\"total\":2")
          && has(j3, "\"lines_scanned\":4"),
          "js.search.text 用同一子集表达式逐行过滤命中");
    agn_string_free(j3);

    char* j4 = agn_native_dispatch("js.expr.eval", "[]");
    check(j4 && has(j4, "\"ok\":false"),
          "js.expr.eval 顶层非对象 payload 如实报错");
    agn_string_free(j4);

    char* j5 = agn_native_dispatch("js.expr.eval", "{\"expr\":\"fetch('http://x')\"}");
    check(j5 && has(j5, "\"ok\":false") && has(j5, "unknown function"),
          "js.expr.eval 拒绝任意 JS / 副作用调用，不冒充完整引擎");
    agn_string_free(j5);

    agn_string_free(agn_native_dispatch("js.search.text", "{\"text\":\"a\",\"expr\":\"1 >\"}"));
    check(1, "JS 子集原语成功/失败返回字符串均经 agn_string_free 安全释放");

    printf("result: %s (%d failures)\n", failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
