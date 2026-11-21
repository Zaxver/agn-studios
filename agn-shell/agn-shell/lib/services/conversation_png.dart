// v1.4.34 审计 L4：会话导出 PNG 长图（对标 RikkaHub ConversationExport）。
// 纯 dart:ui PictureRecorder 手绘（与 chart_view 同思路，无 widget 树依赖，
// 可在任何环境执行——含 widget 测试）；超宽文本折行、thinking 折叠标注。
// dart:ui Image 高度上限（~32k）超高时如实返回截断 note，不伪造完整图。
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import '../models/agn_models.dart';

const double _kPngWidth = 720;
const double _kPad = 24;
const double _kBubbleMax = 560;
const double _kFontSize = 14;
const double _kLineHeight = 1.55;

/// 消息文本布局结果（纯函数，供测试直接断言）。
class PngLayout {
  const PngLayout({
    required this.width,
    required this.height,
    required this.notes,
  });
  final double width;
  final double height;
  final List<String> notes;
}

/// 估算会话长图布局（气泡 + 折行）：超高（>24000px）返回截断 note。
PngLayout estimatePngLayout(List<ChatMessage> messages) {
  var y = 108.0; // 顶部标题区
  for (final m in messages) {
    y += 8; // 气泡上间隔
    y += _bubbleHeight(m);
    y += 8;
  }
  return PngLayout(
    width: _kPngWidth,
    height: y + _kPad,
    notes: const <String>[],
  );
}

double _bubbleHeight(ChatMessage m) {
  final text = m.content.trim();
  final lines = _wrapEstimate(text);
  var h = 22.0; // role 行
  h += lines * _kFontSize * _kLineHeight;
  if (m.thinking != null && m.thinking!.trim().isNotEmpty) {
    final tLines = math.min(6, _wrapEstimate(m.thinking!.trim()));
    h += 4 + tLines * 11; // 折叠的思考（导出摘要行）
  }
  return h + 20; // padding
}

int _wrapEstimate(String text) {
  if (text.isEmpty) return 1;
  final maxChars = ((_kBubbleMax - 24) / _kFontSize).floor(); // 每行字符数
  var lines = 0;
  for (final para in text.split('\n')) {
    if (para.isEmpty) {
      lines++;
      continue;
    }
    lines += math.max(1, (para.length / maxChars).ceil());
  }
  return lines;
}

/// 把整段对话绘制为一张 PNG。返回 PNG 字节；超高时截断到 24000px 并在
/// notes 里如实说明。
Future<PngExportResult> exportConversationPng({
  required String title,
  required List<ChatMessage> messages,
  Future<List<int>> Function(ui.Picture, int, int)? imageEncoder,
}) async {
  if (messages.isEmpty) {
    throw ArgumentError('会话为空，无法导出图片');
  }
  final layout = estimatePngLayout(messages);
  const maxHeight = 24000.0;
  final notes = <String>[];
  var h = layout.height;
  if (h > maxHeight) {
    h = maxHeight;
    notes.add('对话过长，仅导出前 ${(maxHeight / 1000).toStringAsFixed(0)}k 像素；请分批导出。');
  }
  final recorder = ui.PictureRecorder();
  final canvas =
      ui.Canvas(recorder, ui.Rect.fromLTWH(0, 0, _kPngWidth, h));
  // 背景
  canvas.drawRect(ui.Rect.fromLTWH(0, 0, _kPngWidth, h),
      ui.Paint()..color = const ui.Color(0xFFF7F8FA));
  // 标题区
  _drawText(canvas, title, ui.Offset(_kPad, 28), _kFontSize + 4,
      const ui.Color(0xFF1A1A1A),
      weight: ui.FontWeight.bold);
  _drawText(canvas,
      'AGN Studios · ${messages.length} 条消息 · PNG 长图导出',
      ui.Offset(_kPad, 60),
      11, const ui.Color(0xFF888888));
  // 气泡
  var y = 96.0;
  var drawn = 0;
  for (final m in messages) {
    final bubbleH = _bubbleHeight(m);
    if (y + bubbleH > h) {
      notes.add('${messages.length - drawn} 条消息被截断');
      break;
    }
    y += 8;
    _drawBubble(canvas, m, y, bubbleH);
    y += bubbleH + 8;
    drawn++;
  }
  final picture = recorder.endRecording();
  // v1.4.34 L4：编码器可注入——生产走 dart:ui toImage→toByteData(png) 真编码；
  // 测试注入假编码器（headless flutter test 的 toImage 无 rasterizer 会挂起，
  // 真机/集成测试才走真编码）。
  final encoder = imageEncoder ?? _defaultImageEncoder;
  final bytes = await encoder(picture, _kPngWidth.toInt(), h.toInt());
  if (bytes.isEmpty) throw 'PNG 编码失败';
  return PngExportResult(
    bytes: bytes,
    notes: notes,
  );
}

Future<List<int>> _defaultImageEncoder(
    ui.Picture picture, int w, int h) async {
  final img = await picture.toImage(w, h);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  if (data == null) throw 'PNG 编码失败';
  return data.buffer.asUint8List();
}

void _drawBubble(ui.Canvas canvas, ChatMessage m, double y, double h) {
  final isUser = m.role == 'user';
  final rect = ui.Rect.fromLTWH(
      isUser ? _kPngWidth - _kPad - _kBubbleMax : _kPad, y, _kBubbleMax, h);
  final rrect = ui.RRect.fromRectAndRadius(rect, const ui.Radius.circular(10));
  canvas.drawRRect(rrect,
      ui.Paint()..color = isUser ? const ui.Color(0xFFE3F2FD) : const ui.Color(0xFFFFFFFF));
  canvas.drawRRect(
      rrect,
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const ui.Color(0xFFE0E6EC));
  // role 标签
  _drawText(canvas, isUser ? '我' : 'AI', ui.Offset(rect.left + 12, rect.top + 10), 11,
      isUser ? const ui.Color(0xFF1565C0) : const ui.Color(0xFF2E7D32),
      weight: ui.FontWeight.w600);
  // 思考（折叠标注）
  var ty = rect.top + 30;
  if (m.thinking != null && m.thinking!.trim().isNotEmpty) {
    final think = m.thinking!.trim();
    final brief = _wrapEstimate(think) > 4
        ? '${think.substring(0, _firstN(think, 80))}…'
        : think;
    _drawText(canvas, '〔思考〕$brief', ui.Offset(rect.left + 12, ty), 10,
        const ui.Color(0xFF9E9E9E));
    ty += 16;
  }
  // 正文（折行）
  final maxChars = ((_kBubbleMax - 24) / _kFontSize).floor();
  for (final line in _wrapText(m.content.trim(), maxChars)) {
    _drawText(canvas, line, ui.Offset(rect.left + 12, ty), _kFontSize,
        const ui.Color(0xFF222222));
    ty += _kFontSize * _kLineHeight;
  }
}

int _firstN(String s, int n) {
  var count = 0;
  for (var i = 0; i < s.length; i++) {
    if (count >= n) return i;
    count++;
  }
  return s.length;
}

/// 按估算字符宽折行（与 _wrapEstimate 同口径，渲染侧一致）。
List<String> _wrapText(String text, int maxChars) {
  final out = <String>[];
  for (final para in text.split('\n')) {
    if (para.isEmpty) {
      out.add('');
      continue;
    }
    var line = '';
    for (var i = 0; i < para.length; i++) {
      line += para[i];
      if (line.length >= maxChars) {
        out.add(line);
        line = '';
      }
    }
    if (line.isNotEmpty) out.add(line);
  }
  return out.isEmpty ? <String>[''] : out;
}

void _drawText(ui.Canvas canvas, String s, ui.Offset at, double size,
    ui.Color color,
    {ui.FontWeight weight = ui.FontWeight.normal}) {
  final builder = ui.ParagraphBuilder(ui.ParagraphStyle(
      textAlign: ui.TextAlign.left,
      fontSize: size,
      fontWeight: weight,
      maxLines: 1));
  builder.pushStyle(ui.TextStyle(color: color, fontSize: size));
  builder.addText(s);
  final p = builder.build()
    ..layout(const ui.ParagraphConstraints(width: 660));
  canvas.drawParagraph(p, at);
}

class PngExportResult {
  const PngExportResult({required this.bytes, required this.notes});
  final List<int> bytes;
  final List<String> notes;
}

/// 保存 PNG 到文件。
Future<String> savePngFile(PngExportResult r, String path) async {
  await File(path).writeAsBytes(r.bytes);
  return path;
}