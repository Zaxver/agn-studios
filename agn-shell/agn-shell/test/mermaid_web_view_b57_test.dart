// v3 报告 B6（第五十七批）：Mermaid 全量渲染回归。
// buildMermaidHtml 纯函数（转义/主题/asset 引用）+ 派发语义（gantt 等超集
// 图型走 WebView、flowchart 仍走自绘）+ 既有 mermaidFallbackText 零回归。
library;
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/widgets/mermaid_web_view.dart';
import 'package:agn_app/widgets/mermaid_view.dart' show mermaidFallbackText;
import 'package:agn_app/widgets/mermaid_graph.dart';

void main() {
  test('M1 buildMermaidHtml：源码转义嵌入（XSS 防护）', () {
    final html = buildMermaidHtml('graph TD\nA[x & <y>] --> B');
    expect(html, contains('x &amp; &lt;y&gt;'));
    expect(html, contains('<pre class="mermaid">'));
  });

  test('M2 buildMermaidHtml：本地 asset 引用 + 零网络依赖', () {
    final html = buildMermaidHtml('graph TD; A-->B');
    expect(html, contains('asset:///assets/html/mermaid.min.js'));
    expect(html, isNot(contains('http://')));
    expect(html, isNot(contains('https://')));
  });

  test('M3 buildMermaidHtml：明暗主题色注入', () {
    final light = buildMermaidHtml('graph TD; A-->B');
    final dark = buildMermaidHtml('graph TD; A-->B', dark: true);
    expect(light, contains('#fef7ff'));
    expect(dark, contains('#1c1b1f'));
    expect(light, contains("background: '#fef7ff'"));
    expect(dark, contains("background: '#1c1b1f'"));
  });

  test('M4 buildMermaidHtml：mermaid.initialize 主题变量', () {
    final html = buildMermaidHtml('pie\n"A": 1');
    expect(html, contains('mermaid.initialize'));
    expect(html, contains('startOnLoad: true'));
    expect(html, contains('mainBkg'));
    expect(html, contains('actorBkg'));
    expect(html, contains('taskBkgColor'));
  });

  test('M5 派发语义：gantt/pie/class/state 超集图型 supported=false', () {
    for (final code in [
      'gantt\ntitle T\ndateFormat YYYY-MM-DD\nsection S\na1 : 2024-01-01, 1d',
      'pie "A": 1',
      'classDiagram\nclass A\nclass B\nA --> B',
      'stateDiagram-v2\n[*] --> S1\nS1 --> [*]',
    ]) {
      final g = parseMermaid(code);
      expect(g.supported, isFalse, reason: '超集图型应 unsupported: $code');
    }
  });

  test('M6 派发语义：flowchart/sequenceDiagram 仍自绘（supported=true）', () {
    expect(parseMermaid('graph TD\nA --> B').supported, isTrue);
    expect(
        parseMermaid('sequenceDiagram\nA->>B: hi').direction, 'SEQ');
  });

  test('M7 既有 mermaidFallbackText 零回归', () {
    final text = mermaidFallbackText('graph TD\nA[开始] --> B{判断}');
    expect(text, contains('开始 → 判断'));
    final gantt = mermaidFallbackText('gantt\ntitle T');
    expect(gantt, contains('图类型：gantt'));
  });

  test('M8 空源码安全（不抛）', () {
    expect(buildMermaidHtml(''), isA<String>());
    expect(buildMermaidHtml(''), contains('<pre class="mermaid"></pre>'));
  });
}
