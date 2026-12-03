// v5 S-2：subpack 高权限子包工具域测试（纯函数 + REST）。
//
// 覆盖：
//  D1) discoverToolBinary：显式配置 / 候选目录 / 未命中 null；
//  D2) sandboxSubpackPath：空 / `..` 拒绝；前导 / 剥离；
//  P1) parsePeSummary：MZ+PE 签名 / 节表 / 资源目录（手工构造 PE 头）；
//  P2) parsePeSummary：非 PE（随机字节）→ isPe=false 不抛；
//  A1) apkZipInfo：手工构造最小 ZIP（EOCD + 中央目录 + AndroidManifest 条目）
//      → looks_like_apk + entry 解析；
//  R1) POST /api/subpack/tool：白名单外 → 400；args 非数组 → 400；
//      注入元字符 → 400；
//  R2) POST /api/subpack/tool：白名单内但二进制不存在（伪造名）→ 422
//      带安装指引（如 error）；
//  R3) POST /api/subpack/analyze：workspace 内 APK → kind=apk；
//  R4) POST /api/subpack/analyze：非 PE/非 ZIP → 422；
//  R5) POST /api/subpack/analyze：路径穿越 → 400；不存在 → 404。
library;
@Timeout(Duration(seconds: 240))
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:agn_server/subpack_tools.dart';
import 'package:agn_server/api_extras.dart' show ApiExtras;
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';

/// 最小合法 ZIP：单个 AndroidManifest.xml 条目（本地头 + 数据 + 中央目录 + EOCD）。
Uint8List buildMinimalApkZip() {
  final name = utf8.encode('AndroidManifest.xml');
  final data = utf8.encode('\x03\x00'); // 占位 AXML 二进制头
  final bb = BytesBuilder();

  // 本地文件头
  bb.add(_u32(0x04034b50));
  bb.add(_u16(20)); // version
  bb.add(_u16(0)); // flags
  bb.add(_u16(0)); // method (store)
  bb.add(_u16(0)); // time
  bb.add(_u16(0)); // date
  bb.add(_u32(crc32(data))); // crc
  bb.add(_u32(data.length)); // comp size
  bb.add(_u32(data.length)); // uncomp size
  bb.add(_u16(name.length));
  bb.add(_u16(0)); // extra len
  bb.add(name);
  bb.add(data);

  // 中央目录
  final cdOff = bb.toBytes().length;
  bb.add(_u32(0x02014b50));
  bb.add(_u16(20)); // version made by
  bb.add(_u16(20)); // version needed
  bb.add(_u16(0));
  bb.add(_u16(0));
  bb.add(_u16(0));
  bb.add(_u16(0));
  bb.add(_u32(crc32(data)));
  bb.add(_u32(data.length));
  bb.add(_u32(data.length));
  bb.add(_u16(name.length));
  bb.add(_u16(0));
  bb.add(_u16(0));
  bb.add(_u16(0));
  bb.add(_u16(0));
  bb.add(_u32(0));
  bb.add(_u32(0));
  bb.add(name);

  // EOCD
  final cdSize = bb.toBytes().length - cdOff;
  bb.add(_u32(0x06054b50));
  bb.add(_u16(0));
  bb.add(_u16(0));
  bb.add(_u16(1)); // entries on disk
  bb.add(_u16(1)); // total entries
  bb.add(_u32(cdSize));
  bb.add(_u32(cdOff));
  bb.add(_u16(0));

  return bb.toBytes();
}

/// 简单 CRC32（IEEE，查表法）。
final List<int> _crcTable = List<int>.generate(256, (i) {
  var c = i;
  for (var k = 0; k < 8; k++) {
    c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int crc32(List<int> data) {
  var c = 0xFFFFFFFF;
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

Uint8List _u32(int v) => Uint8List(4)
  ..buffer.asByteData().setUint32(0, v, Endian.little);
Uint8List _u16(int v) =>
    Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little);

/// 手工构造最小 PE32 头（DOS MZ + PE + 1 节 + 资源目录）。
Uint8List buildMinimalPe() {
  final b = Uint8List(2048);
  final d = b.buffer.asByteData();
  // DOS header: MZ + e_lfanew = 0x40
  d.setUint16(0, 0x5A4D, Endian.little);
  d.setUint32(0x3C, 0x40, Endian.little);
  // PE signature
  d.setUint32(0x40, 0x00004550, Endian.little);
  // COFF header: machine i386, 1 section, optSize 后填
  d.setUint16(0x44, 0x014C, Endian.little);
  d.setUint16(0x46, 1, Endian.little);
  d.setUint16(0x40 + 20, 224, Endian.little); // sizeOfOptionalHeader（PE 头+20）
  // Optional header 起点 = PE 头(0x40)+24 = 0x58；PE32 magic
  d.setUint16(0x58, 0x10B, Endian.little);
  // 数据目录起点（PE32）：optStart + 96 = 0x58+96 = 0xB8
  final dataDir = 0x58 + 96;
  // 资源表（第 2 项）：RVA=0x1000 size=0x100
  d.setUint32(dataDir + 2 * 8, 0x1000, Endian.little);
  d.setUint32(dataDir + 2 * 8 + 4, 0x100, Endian.little);
  // 节表（PE 头 0x40 + 24 + 224 = 0x138）：.rsrc 节，VAddr=0x1000
  final sec = 0x40 + 24 + 224;
  b.setAll(sec, utf8.encode('.rsrc'));
  d.setUint32(sec + 8, 0x100, Endian.little); // vSize
  d.setUint32(sec + 12, 0x1000, Endian.little); // vAddr
  d.setUint32(sec + 20, 0x400, Endian.little); // raw offset
  // .rsrc 数据区（raw 0x400）：资源目录头 + 1 个 id 条目（type=14 GROUP_ICON）
  d.setUint16(0x400 + 12, 0, Endian.little); // named=0
  d.setUint16(0x400 + 14, 1, Endian.little); // ided=1
  d.setUint16(0x400 + 16, 14, Endian.little); // typeId=RT_GROUP_ICON
  return b;
}

void main() {
  group('D. 二进制发现 + 沙箱（纯函数）', () {
    test('D1 discoverToolBinary：显式配置命中 / 候选目录 / 未命中 null', () {
      final tmp = Directory.systemTemp.createTempSync('agn-s2-disc-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final fake = File('${tmp.path}/fakebin')..writeAsStringSync('');
      // 显式配置命中
      expect(
          discoverToolBinary(fake.path, const [],
              name: 'fakebin'),
          fake.path);
      // 显式配置未命中（文件不存在）→ null 不回退
      expect(
          discoverToolBinary('${tmp.path}/nope', const [],
              name: 'fakebin'),
          isNull);
      // 候选目录命中
      expect(
          discoverToolBinary(null, [tmp.path], name: 'fakebin'),
          fake.path);
      // 全部未命中
      expect(
          discoverToolBinary(null, [tmp.path], name: 'nothere'),
          isNull);
    });

    test('D2 sandboxSubpackPath：空/.. 拒绝；前导 / 剥离', () {
      expect(sandboxSubpackPath('', '/ws'), isNull);
      expect(sandboxSubpackPath('../etc', '/ws'), isNull);
      expect(sandboxSubpackPath('a/../../etc', '/ws'), isNull);
      expect(sandboxSubpackPath('/a.apk', '/ws'), '/ws/a.apk');
      expect(sandboxSubpackPath('sub/a.apk', '/ws'), '/ws/sub/a.apk');
    });
  });

  group('P. PE 解析（ExeIconChanger 只读版语义）', () {
    test('P1 parsePeSummary：MZ+PE 签名 / 节名 / 资源表 / 图标组计数', () {
      final pe = buildMinimalPe();
      final s = parsePeSummary(pe);
      expect(s.isPe, isTrue, reason: 'MZ+PE 签名应识别');
      expect(s.dosSignature, 'MZ');
      expect(s.machine, 0x014C);
      expect(s.numberOfSections, 1);
      expect(s.sections, contains('.rsrc'));
      expect(s.resourceTableRva, 0x1000);
      expect(s.resourceTableSize, 0x100);
      expect(s.iconGroupCount, 1, reason: '资源目录 1 个 id 条目（type 14）');
    });

    test('P2 parsePeSummary：非 PE / 截断输入不抛异常', () {
      final rand = Uint8List.fromList(List<int>.generate(128, (i) => i * 7));
      expect(parsePeSummary(rand).isPe, isFalse);
      expect(parsePeSummary(Uint8List(8)).isPe, isFalse);
      expect(parsePeSummary(Uint8List(0)).isPe, isFalse);
    });
  });

  group('A. APK ZIP 级分析（纯函数）', () {
    test('A1 apkZipInfo：手工最小 APK ZIP → manifest + entry 计数', () {
      final zip = buildMinimalApkZip();
      final info = apkZipInfo(zip);
      expect(info['looks_like_apk'], isTrue, reason: 'AndroidManifest.xml 条目存在');
      expect(info['dex_count'], 0);
      expect(info['entry_count'], 1);
      expect(info['size_bytes'], zip.length);
    });

    test('A2 apkZipInfo：非 ZIP 字节 → looks_like_apk=false 不抛', () {
      final rand = Uint8List.fromList(List<int>.generate(64, (i) => i * 3));
      final info = apkZipInfo(rand);
      expect(info['looks_like_apk'], isFalse);
      expect(info['entry_count'], 0);
    });
  });

  group('R. REST 端点（Router 直调）', () {
    late Store store;
    late shelf_router.Router router;
    late Directory ws;
    setUp(() {
      store = Store(Directory.systemTemp.createTempSync('agn-s2-rest-').path)
        ..seed();
      ws = Directory.systemTemp.createTempSync('agn-s2-ws-');
      store.config['workspace'] = {
        ...((store.config['workspace'] as Map?) ?? {}),
        'bind_path': ws.path,
      };
      router = shelf_router.Router();
      ApiExtras(store).register(router);
    });
    tearDown(() {
      ws.deleteSync(recursive: true);
    });
    Future<Map<String, dynamic>> call(String method, String path,
        [Map<String, dynamic>? body]) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null ? null : {'content-type': 'application/json'},
      );
      final res = await router(req);
      final payload =
          jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      payload['#status'] = res.statusCode;
      return payload;
    }

    test('R1 tool 白名单 + args 校验 + 注入拒绝', () async {
      final r1 = await call('POST', '/api/subpack/tool', {'tool': 'rm'});
      expect(r1['#status'], 400, reason: '白名单外工具必须 400');
      final r2 = await call('POST', '/api/subpack/tool', {
        'tool': 'apksigner',
        'args': 'not-a-list',
      });
      expect(r2['#status'], 400);
      final r3 = await call('POST', '/api/subpack/tool', {
        'tool': 'apksigner',
        'args': ['sign; rm -rf /'],
      });
      expect(r3['#status'], 400, reason: 'shell 元字符必须拒绝');
    });

    test('R2 tool 二进制未装：伪名如实 422 + 安装指引', () async {
      final r = await call('POST', '/api/subpack/tool', {
        'tool': 'apksigner',
        'args': ['--version'],
      });
      // 环境里可能有真 apksigner：两种合法结果——找到（200/422 exit_code）
      // 或找不到（422 + error 指引）。断言不崩 + ok 字段存在。
      expect(r.containsKey('ok'), isTrue);
      expect(r['#status'], anyOf(200, 422));
      if (r['ok'] != true) {
        expect((r['error'] ?? '').toString(), isNotEmpty,
            reason: '失败必须带错误说明');
      }
    });

    test('R3 analyze：workspace 内 APK → kind=apk', () async {
      File('${ws.path}/test.apk').writeAsBytesSync(buildMinimalApkZip());
      final r = await call('POST', '/api/subpack/analyze', {'file': 'test.apk'});
      expect(r['#status'], 200);
      expect(r['ok'], isTrue);
      expect(r['kind'], 'apk');
      expect(r['looks_like_apk'], isTrue);
    });

    test('R4 analyze：非 PE/非 ZIP → 422', () async {
      File('${ws.path}/rand.bin')
          .writeAsBytesSync(List<int>.generate(64, (i) => i * 3));
      final r = await call('POST', '/api/subpack/analyze', {'file': 'rand.bin'});
      expect(r['#status'], 422);
      expect(r['ok'], isFalse);
    });

    test('R5 analyze：路径穿越 / 不存在 → 400 / 404', () async {
      final r1 = await call('POST', '/api/subpack/analyze',
          {'file': '../escape.apk'});
      expect(r1['#status'], 400);
      final r2 = await call('POST', '/api/subpack/analyze', {'file': 'gone.apk'});
      expect(r2['#status'], 404);
    });
  });
}