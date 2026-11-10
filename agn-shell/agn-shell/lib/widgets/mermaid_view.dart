// v1.4.27 新增：Mermaid 源码视图组件。
// 项目当前没有 WebView / mermaid.js 依赖，因此如实提供「源码 + 可读文本」视图，
// 并明确标注「当前为源码视图，图形渲染需 WebView + mermaid.js」，
// 绝不假装已经渲染出图形。
library;

import 'package:flutter/material.dart';

import '../l10n/app_strings.dart' show AgnStrings;
import '../l10n/app_strings_extra.dart' show toolsTr;

/// 把 mermaid 源码转成可读行：识别 flowchart/graph 声明、节点声明与连线。
/// 这是纯文本降级，不是渲染；未知语法原样保留，绝不编造图形。
/// 空源码返回空串；注释行（%% 开头）跳过。
String mermaidFallbackText(String code) {
  if (code.trim().isEmpty) return '';
  final headerRe = RegExp(
    r'^(graph|flowchart|sequenceDiagram|classDiagram|stateDiagram-v2|'
    r'stateDiagram|erDiagram|pie|gantt|mindmap|timeline|journey)\b',
    caseSensitive: false,
  );
  // 第一遍：收集 `A[文字]` / `B(文字)` / `C{文字}` 的节点 id → 可读标签，
  // 让后续只写裸 id 的连线（B --> C）也能显示成可读文字。
  final declRe = RegExp(
      r'([\w.\-]+)\s*[\[\(\{]+\s*([^\]\)\}]+?)\s*[\]\)\}]+');
  final labels = <String, String>{};
  for (final raw in code.split(RegExp(r'\r\n|\n|\r'))) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('%%')) continue;
    for (final m in declRe.allMatches(line)) {
      final id = m.group(1)!;
      final label =
          m.group(2)!.replaceAll('"', '').replaceAll("'", '').trim();
      if (label.isNotEmpty && !labels.containsKey(id)) {
        labels[id] = label;
      }
    }
  }

  // 从长到短匹配，避免 '-.->' 被 '-->' 抢先截断。
  const edges = <String>['-.->', '==>', '-->', '---', '-.-', '->', '=='];
  final out = <String>[];
  for (final raw in code.split(RegExp(r'\r\n|\n|\r'))) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('%%')) continue;
    if (headerRe.hasMatch(line)) {
      out.add('图类型：$line');
      continue;
    }
    var idx = -1;
    String? token;
    for (final e in edges) {
      final i = line.indexOf(e);
      if (i >= 0 && (idx < 0 || i < idx)) {
        idx = i;
        token = e;
      }
    }
    if (token == null) {
      out.add('节点：${_nodeText(line, labels)}');
      continue;
    }
    final left = line.substring(0, idx).trim();
    var right = line.substring(idx + token.length).trim();
    var label = '';
    final labelMatch = RegExp(r'^\|([^|]*)\|').firstMatch(right);
    if (labelMatch != null) {
      label = labelMatch.group(1)!.trim();
      right = right.substring(labelMatch.end).trim();
    }
    final a = _nodeText(left, labels);
    final b = _nodeText(right, labels);
    out.add(label.isEmpty ? '$a → $b' : '$a → $b（$label）');
  }
  return out.join('\n');
}

/// 从 `A[文字]` / `A(文字)` / `A{文字}` 等形状里取出可读文字；裸 id 则查
/// labels 映射（如 B → 判断）；都取不到时退回原文，空节点如实标注「(未命名)」。
String _nodeText(String raw, Map<String, String> labels) {
  var s = raw.trim().replaceAll(RegExp(r'^[;:,]+|[;:,]+$'), '').trim();
  if (s.isEmpty) return '(未命名)';
  final shape = RegExp(r'^[\w.\-]+\s*[\[\(\{]+\s*(.+?)\s*[\]\)\}]+\s*$')
      .firstMatch(s);
  if (shape != null) {
    final t = shape.group(1)!.replaceAll('"', '').replaceAll("'", '').trim();
    if (t.isNotEmpty) return t;
  }
  final plain = s.replaceAll('"', '').replaceAll("'", '').trim();
  if (plain.isEmpty) return '(未命名)';
  return labels[plain] ?? plain;
}

/// 如实标注的 Mermaid 源码视图（非图形渲染）。
class MermaidView extends StatelessWidget {
  const MermaidView({
    super.key,
    required this.code,
    this.height = 320,
  });

  final String code;
  final double height;

  String tr(String key) => toolsTr(key, AgnStrings.locale);

  @override
  Widget build(BuildContext context) {
    final source = code;
    final readable = mermaidFallbackText(code);
    final empty = tr('tools_mermaid_empty');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: SizedBox(
          height: height,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(tr('tools_mermaid_title'),
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              // 明确声明：这是源码视图，图形渲染需要 WebView + mermaid.js。
              Text(tr('tools_mermaid_note'),
                  style: TextStyle(fontSize: 12, color: Colors.orange[800])),
              const Divider(height: 12),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(tr('tools_mermaid_source'),
                          style: const TextStyle(
                              fontSize: 12, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 4),
                      SelectableText(
                        source.trim().isEmpty ? empty : source,
                        style: const TextStyle(
                            fontSize: 12, fontFamily: 'monospace'),
                      ),
                      const SizedBox(height: 12),
                      Text(tr('tools_mermaid_readable'),
                          style: const TextStyle(
                              fontSize: 12, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 4),
                      SelectableText(readable.isEmpty ? empty : readable,
                          style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
