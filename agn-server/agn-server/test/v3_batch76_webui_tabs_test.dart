// v3 审计报告 7.1 WebUI 完整版（第七十六批）：管理四 tab 静态回归测试。
//
// T1) 四模块拼装后 HTML 含 4 个新 tab 按钮 data-tab 属性 + 对应区块渲染入口
//     （新 tab 内容均为 JS 动态渲染进 settingsBody，按钮 data-tab 为锚点）；
// T2) JS 模块（web_ui_js + web_ui_tab_admin）含 4 个新 tab 的初始化函数与
//     REST 路径字符串（'/api/providers'、'/api/memories'、'/api/usage/records' 等）；
// T3) 既有八 tab（perm/adv/stats/trig/phrase/inbox/search/translate）的 data-tab
//     全部仍在（零回归断言）；
// T4) 新 tab 的 switchTab 分支函数名与 tab 初始化函数一一对应（防拼装错位）；
// T5) 手机断点 @media(max-width) 与既有 @media(prefers-color-scheme) 断点仍存在。
library;
import 'package:agn_server/web_ui_v2.dart';
import 'package:agn_server/web_ui_head.dart';
import 'package:agn_server/web_ui_style.dart';
import 'package:agn_server/web_ui_body.dart';
import 'package:agn_server/web_ui_js.dart';
import 'package:agn_server/web_ui_tab_admin.dart';
import 'package:test/test.dart';

void main() {
  final html = miniWebUiV2;
  test('T1: 拼装后含 4 个新 tab 按钮 data-tab 属性 + 渲染锚点', () {
    // 4 个新 tab 按钮（settingsTabs 内 data-tab 锚点 + switchTab 调用）
    for (final k in [
      'data-tab="prov"',
      'data-tab="psn"',
      'data-tab="mem"',
      'data-tab="usage"',
      "switchTab('prov')",
      "switchTab('psn')",
      "switchTab('mem')",
      "switchTab('usage')",
      // 新 tab 的内容容器（JS 动态渲染区块 id，防丢区块；JS 字符串内为单引号）
      "id='fetchOut'",
      "id='skImportOut'",
      "id='consOut'",
      "id='usageChart'",
      "id='usageRecords'",
    ]) {
      expect(html.contains(k), isTrue, reason: '缺少新 tab 标识: $k');
    }
  });

  test('T2: JS 含 4 个新 tab 初始化函数与 REST 路径字符串', () {
    final js = webUiJsBlock;
    expect(js.contains(webUiTabAdminJs), isTrue,
        reason: 'webUiJsBlock 必须完整拼接 webUiTabAdminJs 逻辑块');
    // 初始化函数
    for (final f in [
      'tabProvModels',
      'tabPersonasSkills',
      'tabMemories',
      'tabUsage',
    ]) {
      expect(js.contains('function $f('), isTrue, reason: '缺少初始化函数 $f');
    }
    // REST 路径（渠道/模型）
    for (final p in [
      '"/api/providers"',
      '"/api/keys"',
      '"/api/models"',
      '"/api/models/fetch"',
      '"/api/providers/test"',
    ]) {
      expect(js.contains(p), isTrue, reason: '缺少 REST 路径 $p');
    }
    // REST 路径（人格/技能）
    for (final p in [
      '"/api/personas"',
      '"/api/skills"',
      '"/api/skill-repo"',
      '"/api/skills/import"',
    ]) {
      expect(js.contains(p), isTrue, reason: '缺少 REST 路径 $p');
    }
    // REST 路径（记忆库 + 巩固；端点名按 bootstrap.dart 实际实现核对）
    for (final p in [
      '"/api/memories"',
      '"/api/memory/consolidation/run"',
    ]) {
      expect(js.contains(p), isTrue, reason: '缺少 REST 路径 $p');
    }
    // REST 路径（使用统计：查询串 + 聚合参数）
    expect(js.contains('"/api/usage/records?'), isTrue,
        reason: '缺少 /api/usage/records 查询');
    expect(js.contains('aggregate='), isTrue, reason: '缺少 aggregate 聚合参数');
  });

  test('T3: 既有八 tab 的 data-tab 全部仍在（零回归）', () {
    for (final k in [
      'data-tab="perm"',
      'data-tab="adv"',
      'data-tab="stats"',
      'data-tab="trig"',
      'data-tab="phrase"',
      'data-tab="inbox"',
      'data-tab="search"',
      'data-tab="translate"',
      // 既有八 tab 的初始化函数与端点同样保留
      'function tabPerm()',
      'function tabAdv()',
      'function tabStats()',
      'function tabTrig()',
      'function tabPhrase()',
      'function tabInbox()',
      'function tabSearch()',
      'function tabTranslate()',
    ]) {
      expect(html.contains(k), isTrue, reason: '既有 tab 回归缺失: $k');
    }
  });

  test('T4: 新 tab switchTab 分支与初始化函数名一一对应（防拼装错位）', () {
    const pairs = [
      ['tab==="prov"', 'function tabProvModels('],
      ['tab==="psn"', 'function tabPersonasSkills('],
      ['tab==="mem"', 'function tabMemories('],
      ['tab==="usage"', 'function tabUsage('],
    ];
    for (final p in pairs) {
      expect(html.contains(p[0]), isTrue, reason: 'switchTab 缺分支 ${p[0]}');
      expect(html.contains(p[1]), isTrue, reason: '缺初始化函数 ${p[1]}');
      // 分支调用名须为去掉 tab=== 前缀后的函数名（"prov" → tabProvModels 等）
      final branch = p[0].split('===')[1].replaceAll('"', '');
      final called = {
        'prov': 'tabProvModels()',
        'psn': 'tabPersonasSkills()',
        'mem': 'tabMemories()',
        'usage': 'tabUsage()',
      }[branch]!;
      expect(html.contains('else if(${p[0]}) $called'), isTrue,
          reason: 'switchTab 分支 $branch 未正确调用 $called');
    }
    // data-tab 锚点 → switchTab 参数一致性
    for (final t in ['prov', 'psn', 'mem', 'usage']) {
      expect(html.contains('data-tab="$t"'), isTrue, reason: '缺 data-tab="$t"');
      expect(html.contains("switchTab('$t')"), isTrue,
          reason: '按钮 onclick 缺 switchTab(\'$t\')');
    }
  });

  test('T5: @media 断点仍存在（prefers-color-scheme + 手机 max-width）', () {
    expect(webUiStyleBlock.contains('@media (prefers-color-scheme: light)'),
        isTrue,
        reason: '既有深/浅色自适应断点不得移除');
    expect(webUiStyleBlock.contains('@media (max-width:720px)'), isTrue,
        reason: '手机布局断点 @media(max-width) 应存在');
  });

  test('T5b: 四模块真实参与拼装（head/body 与组装层闭环）', () {
    // T1 的「四模块拼装后」前提：head 与 body 模块内容真实出现在最终 HTML
    expect(webUiHeadBlock.contains('<!DOCTYPE html>'), isTrue);
    expect(webUiBodyBlock.contains('data-tab="prov"'), isTrue,
        reason: 'body 模块应含新 tab 按钮锚点');
    expect(webUiBodyBlock.contains('data-tab="usage"'), isTrue);
    expect(miniWebUiV2.contains('AGN WebUI · v__AGN_VERSION__ · 简要版'), isTrue,
        reason: 'head 模块标题应保留在拼装结果');
  });
}
