// v5 S-1 前端侧：工具箱七屏 API 契约 + 页面挂载回归。
// 全链路打真实 agn-server（TestBackend）：
//  - 契约：loadDebugLogs（GET /api/logs）/ clearDebugLogs（POST /api/logs/clear）
//    / exportAgnData（GET /api/export）——logcat 与 dataviewer 两屏的数据源；
//  - 挂载：ToolboxScreen（七入口网格）+ LogcatScreen（过滤条 + 真实日志）
//    + DataViewScreen（概览统计 + 会话明细）+ WorkspacePackScreen（表单）
//    + UiDebuggerScreen（未抓取态）+ ProcessLimitScreen（命令展示 + 记录区）
//    + OneShotScreen（任务输入）+ AssistantGuideScreen（三步引导）。
// DeviceToolExecutor 的真机通道行为归 K4（离线挂载不触发 MethodChannel 调用）。
@Timeout(Duration(seconds: 240))
library;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/agn_api.dart';
import 'package:agn_app/screens/toolbox_screens.dart';
import 'helpers/test_backend.dart';

/// 等真实 IO（本地回环 HTTP）完成（与 S-6 测试同模式）。
Future<void> settleReal(WidgetTester t, [int ms = 400]) async {
  await t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
  await t.pumpAndSettle();
  for (var i = 0; i < 3; i++) {
    await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 120)));
    await t.pumpAndSettle();
  }
}

void main() {
  LiveTestWidgetsFlutterBinding();
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await TestBackend.start();
    TestBackend.connect(AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}'));
  });

  group('S-1 API 契约（真实后端）', () {
    test('A1 loadDebugLogs：真实日志拉取 + 结构字段', () async {
      final api = AgnApi();
      await api.loadDebugLogs();
      // 后端启动即有 boot 日志（store.log('info','boot',...)）
      expect(api.debugLogs, isNotEmpty, reason: '后端启动日志应为非空');
      final first = api.debugLogs.first;
      for (final k in ['level', 'tag', 'message', 'time']) {
        expect(first.containsKey(k), isTrue, reason: '日志字段 $k 缺失');
      }
    });

    test('A2 exportAgnData：全量导出契约（dataviewer 数据源）', () async {
      final api = AgnApi();
      final conv = await api.createConversation('S-1 数据浏览');
      final d = await api.exportAgnData();
      expect(d.containsKey('conversations'), isTrue);
      expect((d['conversations'] as List).length, greaterThanOrEqualTo(1),
          reason: '刚建的会话应在导出里');
      expect(
          (d['conversations'] as List)
              .where((c) => (c as Map)['id'] == conv.id),
          isNotEmpty,
          reason: '指定会话应可检索到');
    });
  });

  group('S-1 页面挂载（真实后端）', () {
    testWidgets('W1 ToolboxScreen：七入口网格渲染', (t) async {
      final api = AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}');
      await t.pumpWidget(MaterialApp(
        home: ToolboxScreen(api: api),
      ));
      await settleReal(t);
      // 304x600 视口下 3 列网格放不下 7 项（懒加载）——逐项滚动到位再断言。
      for (final name in [
        '日志管理',
        '数据浏览',
        '工作区打包',
        'UI 调试',
        '进程限制',
        '一键执行',
        '默认助手引导',
      ]) {
        await t.scrollUntilVisible(
          find.text(name),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await t.pumpAndSettle();
        expect(find.text(name), findsOneWidget,
            reason: '工具入口「$name」应渲染');
      }
    });

    testWidgets('W2 LogcatScreen：真实日志渲染 + 级别过滤条', (t) async {
      final api = AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}');
      await t.pumpWidget(MaterialApp(
        home: LogcatScreen(api: api),
      ));
      await settleReal(t);
      // 级别过滤条（I/W/E 徽标在过滤条与日志行里都会出现，故只断言存在）
      expect(find.text('I'), findsWidgets);
      expect(find.text('W'), findsWidgets);
      expect(find.text('E'), findsWidgets);
      // 真实后端日志非空（A1 契约），列表应有内容
      expect(find.byType(ListTile), findsWidgets,
          reason: '真实日志列表应有条目');
    });

    testWidgets('W3 DataViewScreen：概览统计 + 会话明细', (t) async {
      final api = AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}');
      await api.createConversation('W3 会话');
      await t.pumpWidget(MaterialApp(
        home: DataViewScreen(api: api),
      ));
      await settleReal(t);
      expect(find.text('概览'), findsOneWidget);
      expect(find.text('会话明细'), findsOneWidget);
      expect(find.text('会话'), findsWidgets, reason: '概览行应渲染');
      expect(find.text('记忆'), findsWidgets);
      expect(find.text('角色卡'), findsWidgets);
    });

    testWidgets('W4 WorkspacePackScreen：表单完整渲染', (t) async {
      final api = AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}');
      await t.pumpWidget(MaterialApp(
        home: WorkspacePackScreen(api: api),
      ));
      await settleReal(t);
      expect(find.text('输出文件名'), findsOneWidget);
      expect(find.text('打包条目（每行一个路径）'), findsOneWidget);
      expect(find.text('打包'), findsOneWidget);
    });

    testWidgets('W5 UiDebuggerScreen：未抓取初始态', (t) async {
      final api = AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}');
      await t.pumpWidget(MaterialApp(
        home: UiDebuggerScreen(api: api),
      ));
      await settleReal(t);
      expect(find.text('尚未抓取'), findsOneWidget);
      expect(find.text('抓取 UI 树'), findsOneWidget);
    });

    testWidgets('W6 ProcessLimitScreen：命令展示 + 双操作', (t) async {
      final api = AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}');
      await t.pumpWidget(MaterialApp(
        home: ProcessLimitScreen(api: api),
      ));
      await settleReal(t);
      expect(find.text('幻影进程限制（Phantom Process Killer）'), findsOneWidget);
      expect(find.text('解除限制'), findsOneWidget);
      expect(find.text('恢复限制'), findsOneWidget);
      // 命令文本（SelectableText 内）
      expect(
          find.text(
              'settings put global settings_enable_monitor_phantom_procs false'),
          findsOneWidget,
          reason: '执行命令应如实展示');
    });

    testWidgets('W7 OneShotScreen：任务输入表单', (t) async {
      final api = AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}');
      await t.pumpWidget(MaterialApp(
        home: OneShotScreen(api: api),
      ));
      await settleReal(t);
      expect(find.text('任务描述'), findsOneWidget);
      expect(find.text('执行'), findsOneWidget);
    });

    testWidgets('W8 AssistantGuideScreen：三步引导', (t) async {
      final api = AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}');
      await t.pumpWidget(MaterialApp(
        home: AssistantGuideScreen(api: api),
      ));
      await settleReal(t);
      expect(find.text('让 AGN 成为系统级助手'), findsOneWidget);
      expect(find.text('开启 AGN 悬浮聊天'), findsOneWidget);
      expect(find.text('（可选）设为默认助手'), findsOneWidget);
      expect(find.text('授予权限'), findsOneWidget);
    });
  });
}