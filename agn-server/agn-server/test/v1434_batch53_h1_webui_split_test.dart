// v1.4.34 审计 H1（第五十三批）：WebUI 模块化拆分回归测试。
//
// H1A：四模块常量非空且结构完整（head 含 <!DOCTYPE、style 含 :root、
//      body 含 <body>、js 含 bootstrap()）
// H1B：组装层 miniWebUiV2 拼装后结构完整（DOCTYPE..</body></html> 闭环）
// H1C：__AGN_VERSION__ 占位符保留（bootstrap.dart 替换契约不破坏）
// H1D：模块文件确实拆分（主文件不再是 1,013 行巨型常量）
library;

import 'dart:io';
import 'package:agn_server/web_ui_v2.dart';
import 'package:agn_server/web_ui_head.dart';
import 'package:agn_server/web_ui_style.dart';
import 'package:agn_server/web_ui_body.dart';
import 'package:agn_server/web_ui_js.dart';
import 'package:test/test.dart';

void main() {
  test('H1A 四模块常量结构完整', () {
    expect(webUiHeadBlock.contains('<!DOCTYPE html>'), isTrue);
    expect(webUiHeadBlock.contains('__AGN_VERSION__'), isTrue);
    expect(webUiStyleBlock.contains(':root'), isTrue);
    expect(webUiStyleBlock.startsWith('<style>'), isTrue);
    expect(webUiStyleBlock.endsWith('</style>'), isTrue);
    expect(webUiBodyBlock.startsWith('<body>'), isTrue);
    expect(webUiJsBlock.contains('bootstrap()'), isTrue);
  });

  test('H1B 组装层拼装闭环', () {
    expect(miniWebUiV2.startsWith('<!DOCTYPE html>'), isTrue);
    expect(miniWebUiV2.contains('</body></html>'), isTrue);
    // head/style/body/js 四块都真实参与组装
    expect(miniWebUiV2.contains(':root'), isTrue);
    expect(miniWebUiV2.contains('bootstrap()'), isTrue);
    // 结构顺序正确
    final iStyle = miniWebUiV2.indexOf('<style>');
    final iBody = miniWebUiV2.indexOf('<body>');
    final iScript = miniWebUiV2.indexOf('<script>');
    expect(iStyle < iBody, isTrue, reason: 'style 应在 body 前');
    expect(iBody < iScript, isTrue, reason: 'body 应在 script 前');
  });

  test('H1C __AGN_VERSION__ 占位符保留（替换契约不破坏）', () {
    // bootstrap.dart:727 用 replaceAll('__AGN_VERSION__', agnSoftwareVersion)
    // 组装后占位符必须原样保留（title/header/footer/JS 变量四处以上）
    final count = '__AGN_VERSION__'.allMatches(miniWebUiV2).length;
    expect(count, greaterThanOrEqualTo(3),
        reason: '占位符应保留至少 3 处（实测 $count）');
  });

  test('H1D 模块化确实拆分（巨型单常量消解）', () {
    // 主文件不再是千行字符串常量：读源码行数验证
    final src = File('lib/web_ui_v2.dart').readAsStringSync();
    final lines = src.split('\n');
    expect(lines.length, lessThan(30),
        reason: '组装层应保持极简（实测 ${lines.length} 行）');
    expect(webUiJsBlock.length, greaterThan(30000),
        reason: 'JS 主体（~40k chars）应完整在独立模块');
  });
}
