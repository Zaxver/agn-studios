/// v1.4.30：把 7 个渲染开关真正作用到消息渲染的 `StatelessWidget`。
///
/// 仅用 `flutter/material.dart` 与已存在的 `MermaidView`，不引入新依赖、
/// 不接全局 `tr()`（中文一律常量字面量）、不做 HTML（Flutter 原生 Text，无 XSS）。
library;

import 'package:flutter/material.dart';

import '../services/render_config.dart';
import 'chart_view.dart';
import 'mermaid_view.dart';

const double _kBaseFontSize = 14.0;
const int _kPreviewLines = 6;

final RegExp _kLineSplit = RegExp(r'\r\n|\n|\r');
final RegExp _kBlockPattern = RegExp(
  r'```([A-Za-z0-9_+-]*)[ \t]*\r?\n?([\s\S]*?)```|<think>([\s\S]*?)</think>',
  caseSensitive: false,
);
final RegExp _kUrlPattern = RegExp(r'https?://[^\s]+');

/// 按 [config] 展示消息：代码块行号 / 超长折叠（展开按钮）/ 引用行高亮 /
/// 正文字号缩放 / 思考尾部截断 / mermaid 真渲染或源码回退 / 公式源码开关。
///
/// 构造签名：`ConfigurableContentView({required String text,
/// required RenderConfig config, void Function(String url)? onLinkTap})`。
/// 关键元素均带 `Key`（见 [_KeyAlloc]），便于 widget 测试定位。
class ConfigurableContentView extends StatelessWidget {
  const ConfigurableContentView({
    super.key,
    required this.text,
    required this.config,
    this.onLinkTap,
  });

  final String text;
  final RenderConfig config;
  final void Function(String url)? onLinkTap;

  @override
  Widget build(BuildContext context) {
    final fontSize = effectiveFontScale(_kBaseFontSize, config);
    final alloc = _KeyAlloc();
    final children = <Widget>[];
    for (final block in _parse(text)) {
      switch (block.kind) {
        case _BlockKind.text:
          children.addAll(_textChildren(block.content, fontSize, alloc));
          break;
        case _BlockKind.think:
          children.add(_thinkView(block.content, fontSize, alloc.thinkKey()));
          break;
        case _BlockKind.code:
          children.add(_codeView(block, fontSize, alloc));
          break;
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  List<Widget> _textChildren(
      String block, double fontSize, _KeyAlloc alloc) {
    final out = <Widget>[];
    for (final raw in block.split(_kLineSplit)) {
      if (raw.isEmpty) {
        out.add(const SizedBox(height: 4));
        continue;
      }
      final line = raw;
      final isQuote = line.trimLeft().startsWith('>');
      if (isQuote && config.quoteHighlight) {
        var content = line.trimLeft().substring(1);
        if (content.startsWith(' ')) content = content.substring(1);
        final shown = content.trimRight().isEmpty ? ' ' : content;
        out.add(Container(
          key: alloc.quoteKey(),
          width: double.infinity,
          margin: const EdgeInsets.symmetric(vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: const BoxDecoration(
            color: Color(0xFFE8F0FE),
            border: Border(
              left: BorderSide(color: Color(0xFF1976D2), width: 3),
            ),
          ),
          child: Text(shown, style: TextStyle(fontSize: fontSize)),
        ));
        continue;
      }

      final trimmed = line.trim();
      if (trimmed.startsWith(r'$$') &&
          trimmed.endsWith(r'$$') &&
          trimmed.length > 4) {
        final formula = trimmed.substring(2, trimmed.length - 2);
        if (config.latex) {
          // 如实显示 LaTeX 源码（无渲染引擎，不伪造公式图形）。
          out.add(Container(
            key: alloc.latexKey(),
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
            child: Text(formula,
                style: TextStyle(fontSize: fontSize, fontFamily: 'monospace')),
          ));
        } else {
          out.add(Text(formula, style: TextStyle(fontSize: fontSize)));
        }
        continue;
      }

      final url = onLinkTap == null
          ? null
          : _kUrlPattern.firstMatch(line)?.group(0);
      if (url != null) {
        out.add(GestureDetector(
          key: alloc.linkKey(),
          onTap: () => onLinkTap!(url),
          child: Text(
            line,
            style: TextStyle(
              fontSize: fontSize,
              color: const Color(0xFF1976D2),
              decoration: TextDecoration.underline,
            ),
          ),
        ));
      } else {
        out.add(Text(line, style: TextStyle(fontSize: fontSize)));
      }
    }
    return out;
  }

  Widget _thinkView(String content, double fontSize, Key key) {
    final shown = thinkingTail(content.trim(), config.thinkExpandLines);
    return Container(
      key: key,
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8E1),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text('思考',
              style: TextStyle(fontSize: fontSize - 2, color: Colors.grey)),
          Text(shown, style: TextStyle(fontSize: fontSize)),
        ],
      ),
    );
  }

  Widget _codeView(_Block block, double fontSize, _KeyAlloc alloc) {
    if (block.lang == 'mermaid' && config.mermaid) {
      return MermaidView(
        key: alloc.mermaidKey(),
        code: block.content,
        height: 240,
      );
    }
    // v1.4.34 审计 L9：chart 块（后端 chart_display 工具输出）真渲染。
    if (block.lang == 'chart') {
      return ChartView(
        key: alloc.chartKey(),
        code: block.content,
        height: 240,
      );
    }
    final showLineNumbers = config.codeLineNumbers;
    final collapsible = shouldCollapseCode(block.content, config);
    return _CodeBlock(
      key: alloc.codeKey(),
      code: block.content,
      showLineNumbers: showLineNumbers,
      collapsible: collapsible,
      fontSize: fontSize,
      lineNumbersKey: showLineNumbers ? alloc.lineNumbersKey() : null,
      expandKey: collapsible ? alloc.expandKey() : null,
    );
  }
}

enum _BlockKind { text, code, think }

class _Block {
  const _Block(this.kind, this.content, {this.lang = ''});

  final _BlockKind kind;
  final String content;
  final String lang;
}

/// 把 [source] 切成围栏代码块 / `<think>` 块 / 普通文本块，保持原始顺序。
/// 闭合围栏前的一个换行会被剥离，避免多出一个空行号。
List<_Block> _parse(String source) {
  final out = <_Block>[];
  var cursor = 0;
  for (final m in _kBlockPattern.allMatches(source)) {
    if (m.start > cursor) {
      out.add(_Block(_BlockKind.text, source.substring(cursor, m.start)));
    }
    final think = m.group(3);
    if (think != null) {
      out.add(_Block(_BlockKind.think, think));
    } else {
      final lang = (m.group(1) ?? '').trim().toLowerCase();
      final code = (m.group(2) ?? '').replaceFirst(RegExp(r'\r?\n$'), '');
      out.add(_Block(_BlockKind.code, code, lang: lang));
    }
    cursor = m.end;
  }
  if (cursor < source.length) {
    out.add(_Block(_BlockKind.text, source.substring(cursor)));
  }
  return out;
}

/// 规范 Key 全局唯一分配器：同类元素的第 1 个使用规范名，其余加序号后缀，
/// 避免同一父级下重复 Key 触发 Flutter debug 断言。
class _KeyAlloc {
  int _quote = 0;
  int _think = 0;
  int _code = 0;
  int _lineNumbers = 0;
  int _expand = 0;
  int _mermaid = 0;
  int _chart = 0;
  int _latex = 0;
  int _link = 0;

  Key quoteKey() => _next('quote_highlight', _quote++);
  Key thinkKey() => _next('thinking_tail', _think++);
  Key codeKey() => _next('code_block', _code++);
  Key lineNumbersKey() => _next('code_line_numbers', _lineNumbers++);
  Key expandKey() => _next('code_expand', _expand++);
  Key mermaidKey() => _next('mermaid_view', _mermaid++);
  Key chartKey() => _next('chart_view', _chart++);
  Key latexKey() => _next('latex', _latex++);
  Key linkKey() => _next('link_tap', _link++);

  static Key _next(String base, int index) =>
      index == 0 ? Key(base) : Key('${base}_$index');
}

/// 代码块源码视图：行号 / 折叠状态由内部 State 管理（顶层仍是 StatelessWidget）。
class _CodeBlock extends StatefulWidget {
  const _CodeBlock({
    super.key,
    required this.code,
    required this.showLineNumbers,
    required this.collapsible,
    required this.fontSize,
    this.lineNumbersKey,
    this.expandKey,
  });

  final String code;
  final bool showLineNumbers;
  final bool collapsible;
  final double fontSize;
  final Key? lineNumbersKey;
  final Key? expandKey;

  @override
  State<_CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<_CodeBlock> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final displayLines = widget.showLineNumbers
        ? numberedLines(widget.code)
        : widget.code.split(_kLineSplit);
    final collapsed = widget.collapsible && !_expanded;
    final maxLines = collapsed && displayLines.length > _kPreviewLines
        ? _kPreviewLines
        : displayLines.length;
    final visible = displayLines.sublist(0, maxLines);

    final codeColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final l in visible)
          Text(l,
              style: TextStyle(
                  fontSize: widget.fontSize, fontFamily: 'monospace')),
        if (maxLines < displayLines.length)
          Text('… 共 ${displayLines.length} 行，点击展开 …',
              style: TextStyle(
                  fontSize: widget.fontSize - 2, color: Colors.grey)),
      ],
    );

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFFF6F8FA),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: const Color(0xFFDDDDDD)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          KeyedSubtree(key: widget.lineNumbersKey, child: codeColumn),
          if (widget.collapsible)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: widget.expandKey,
                onPressed: () => setState(() => _expanded = !_expanded),
                child: Text(_expanded ? '收起代码' : '展开代码'),
              ),
            ),
        ],
      ),
    );
  }
}
