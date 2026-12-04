// v5 插件生态域批次（P0-11/12 + P1-13/14/27 + P2-10~13）：
// WebUI/前端接线静态回归测试（与第七十六批 webui tabs / 78 批 plugins_b78
// 先例一致——纯静态结构断言，无真机依赖，不 pumpWidget）。
//
//   T1) WebUI 插件管理 tab（P2-13）：body 按钮 data-tab="plugins" +
//       switchTab('plugins') + JS 分支 tabPlugins()；
//   T2) WebUI 插件 tab 消费 6 个既有 REST 端点（tool-pkgs 列表/安装链
//       install-dsh/install/卸载 + msgmenu + views）；
//   T3) P2-12：WebUI view JSON 渲染函数 renderViewNode（绑定路径
//       原样展示，不求值）存在；
//   T4) P1-13：extras_screen 安装区（npm 入口 + manifest 入口 + 卸载
//       按钮）与 agn_api 客户端方法（installDsh/installToolPkg/
//       uninstallToolPkg/pluginMsgMenu/pluginViews）真实存在；
//   T5) P1-27：main_screen 插件菜单动态合并（_pluginMenuEntries +
//       PopupMenuItem<Map<String, dynamic>> 分流 + _runPluginMsgAction
//       走 pluginInvoke）；
//   T6) P2-10：settings_screen GitHub 导入语义标注（技能文档 vs 插件包
//       通道指引）；
//   T7) toolPkgInstallPlan 客户端方法首次有调用方（P1-13 修复根因）；
//   T8) l10n 插件词条八语言齐全（extras_plugins_* 14 词条 + 插件执行失败）。
library;
import 'dart:io';
import 'package:test/test.dart';

void main() {
  // 定位策略：本测试从 agn-server/agn-server 目录运行（dart test）；
  // 前端 agn-shell 在 worktree 的 ../../agn-shell/agn-shell。
  final root = Directory.current.path;
  final serverDir = '$root/lib';
  final shell = '$root/../../agn-shell/agn-shell';
  final webBody = File('$serverDir/web_ui_body.dart').readAsStringSync();
  final webJs = File('$serverDir/web_ui_js.dart').readAsStringSync();
  final webTabPlugins =
      File('$serverDir/web_ui_tab_plugins.dart').readAsStringSync();
  final api = File('$shell/lib/services/agn_api.dart').readAsStringSync();
  final extras =
      File('$shell/lib/screens/extras_screen.dart').readAsStringSync();
  final mainScreen =
      File('$shell/lib/screens/main_screen.dart').readAsStringSync();
  final settings =
      File('$shell/lib/screens/settings_screen.dart').readAsStringSync();
  final l10n =
      File('$shell/lib/l10n/app_strings_extra.dart').readAsStringSync();
  test('T1: WebUI 插件 tab 按钮 + switchTab 分支', () {
    expect(webBody.contains('data-tab="plugins"'), isTrue);
    expect(webBody.contains("switchTab('plugins')"), isTrue);
    expect(webJs.contains('else if(tab==="plugins") tabPlugins();'), isTrue);
    expect(webJs.contains('webUiTabPluginsJs'), isTrue);
  });
  test('T2: WebUI 插件 tab 消费 6 个既有 REST 端点', () {
    for (final ep in [
      '/api/tool-pkgs',
      '/api/tool-pkgs/install-dsh',
      '/api/tool-pkgs/install',
      '/api/plugins/msgmenu',
    ]) {
      expect(webTabPlugins.contains(ep), isTrue, reason: ep);
    }
    // DELETE 经 URL 拼接（'/api/tool-pkgs/'+enc）。
    expect(webTabPlugins.contains('method:"DELETE"'), isTrue);
    // views 端点（GET /api/plugins/<name>/views）。
    expect(webTabPlugins.contains('/views'), isTrue);
  });
  test('T3: P2-12 view JSON 渲染函数存在', () {
    expect(webTabPlugins.contains('function renderViewNode'), isTrue);
    expect(webTabPlugins.contains('function showPluginViews'), isTrue);
    // 绑定以路径文本如实展示（不求值）。
    expect(webTabPlugins.contains('data.path') || webTabPlugins.contains('text.\$'), isTrue);
  });
  test('T4: P1-13 前端安装 UI + 客户端方法', () {
    // extras_screen 安装区。
    expect(extras.contains('_buildPluginInstallSection'), isTrue);
    expect(extras.contains('_installDsh'), isTrue);
    expect(extras.contains('_previewInstallPlan'), isTrue);
    expect(extras.contains('_installManifest'), isTrue);
    expect(extras.contains('_uninstallPlugin'), isTrue);
    expect(extras.contains("tr('extras_plugins_install')"), isTrue);
    // agn_api 客户端方法。
    expect(api.contains('installDsh'), isTrue);
    expect(api.contains('installToolPkg'), isTrue);
    expect(api.contains('uninstallToolPkg'), isTrue);
    expect(api.contains('pluginMsgMenu'), isTrue);
    expect(api.contains('pluginViews'), isTrue);
    expect(api.contains("'/api/tool-pkgs/install-dsh'"), isTrue);
    expect(api.contains("'DELETE', '/api/tool-pkgs/"), isTrue);
  });
  test('T5: P1-27 main_screen 插件菜单动态合并', () {
    expect(mainScreen.contains('_loadPluginMenuEntries'), isTrue);
    expect(mainScreen.contains('_pluginMenuEntries'), isTrue);
    expect(mainScreen.contains('PopupMenuItem<Map<String, dynamic>>'), isTrue);
    expect(mainScreen.contains('_runPluginMsgAction'), isTrue);
    expect(mainScreen.contains('pluginInvoke'), isTrue);
    // 后端就绪时机拉取注册表。
    expect(mainScreen.contains('unawaited(_loadPluginMenuEntries())'), isTrue);
  });
  test('T6: P2-10 GitHub 导入语义标注', () {
    expect(
        settings.contains(
            '从 URL 加载技能（GitHub 仓库 → 技能文档；插件包请用扩展页 npm 安装）'),
        isTrue);
  });
  test('T7: toolPkgInstallPlan 首次有调用方', () {
    expect(extras.contains('toolPkgInstallPlan('), isTrue);
  });
  test('T8: l10n 插件词条八语言齐全', () {
    for (final k in [
      'extras_plugins_install',
      'extras_plugins_install_dsh',
      'extras_plugins_dsh_name',
      'extras_plugins_dsh_ver',
      'extras_plugins_manifest',
      'extras_plugins_manifest_hint',
      'extras_plugins_install_plan',
      'extras_plugins_install_btn',
      'extras_plugins_installing',
      'extras_plugins_installing_dsh',
      'extras_plugins_manifest_bad',
      'extras_plugins_uninstall',
      'extras_plugins_empty_new',
      '插件执行失败',
    ]) {
      final count = "'$k':".allMatches(l10n).length;
      expect(count, 8, reason: '$k 应八语言齐全，实际 $count');
    }
  });
}
