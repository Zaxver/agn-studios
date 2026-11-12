/// v1.4.30：渲染配置模型 + 纯函数。
///
/// 与后端 `agn-server/lib/transformers.dart::defaultRenderConfig()` 的 7 个键
/// 一一对应；纯 Dart，不依赖 flutter、不接全局 `tr()`、不修改任何 l10n 字典。
library;

final RegExp _kLineSplit = RegExp(r'\r\n|\n|\r');

/// 消息渲染开关集合。
///
/// 构造期即对 [thinkExpandLines]（0..20）与 [fontScale]（0.8..1.6）做 clamp，
/// 因此无论 `const RenderConfig(...)`、运行时构造还是 [fromMap]，越界值都会被约束。
class RenderConfig {
  const RenderConfig({
    this.mermaid = true,
    this.codeLineNumbers = true,
    this.collapsibleCode = false,
    this.quoteHighlight = true,
    this.latex = true,
    int thinkExpandLines = 5,
    double fontScale = 1.0,
  })  : thinkExpandLines = thinkExpandLines < 0
            ? 0
            : (thinkExpandLines > 20 ? 20 : thinkExpandLines),
        fontScale = fontScale < 0.8
            ? 0.8
            : (fontScale > 1.6 ? 1.6 : fontScale);

  /// 接受的精确键名：
  /// `mermaid` / `code_line_numbers` / `collapsible_code` / `quote_highlight` /
  /// `latex` / `think_expand_lines` / `font_scale`。
  /// 值类型容错（字符串 bool / 字符串数字 / num / 非法值回退），未知键忽略。
  factory RenderConfig.fromMap(Map<String, dynamic> m) {
    return RenderConfig(
      mermaid: _asBool(m['mermaid'], true),
      codeLineNumbers: _asBool(m['code_line_numbers'], true),
      collapsibleCode: _asBool(m['collapsible_code'], false),
      quoteHighlight: _asBool(m['quote_highlight'], true),
      latex: _asBool(m['latex'], true),
      thinkExpandLines:
          _asInt(m['think_expand_lines'], 5).clamp(0, 20).toInt(),
      fontScale: _asDouble(m['font_scale'], 1.0).clamp(0.8, 1.6).toDouble(),
    );
  }

  final bool mermaid;
  final bool codeLineNumbers;
  final bool collapsibleCode;
  final bool quoteHighlight;
  final bool latex;
  final int thinkExpandLines;
  final double fontScale;

  /// 输出与后端 `defaultRenderConfig()` 同构的规范化 map（值已 clamp）。
  Map<String, dynamic> toMap() => <String, dynamic>{
        'mermaid': mermaid,
        'code_line_numbers': codeLineNumbers,
        'collapsible_code': collapsibleCode,
        'quote_highlight': quoteHighlight,
        'latex': latex,
        'think_expand_lines': thinkExpandLines,
        'font_scale': fontScale,
      };
}

bool _asBool(dynamic v, bool fallback) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    switch (v.toLowerCase().trim()) {
      case 'true':
      case '1':
      case 'yes':
      case 'on':
        return true;
      case 'false':
      case '0':
      case 'no':
      case 'off':
        return false;
    }
  }
  return fallback;
}

int _asInt(dynamic v, int fallback) {
  if (v is int) return v;
  if (v is num) return v.isFinite ? v.round() : fallback;
  if (v is String) return int.tryParse(v.trim()) ?? fallback;
  return fallback;
}

double _asDouble(dynamic v, double fallback) {
  final double d = v is num
      ? v.toDouble()
      : (v is String ? (double.tryParse(v.trim()) ?? fallback) : fallback);
  return d.isFinite ? d : fallback;
}

/// 每行 → `" 1│ text"` 形式；行号按最大行号宽度右对齐（至少 1 列，前置 1 空格）。
/// 空串返回空列表；`\r\n` / `\n` / `\r` 均按单换行切分。
List<String> numberedLines(String code) {
  if (code.isEmpty) return <String>[];
  final lines = code.split(_kLineSplit);
  final width = lines.length.toString().length;
  return <String>[
    for (var i = 0; i < lines.length; i++)
      ' ${(i + 1).toString().padLeft(width)}│ ${lines[i]}',
  ];
}

/// 仅保留尾部 [expandLines] 行；`<= 0` 表示不截断、返回全文。
/// 无需截断时原样返回（保留 CRLF）；截断后以 `\n` 规范化连接。
String thinkingTail(String text, int expandLines) {
  if (expandLines <= 0 || text.isEmpty) return text;
  final lines = text.split(_kLineSplit);
  if (lines.length <= expandLines) return text;
  return lines.sublist(lines.length - expandLines).join('\n');
}

/// 是否需要折叠代码块：开关打开且行数 > 12。
bool shouldCollapseCode(String code, RenderConfig c) {
  if (!c.collapsibleCode || code.isEmpty) return false;
  return code.split(_kLineSplit).length > 12;
}

/// 抽取以 `>` 开头的引用行内容：剥离 `>` 与紧随的一个空格、去重、保序，
/// 空引用行跳过。`\r\n` / `\n` / `\r` 均按单换行切分。
List<String> quoteSpans(String text) {
  final seen = <String>{};
  final out = <String>[];
  for (final raw in text.split(_kLineSplit)) {
    final line = raw.trimLeft();
    if (!line.startsWith('>')) continue;
    var content = line.substring(1);
    if (content.startsWith(' ')) content = content.substring(1);
    final q = content.trim();
    if (q.isEmpty) continue;
    if (seen.add(q)) out.add(q);
  }
  return out;
}

/// 正文有效字号：`base * fontScale`（fontScale 已在构造期 clamp）。
double effectiveFontScale(double base, RenderConfig c) => base * c.fontScale;
