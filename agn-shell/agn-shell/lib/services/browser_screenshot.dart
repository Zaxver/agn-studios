// v1.4.34 · 审计 B9：WebView 截图（browser_screenshot 真实现）。
//
// 断点（v2 审计 §B9）：browser_screenshot 此前如实返回不可用。本文件把它
// 落地为可单测的纯 Dart 服务：
//   1) BrowserAgentScreen 用 RepaintBoundary 包住 WebViewWidget，把
//      boundaryKey 注册进来（页面活跃期间有效）；
//   2) executeBrowserScreenshot 走注入的 capture：默认实现
//      boundary.toImage → PNG 编码（dart:ui），测试注入假 capture 离线验证；
//   3) 结果走 saveBrowserScreenshotFile 落盘（与 conversation_png 同约定）。
//
// 如实边界：页面未激活 / boundary 尚未布局（null）时如实失败，绝不伪造图片。
library;
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/scheduler.dart' show SchedulerBinding;

/// 可注入的截图函数：返回 PNG 字节流；失败时如实抛异常。
typedef BrowserCapture = Future<Uint8List> Function();

/// 全局注册表：BrowserAgentScreen 注册当前 RepaintBoundary，
/// 页面 dispose 时注销。没有活跃页面时截图如实失败。
class BrowserScreenshotRegistry {
  RenderRepaintBoundary? _boundary;
  void register(RenderRepaintBoundary b) => _boundary = b;
  void unregister() => _boundary = null;
  bool get isActive => _boundary != null;
}

final BrowserScreenshotRegistry browserScreenshotRegistry =
    BrowserScreenshotRegistry();

/// 默认 capture：RepaintBoundary → toImage → PNG 编码。
/// toImage 需要在渲染管线空闲帧调用，这里先等 endOfFrame。
Future<Uint8List> captureRepaintBoundary(RenderRepaintBoundary b) async {
  if (b.debugNeedsPaint) {
    await SchedulerBinding.instance.endOfFrame;
  }
  final ui.Image image = await b.toImage(pixelRatio: 1.0);
  final ByteData? data =
      await image.toByteData(format: ui.ImageByteFormat.png);
  if (data == null) {
    throw StateError('PNG 编码失败：toByteData 返回 null');
  }
  return data.buffer.asUint8List();
}

/// 执行浏览器截图。capture 可注入（测试用），默认走注册的 boundary。
Future<Map<String, dynamic>> executeBrowserScreenshot(
    {BrowserCapture? capture}) async {
  final cap = capture;
  if (cap != null) {
    // 注入模式（测试）：直接执行注入的 capture。
    try {
      final bytes = await cap();
      return <String, dynamic>{
        'output': 'WebView 截图成功（${bytes.length} 字节 PNG）',
        'success': true,
        'bytes': bytes,
      };
    } catch (e) {
      return <String, dynamic>{
        'output': 'WebView 截图失败：$e',
        'success': false,
      };
    }
  }
  // 生产模式：走注册的 RepaintBoundary。
  final b = browserScreenshotRegistry._boundary;
  if (b == null || !b.attached) {
    return <String, dynamic>{
      'output': '浏览器 Agent 页面未激活或 WebView 尚未渲染完成，'
          '无法截图（不伪造结果）。请先打开「设置 → 浏览器 Agent」页面。',
      'success': false,
    };
  }
  try {
    final bytes = await captureRepaintBoundary(b);
    return <String, dynamic>{
      'output': 'WebView 截图成功（${bytes.length} 字节 PNG）',
      'success': true,
      'bytes': bytes,
    };
  } catch (e) {
    return <String, dynamic>{
      'output': 'WebView 截图失败：$e',
      'success': false,
    };
  }
}

/// 保存浏览器截图到文件，返回写入路径。
Future<String> saveBrowserScreenshotFile(
    Map<String, dynamic> result, String path) async {
  final bytes = result['bytes'];
  if (bytes is! List<int>) {
    throw StateError('截图结果中没有字节流，无法保存');
  }
  await File(path).writeAsBytes(bytes);
  return path;
}

/// base64 编码（供后端 / Agent 通道回传文本形式）。
String browserScreenshotBase64(Map<String, dynamic> result) {
  final bytes = result['bytes'];
  if (bytes is! List<int>) {
    throw StateError('截图结果中没有字节流，无法编码');
  }
  return base64Encode(bytes);
}
