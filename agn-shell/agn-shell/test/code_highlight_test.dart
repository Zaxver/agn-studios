// v1.4.34 · 审计 C4（第四十八批）：轻量语法高亮引擎单测。
//
// C1：isPreviewableText 按扩展名判定（代码/配置/文本 true；二进制 false）
// C2：tokenizeLine 各语言要素（注释/字符串/数字/关键词/类型）
// C3：转义字符串/三引号/十六进制数字边界
library;
import 'package:agn_app/services/code_highlight.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('C1 isPreviewableText 按扩展名判定', () {
    expect(isPreviewableText('main.dart'), isTrue);
    expect(isPreviewableText('config.json'), isTrue);
    expect(isPreviewableText('README.md'), isTrue);
    expect(isPreviewableText('run.sh'), isTrue);
    expect(isPreviewableText('app.kt'), isTrue);
    expect(isPreviewableText('a.bin'), isFalse, reason: '二进制不预览');
    expect(isPreviewableText('photo.png'), isFalse);
    expect(isPreviewableText('noext'), isFalse, reason: '无扩展名不预览');
    expect(isPreviewableText('.gitignore'), isFalse, reason: '点开头无后缀名');
  });

  test('C2 tokenizeLine dart 要素', () {
    final toks = tokenizeLine('final x = 42; // note', 'dart');
    // final 是关键词，42 是数字，// note 是注释
    expect(toks.any((t) => t.kind == 'keyword' && t.text == 'final'), isTrue);
    expect(toks.any((t) => t.kind == 'number' && t.text == '42'), isTrue);
    expect(toks.any((t) => t.kind == 'comment' && t.text.contains('note')),
        isTrue);
  });

  test('C2b tokenizeLine 字符串与类型', () {
    final toks = tokenizeLine('var s = "hello"; print(s);', 'dart');
    expect(toks.any((t) => t.kind == 'string' && t.text == '"hello"'), isTrue);
    expect(toks.any((t) => t.kind == 'keyword' && t.text == 'var'), isTrue);
    expect(toks.any((t) => t.kind == 'builtin' && t.text == 'print'), isTrue);
    final toks2 = tokenizeLine('String name = \"a\";', 'dart');
    // String 首字母大写 → type
    expect(toks2.any((t) => t.kind == 'type' && t.text == 'String'), isTrue);
  });

  test('C2c tokenizeLine python # 注释与 True/False', () {
    final toks = tokenizeLine('x = True  # flag', 'py');
    expect(toks.any((t) => t.kind == 'keyword' && t.text == 'True'), isTrue);
    expect(toks.any((t) => t.kind == 'comment' && t.text.contains('flag')),
        isTrue);
  });

  test('C2d tokenizeLine shell echo 与 dollar-var', () {
    final toks = tokenizeLine('echo \"hello \$HOME\"', 'sh');
    expect(toks.any((t) => t.kind == 'keyword' && t.text == 'echo'), isTrue,
        reason: 'sh 关键词集含 echo');
    expect(
        toks.any((t) => t.kind == 'string' && t.text.contains('HOME')), isTrue);
  });

  test('C3 转义字符串不提前闭合', () {
    final toks = tokenizeLine(r'var s = "a\"b";', 'dart');
    final s = toks.firstWhere((t) => t.kind == 'string');
    expect(s.text, r'"a\"b"');
  });

  test('C3b 十六进制数字', () {
    final toks = tokenizeLine('v = 0xFF;', 'c');
    expect(toks.any((t) => t.kind == 'number' && t.text == '0xFF'), isTrue);
  });

  test('C3c 空行与纯符号行不崩溃', () {
    expect(tokenizeLine('', 'dart'), isEmpty);
    expect(tokenizeLine('   ', 'dart').length, 1);
    expect(tokenizeLine('{}();', 'dart').isNotEmpty, isTrue);
  });

  test('C3d 拼接还原（token 文本顺序连接等于原行）', () {
    const line = 'if (count >= 10) { return \"done\"; } // end';
    final toks = tokenizeLine(line, 'dart');
    expect(toks.map((t) => t.text).join(), line);
  });
}