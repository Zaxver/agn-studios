// v1.4.34 · 审计 B9：WebView 截图回归（全离线，注入假 capture）。
//
// 验证：
//   S1 注入 capture 成功 → success + bytes 透传；
//   S2 注入 capture 抛异常 → 如实失败，不崩溃；
//   S3 未注入 capture（null）→ 如实失败「未接入截图通道」；
//   S4 executeBrowserScreenshot 直连注入 → 成功路径返回 bytes；
//   S5 saveBrowserScreenshotFile 真落盘字节流；
//   S6 browserScreenshotBase64 base64 编码字节流；
//   S7 executor 挂接：browser_screenshot 工具走注入 capture（接线断点）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/browser_action_executor.dart';
import 'package:agn_app/services/browser_screenshot.dart';

class _FakeWebView implements BrowserWebViewOps {
  @override
  Future<void> loadUrl(String url) async {}
  @override
  Future<Object?> runJsReturning(String js) async => 'ok';
  @override
  Future<void> runJs(String js) async {}
}

class _FakeApi {
  Future<Map<String, dynamic>> post(
      String path, Map<String, dynamic> body) async {
    return <String, dynamic>{'ok': true};
  }
}

// 带 PNG 魔数头的假字节流（不真编码，验证透传与落盘即可）。
final Uint8List _fakePng = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG 魔数
  0, 0, 0, 13, 'I'.codeUnitAt(0), 'H'.codeUnitAt(0), 'D'.codeUnitAt(0),
  'R'.codeUnitAt(0), 0, 0, 0, 8, 0, 0, 0, 8, 8, 6, 0, 0, 0,
]);

void main() {
  group('B9. browser_screenshot', () {
    test('S1 注入 capture 成功 → success + bytes 透传', () async {
      final ex = BrowserActionExecutor(
        apiPost: (p, b) => _FakeApi().post(p, b),
        webView: _FakeWebView(),
        screenshot: () async => _fakePng,
      );
      final r = await ex.execute('browser_screenshot', <String, dynamic>{});
      expect(r['success'], true);
      expect(r['bytes'], _fakePng);
      expect(r['output'].toString(), contains('截图成功'));
    });

    test('S2 注入 capture 抛异常 → 如实失败，不崩溃', () async {
      final ex = BrowserActionExecutor(
        apiPost: (p, b) => _FakeApi().post(p, b),
        webView: _FakeWebView(),
        screenshot: () async => throw StateError('capture failed'),
      );
      final r = await ex.execute('browser_screenshot', <String, dynamic>{});
      expect(r['success'], false);
      expect(r['output'].toString(), contains('capture failed'));
    });

    test('S3 未注入 capture → 如实失败', () async {
      final ex = BrowserActionExecutor(
        apiPost: (p, b) => _FakeApi().post(p, b),
        webView: _FakeWebView(),
      );
      final r = await ex.execute('browser_screenshot', <String, dynamic>{});
      expect(r['success'], false);
      expect(r['output'].toString(), contains('未接入截图通道'));
    });

    test('S4 executeBrowserScreenshot 注入成功路径返回 bytes', () async {
      final r = await executeBrowserScreenshot(
          capture: () async => _fakePng);
      expect(r['success'], true);
      expect(r['bytes'], _fakePng);
    });

    test('S5 saveBrowserScreenshotFile 真落盘字节流', () async {
      final tmp = Directory.systemTemp.createTempSync('agn_b9');
      final path = '${tmp.path}/shot.png';
      final shot = await executeBrowserScreenshot(
          capture: () async => _fakePng);
      final saved = await saveBrowserScreenshotFile(shot, path);
      expect(saved, path);
      final bytes = File(path).readAsBytesSync();
      expect(bytes.length, _fakePng.length);
      expect(bytes[0], 0x89); // PNG 魔数第一字节
      tmp.deleteSync(recursive: true);
    });

    test('S6 browserScreenshotBase64 编码字节流', () async {
      final shot = await executeBrowserScreenshot(
          capture: () async => _fakePng);
      final b64 = browserScreenshotBase64(shot);
      expect(base64Decode(b64), _fakePng);
    });

    test('S7 无注册 boundary 时 executeBrowserScreenshot 如实失败', () async {
      // 生产路径：无注册 boundary（页面未激活）→ 如实失败。
      final r = await executeBrowserScreenshot();
      expect(r['success'], false);
      expect(r['output'].toString(), contains('未激活'));
    });
  });
}
