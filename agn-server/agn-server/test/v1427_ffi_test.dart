/// v1.4.27 —— Rust 核心层（agn-core）FFI 封装回归。
///
/// 覆盖两条路径：
///  * **纯 Dart 回退**：用 `DynamicLibrary.process()` 构造一个必然绑定失败的
///    AgnCore，验证 `.so` 缺失时功能完整、绝不抛异常（守「别修坏」）。
///  * **真实 Rust 路径**：设置环境变量 `AGN_CORE_LIB` 指向 libagn_core.so 时，
///    用 `AgnCore.withLibrary` 加载并验证与回退结果逐项一致。
library;

import 'dart:ffi';
import 'dart:io' show Platform;

import 'package:agn_server/agn_ffi.dart';
import 'package:test/test.dart';

void main() {
  // 进程符号表里没有 agn_*，_bind 会捕获异常并永久降级。
  final fallback = AgnCore.withLibrary(DynamicLibrary.process());

  group('纯 Dart 优雅降级', () {
    test('绑定失败后 available=false 且记录原因', () {
      expect(fallback.available, isFalse);
      expect(fallback.fallbackReason, isNotNull);
      expect(fallback.loadError, isNotNull);
    });

    test('status 结构完整且如实标注 fallback_active', () {
      final s = fallback.status();
      expect(s['available'], isFalse);
      expect(s['fallback_active'], isTrue);
      expect(s['engine'], 'dart-fallback');
      expect(s['expected_abi'], 1);
      expect(s['capabilities'], isA<List>());
    });

    test('health 有 engine / version / capabilities', () {
      final h = fallback.health();
      expect(h['ok'], isTrue);
      expect(h['engine'], 'dart-fallback');
      expect((h['capabilities'] as List).length, greaterThanOrEqualTo(7));
    });

    test('降级时 bench 返回 -1 而不是伪造数值', () {
      expect(fallback.bench('token', 100), -1);
    });
  });

  group('纯函数结果（降级路径）', () {
    test('tokenEstimate：空串 / 中文 / 英文 / 混合', () {
      expect(fallback.tokenEstimate(''), 0);
      expect(fallback.tokenEstimate('中文'), 2);
      expect(fallback.tokenEstimate('abcdefgh'), greaterThanOrEqualTo(2));
      expect(fallback.tokenEstimate('中a文b'), greaterThanOrEqualTo(2));
    });

    test('sha256Hex 与标准向量一致', () {
      expect(fallback.sha256Hex('abc'),
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
      expect(fallback.sha256Hex(''),
          'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
    });

    test('hmacSha256Hex 长度 64 且随 key 变化', () {
      final a = fallback.hmacSha256Hex('key', 'msg');
      expect(a.length, 64);
      expect(a, isNot(fallback.hmacSha256Hex('key2', 'msg')));
    });

    test('fnv1a64Hex 为 16 位小写 hex 且稳定', () {
      final h = fallback.fnv1a64Hex('agn');
      expect(h.length, 16);
      expect(h, fallback.fnv1a64Hex('agn'));
      expect(RegExp(r'^[0-9a-f]{16}$').hasMatch(h), isTrue);
    });

    test('crc32 标准向量', () {
      expect(fallback.crc32('123456789'), 0xcbf43926);
    });

    test('sseCollect 归并 content 与 DONE', () {
      final j = fallback.sseCollect(
        'data: {"choices":[{"delta":{"content":"你好"}}]}\n'
        'data: {"choices":[{"delta":{"content":"世界"}}]}\n'
        'data: [DONE]\n',
      );
      expect(j['chunks'], 2);
      expect(j['done'], isTrue);
      expect(j['content'], '你好世界');
      expect(j['tool_call_chunks'], 0);
    });

    test('sseCollect 兼容 reasoning_content 与 tool_calls', () {
      final j = fallback.sseCollect(
        'data: {"choices":[{"delta":{"reasoning_content":"想一下","content":"ok"}}],"tool_calls":[]}\n',
      );
      expect(j['reasoning_content'], '想一下');
      expect(j['content'], 'ok');
      expect(j['tool_call_chunks'], 1);
    });

    test('sseCollect 跳过坏 chunk 不抛异常', () {
      final j = fallback.sseCollect('data: {broken\n\ndata: [DONE]');
      expect(j['ok'], isTrue);
      expect(j['done'], isTrue);
      expect(j['content'], '');
    });

    test('base64 编解码往返（含中文）', () {
      const raw = 'AGN 中文 ✓';
      final enc = fallback.base64EncodeUtf8(raw);
      expect(enc, isNotEmpty);
      expect(fallback.base64DecodeUtf8(enc), raw);
    });

    test('非法 base64 返回 null 而不是抛异常', () {
      expect(fallback.base64DecodeUtf8('***not-base64***'), isNull);
    });
  });

  group('顶层便捷函数', () {
    test('与实例方法结果一致', () {
      expect(agnTokenEstimate('中文'), 2);
      expect(agnSha256Hex('abc'),
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
      expect(agnFnv1a64Hex('agn').length, 16);
      expect(agnSseCollect('data: [DONE]')['done'], isTrue);
      expect(agnCoreStatus(), isA<Map<String, dynamic>>());
    });
  });

  // ---------------------------------------------------------------- Rust 路径
  final libPath = Platform.environment['AGN_CORE_LIB'];
  group('真实 Rust 路径', () {
    test('加载 .so 后与纯 Dart 回退逐项一致', () {
      final lib = DynamicLibrary.open(libPath!);
      final rust = AgnCore.withLibrary(lib);
      expect(rust.available, isTrue, reason: 'load_error=${rust.loadError}');
      expect(rust.abiVersion, 1);
      expect(rust.version, matches(RegExp(r'^1\.4\.\d+$')),
        reason: 'Rust crate 版本随每版推进；此处校验系列格式');

      final health = rust.health();
      expect(health['engine'], 'agn-core');
      expect((health['capabilities'] as List).length, greaterThanOrEqualTo(8));

      for (final sample in <String>['', '中文', 'AGN Studios 中文与 English 123', '✓💡']) {
        expect(rust.tokenEstimate(sample), fallback.tokenEstimate(sample),
            reason: 'tokenEstimate 不一致: $sample');
        expect(rust.sha256Hex(sample), fallback.sha256Hex(sample),
            reason: 'sha256 不一致: $sample');
        expect(rust.hmacSha256Hex('k', sample), fallback.hmacSha256Hex('k', sample),
            reason: 'hmac 不一致: $sample');
        expect(rust.fnv1a64Hex(sample), fallback.fnv1a64Hex(sample),
            reason: 'fnv1a64 不一致: $sample');
        expect(rust.crc32(sample), fallback.crc32(sample),
            reason: 'crc32 不一致: $sample');
        expect(rust.base64EncodeUtf8(sample), fallback.base64EncodeUtf8(sample),
            reason: 'base64 不一致: $sample');
      }

      const sse = 'data: {"choices":[{"delta":{"content":"你好"}}]}\n'
          'data: {"choices":[{"delta":{"content":"世界"}}]}\n'
          'data: [DONE]';
      final rj = rust.sseCollect(sse);
      final dj = fallback.sseCollect(sse);
      expect(rj['content'], dj['content']);
      expect(rj['done'], dj['done']);
      expect(rj['chunks'], dj['chunks']);

      expect(rust.bench('token', 100), greaterThanOrEqualTo(0));
      expect(rust.status()['fallback_active'], isFalse);
    }, skip: libPath == null ? '设置 AGN_CORE_LIB 指向 libagn_core.so 以启用' : null);
  });
}
