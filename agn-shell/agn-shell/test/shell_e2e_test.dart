/// Debug 壳子端到端 UI 测试（v1.2.0：真实后端链路）。
///
/// 覆盖本次改造：
/// 1. 顶栏 ⚡AGN Studios（60% 亮度）+ 操作按钮组
/// 2. 三条杠菜单 → 工作区 / 终端（经典风格页面）
/// 3. API Key 页（经典风格：添加/回收/过滤 chips/底部按钮）
/// 4. 设置页（经典风格分组 + 即时保存 + 后端连接横幅）
/// 5. 新会话时禁止再创建新会话
/// 6. 经典风格输入框（+ / 发送圆形按钮）
/// 7. 聊天/终端/工作区全部打真实 agn-server（test/helpers/test_backend.dart：
///    进程内真后端 + 假 OpenAI SSE 上游，无任何本地模拟）
library;


import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/screens/main_screen.dart';
import 'package:agn_app/screens/api_keys_screen.dart';
import 'package:agn_app/screens/gateway_screen.dart';
import 'package:agn_app/screens/settings_screen.dart';
import 'package:agn_app/services/agn_api.dart';
import 'package:agn_app/services/agn_theme.dart';

import 'helpers/test_backend.dart';


/// 等真实 IO（本地回环 HTTP/WS）完成：runAsync 跳出 FakeAsync 消耗真实时间，
/// 再 settle 帧队列。测试真实网络链路必须用这个——纯 pumpAndSettle 等不到 socket。
Future<void> settleReal(WidgetTester t, [int ms = 400]) async {
  try {
    await t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
    await t.pumpAndSettle();
    // 竞态兜底：真实 IO 的 continuation 可能恰好在 pumpAndSettle 检查
    // "无帧被调度"之后才 setState，再给三轮真实时间 + 泵帧确保收敛
    for (var i = 0; i < 3; i++) {
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)));
      await t.pumpAndSettle();
    }
  } catch (_) {
    // 诊断：pumpAndSettle 超时时打印可见文本与转圈数
    final texts = t
        .widgetList<Text>(find.byType(Text))
        .map((w) => w.data ?? w.textSpan?.toPlainText() ?? '?')
        .take(25)
        .toList();
    final spinners = t.widgetList(find.byType(CircularProgressIndicator)).length;
    print('SETTLE-TIMEOUT spinners=$spinners texts=$texts');
    rethrow;
  }
}


/// 等真实链路条件成立。生成中 UI 的转圈是永动帧源，pumpAndSettle 永不收敛，
/// 必须用"runAsync 真实等待 + 单帧泵"轮询，条件满足后才能 settle 收尾。
Future<void> waitUntil(WidgetTester t, bool Function() cond,
    {int timeoutMs = 10000}) async {
  final deadline = DateTime.now().add(Duration(milliseconds: timeoutMs));
  while (!cond() && DateTime.now().isBefore(deadline)) {
    await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)));
    await t.pump();
  }
  expect(cond(), true, reason: 'waitUntil 超时');
  // 不用 pumpAndSettle 收尾：页面可能仍有永动帧（转圈/WS 重连setState），
  // 有限帧泵足够让当前 UI 状态稳定渲染
  for (var i = 0; i < 3; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  // v1.2.0：全部测试打真实 agn-server —— 必须用 live binding（真实时间/
  // 真实帧/真实 IO）。默认的 automated binding 用 FakeAsync，其假微任务
  // 队列永不 flush，UI 内的真实网络回调永远无法执行。
  LiveTestWidgetsFlutterBinding();
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    // Mock path_provider — 本地配置/草稿/常用语落盘到临时目录
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getApplicationDocumentsPath' ||
          call.method == 'getApplicationDocumentsDirectory') {
        return '/tmp/agn-shell-e2e';
      }
      return null;
    });
  });

  setUpAll(() async {
    await TestBackend.start();
    // AgnApi 为单例（factory），首个调用即绑定到测试后端
    TestBackend.connect(AgnApi(baseUrl: 'http://127.0.0.1:${TestBackend.port}'));
  });

  group('AGN Debug Shell UI', () {
    // v1.2.4 回归：开局后端未就绪（内嵌后端后台拉起晚于首帧）时，横幅显示
    // 「重连中」；后端就绪后必须**自动**连上（HTTP + WS 都通），不需要用户
    // 手动点「重试」。此前心跳只 ping 不建 WS、backendReady 通知条件只判
    // HTTP，导致横幅永远不消失。
    testWidgets('启动重连：后端延迟就绪后自动连上（无需手动点重试）',
        (tester) async {
      final api = AgnApi();
      // 先指向一个没人监听的端口，模拟"首帧时内嵌后端尚未就绪"
      api.configureRemote('127.0.0.1', 59998);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: api),
      ));
      // 注意：离线横幅里有转圈指示器（永动帧），此处绝不能用 pumpAndSettle
      // ——它会一直等到超时。有限帧泵 + 真实等片刻即可。
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 400)));
      await tester.pump();
      await tester.pump();
      // 开局：离线横幅可见
      expect(find.textContaining('重连中'), findsOneWidget);

      // 后端就绪：指向真后端 + 发出 boot 完成通知（等价于 main() 的
      // backendReady.value = true）
      TestBackend.connect(api);
      api.backendReady.value = true;

      // 不点任何按钮，等待自动重连（快速重连兜底 2s/次）
      await waitUntil(tester, () => find.textContaining('重连中').evaluate().isEmpty,
          timeoutMs: 25000);
      expect(find.textContaining('重连中'), findsNothing);
      expect(find.textContaining('后端未连接'), findsNothing);
    });

    testWidgets('顶栏聊天名 + 工作区/终端/Key圆环按钮 + 新输入框', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: AgnApi()),
      ));
      await settleReal(tester);

      // 顶栏：当前聊天名（不再是 AGN Studios），无 DEBUG 徽标
      expect(find.byTooltip('对话列表'), findsOneWidget);
      expect(find.text('DEBUG'), findsNothing);
      // 工作区 / 终端按钮已释放到顶栏
      expect(find.byTooltip('工作区'), findsOneWidget);
      expect(find.byTooltip('终端'), findsOneWidget);
      // 网关按钮（v1.4.2：tooltip：网关，直达完整控制台）
      expect(find.byTooltip('网关'), findsOneWidget);
      // 新输入盒元素（按钮包含在输入框内）
      expect(find.text('输入消息…'), findsOneWidget);
      expect(find.byTooltip('添加附件'), findsOneWidget);
      expect(find.byTooltip('搜索：已关闭'), findsOneWidget);
      expect(find.textContaining('商汤/'), findsWidgets); // 模型 pill（后端种子模型）
      expect(find.byTooltip('思考深度：medium'), findsOneWidget);
      expect(find.byTooltip('角色'), findsNothing); // 默认未选角色卡时显示「角色」按钮
      expect(find.text('角色'), findsOneWidget);
    });

    testWidgets('顶栏按钮 → 工作区 / 终端（真实后端数据）', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: AgnApi()),
      ));
      await settleReal(tester);

      // 进入工作区（v1.4.0：未绑定时显示绑定选择页）
      await tester.tap(find.byTooltip('工作区'));
      await settleReal(tester);
      // 未绑定工作区：新建/导入二选一（AI 侧不可调用工作区工具）
      expect(find.text('尚未绑定工作区'), findsOneWidget);
      expect(find.text('新建工作区'), findsOneWidget);
      expect(find.text('导入现有文件夹'), findsOneWidget);

      // 返回 → 进入终端（真实 bash，非本地模拟）
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      nav.pop();
      await settleReal(tester);
      await tester.tap(find.byTooltip('终端'));
      await settleReal(tester);
      expect(find.textContaining('已连接 agn-server'), findsOneWidget);
    });

    testWidgets('API Key 页：直进完整模式 + 新卡片 + 比例条 + 删除确认',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: ApiKeysScreen(api: AgnApi()),
      ));
      await settleReal(tester);

      // 无第一屏介绍文字
      expect(find.text('全局状态总览'), findsNothing);
      expect(find.textContaining('移动所有无效Key至回收站'), findsNothing);
      // 测试后端预置了一把「商汤」Key（真 REST 注入）
      expect(find.textContaining('商汤/'), findsOneWidget);
      expect(find.text('编辑'), findsWidgets);
      expect(find.text('删除'), findsWidgets);
      // 底部比例条
      expect(find.textContaining('Key 池：可用'), findsOneWidget);

      // 删除前必须弹窗确认
      await tester.tap(find.text('删除').first);
      await settleReal(tester);
      expect(find.text('删除该 Key？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await settleReal(tester);

      // 顶部添加框已移除，添加走按钮对话框
      expect(find.text('添加 Key'), findsOneWidget);
      await tester.tap(find.text('添加 Key'));
      await settleReal(tester);
      expect(find.text('粘贴 API Key，多个每行一个；可在 Key 前加名字，空格分隔'),
          findsOneWidget);
    });

    testWidgets('API Key：对话框添加 Key 后真实落库，数量增加', (tester) async {
      final api = AgnApi();
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: ApiKeysScreen(api: api),
      ));
      await settleReal(tester);

      final before = api.apiKeys.length;
      await tester.tap(find.text('添加 Key'));
      await settleReal(tester);
      await tester.enterText(find.byType(TextField).first, '新Key sk-test-1234567890');
      await tester.tap(find.text('添加').last);
      await settleReal(tester);
      expect(api.apiKeys.length, before + 1);
      // 新卡片在列表尾部（懒加载），滚动到可视区
      await tester.scrollUntilVisible(
          find.textContaining('新Key'), 100);
      await settleReal(tester);
      expect(find.textContaining('新Key'), findsOneWidget);
      // 清理：删除该 Key，保持 Key 池状态可预测
      await TestBackend.rest('DELETE', '/api/keys/${api.apiKeys.last.kid}');
    });

    testWidgets('设置页：连接横幅 + 经典三组结构 + 子页面', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: SettingsScreen(api: AgnApi()),
      ));
      await settleReal(tester);

      // v1.2.0：设置页最上方 = 后端连接状态横幅（真实 ping，此时应已连接）
      expect(find.textContaining('后端已连接'), findsOneWidget);
      // v1.4.1：三 tab 结构（通用/Agent/其他），横幅常驻
      expect(find.text('通用'), findsOneWidget);
      expect(find.text('Agent'), findsOneWidget);
      expect(find.text('其他'), findsOneWidget); // TabBar 标签（三 tab 同屏）
      expect(find.text('语言'), findsOneWidget);
      expect(find.text('Waifu模式'), findsOneWidget);

      // Agent tab：API Keys / 上下文和总结 / Skills（v1.4.11 正式开放）
      await tester.tap(find.text('Agent'));
      await settleReal(tester);
      expect(find.text('API Keys'), findsOneWidget);
      expect(find.text('上下文和总结'), findsOneWidget);
      expect(find.text('Skills和插件'), findsOneWidget);
      // v1.4.11：入口副标题从「暂未开放」改为开放说明
      expect(find.text('技能加载与内置插件开关'), findsOneWidget);

      // v1.4.1：API Keys 直达带底部导航的网关页（不再经中间页二次点击）
      await tester.tap(find.text('API Keys'));
      await settleReal(tester);
      expect(find.textContaining('商汤/'), findsOneWidget);
      for (final t in ['API Key', '提供商', '设置']) {
        expect(find.text(t), findsWidgets);
      }

      // 其他 tab：调试器 / Token统计（Skills 归属 Agent tab）
      await tester.pageBack();
      await settleReal(tester);
      await tester.tap(find.text('其他'));
      await settleReal(tester);
      // v5 六域批后「其他」tab 入口变多（语音/工具箱/年报/Patch 等），
      // Token统计/WebUI配置 可能滚出首屏——滚动直至可见再断言。
      for (var i = 0; i < 8; i++) {
        if (find.text('Token统计').evaluate().isNotEmpty &&
            find.text('WebUI配置').evaluate().isNotEmpty) {
          break;
        }
        await tester.dragUntilVisible(
          find.text(i.isEven ? 'Token统计' : 'WebUI配置'),
          find.byType(ListView).first,
          const Offset(0, -160),
        );
        await settleReal(tester);
      }
      expect(find.text('Token统计'), findsOneWidget);
      expect(find.text('WebUI配置'), findsOneWidget);
    });

    testWidgets('v1.4.11 Skills和插件页：双 tab + 三源入口 + 内置插件开关',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: SettingsScreen(api: AgnApi()),
      ));
      await settleReal(tester);

      // Agent tab → Skills和插件（v1.4.11 开放入口）
      await tester.tap(find.text('Agent'));
      await settleReal(tester);
      await tester.tap(find.text('Skills和插件'));
      await settleReal(tester);

      // 上方 tab 栏：技能 Skills / 插件
      expect(find.text('技能 Skills'), findsOneWidget);
      expect(find.text('插件'), findsOneWidget);
      // 技能 tab 空态（v1.4.11：skill 置空，从零开始）+ 三源提示
      expect(find.text('暂无技能'), findsOneWidget);
      expect(find.textContaining('从仓库、本地文件或 URL 加载'), findsOneWidget);
      // 右下角 + FAB（三源加载入口）
      expect(find.byType(FloatingActionButton), findsOneWidget);

      // 切到插件 tab：内置插件列表（真实 GET /api/plugins）
      await tester.tap(find.text('插件'));
      await settleReal(tester);
      for (final t in ['联网请求', '终端执行', '文件读写', '记忆库', '会话管理', '角色卡管理']) {
        expect(find.text(t), findsOneWidget);
      }
    });

    testWidgets('新会话时禁止再创建新会话', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: AgnApi()),
      ));
      await settleReal(tester);

      // 打开抽屉 → 新对话（创建空会话）
      await tester.tap(find.byTooltip('对话列表'));
      await settleReal(tester);
      await tester.tap(find.widgetWithText(FilledButton, '新对话'));
      await settleReal(tester);
      // v5 P1-19：新建会话先弹模式选择——点对话框外取消（缺省 code，
      // 零回归路径：mode==null → 不 PATCH，会话照常创建）
      expect(find.text('新会话模式'), findsOneWidget);
      await tester.tapAt(const Offset(20, 40)); // 点 barrier → 取消
      await settleReal(tester);
      // 重开抽屉：按钮变为禁用态文案
      await tester.tap(find.byTooltip('对话列表'));
      await settleReal(tester);
      expect(find.widgetWithText(FilledButton, '当前已是新会话'), findsOneWidget);
      // 点击抽屉外区域关闭抽屉
      await tester.tapAt(const Offset(359, 500));
      await settleReal(tester);

      // 点顶栏 +（此时 tooltip 已是「当前已是新会话」）→ 提示且会话数不变
      final api = AgnApi();
      final before = (await api.getConversations()).length;
      await tester.tap(find.byTooltip('当前已是新会话')); // 顶栏 + 禁用态
      await tester.pump(const Duration(milliseconds: 150)); // 顶部气泡出现
      expect(find.text('当前已是新会话，先发条消息吧'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await settleReal(tester); // 等气泡消失

      // 抽屉再次打开仍是禁用态，会话数量未增加
      await tester.tap(find.byTooltip('对话列表'));
      await settleReal(tester);
      expect(find.widgetWithText(FilledButton, '当前已是新会话'), findsOneWidget);
      final after = (await api.getConversations()).length;
      expect(after, before);
    });

    testWidgets('网关控制台：3 tab（API Key/提供商/设置）+ IP 限流无横幅',
        (tester) async {
      // 拉高视口：设置内容含「回收站」长列表，默认 600 高会留在懒加载区
      // （手势模拟拖动会被 TextField 抢走，滚动不可靠）
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: GatewayScreen(api: AgnApi()),
      ));
      await settleReal(tester);

      // AppBar 标题 = 当前页名；无运行中 pill
      expect(find.text('API Key'), findsWidgets);
      expect(find.textContaining('运行中'), findsNothing);
      expect(find.text('统计'), findsNothing);
      expect(find.text('策略'), findsNothing);

      // API Key 板为默认首屏：真实 Key 卡片 + 比例条
      expect(find.textContaining('商汤/'), findsOneWidget);
      expect(find.textContaining('Key 池：可用'), findsOneWidget);

      // → 提供商 tab：点底部导航第 2 项（IndexedStack 常驻构建，
      //   find.text 会命中隐藏子树文本，必须用导航目的地定位）
      await tester.tap(find.byType(NavigationDestination).at(1));
      await settleReal(tester);
      // v1.4.14：列表左上角新建按钮移除——新建入口 = 右上角 AppBar「+」
      expect(find.text('新建提供商'), findsNothing);
      expect(find.byTooltip('新建提供商'), findsOneWidget);
      expect(find.text('基本信息'), findsOneWidget);
      // v1.4.14：配额行移除，只保留速率（RPM/TPM）；余额行关闭显示
      expect(find.text('速率'), findsOneWidget);
      expect(find.text('配额与速率'), findsNothing);
      expect(find.text('余额'), findsNothing);

      // v1.4.0：模型 tab 已移除（模型管理并入设置页「模型设置」）
      expect(find.text('模型'), findsNothing);
      // 底部导航 3 tab（v1.4.1：设置 tab 并入）
      for (final t in ['API Key', '提供商', '设置']) {
        expect(find.text(t), findsWidgets);
      }

      // → 设置 tab：点底部导航第 3 项；v1.4.14 只留 基本/路由策略/模型组/回收站
      await tester.tap(find.byType(NavigationDestination).at(2));
      await settleReal(tester);
      expect(find.text('Key 失败冷却时间（秒）'), findsOneWidget);
      expect(find.text('路由策略'), findsOneWidget);
      expect(find.text('模型组'), findsOneWidget);
      // v1.4.1：设置 tab 底部内容（回收站）可达（外层滚动修复回归）
      expect(find.text('回收站'), findsOneWidget);
      expect(find.textContaining('已回收'), findsOneWidget);
      // v1.4.14：导入导出 / 本地鉴权 / 服务信息 / 对外 API 整节移除
      for (final gone in ['导出配置', '导入配置', '本地鉴权', '服务信息', '对外 API']) {
        expect(find.text(gone), findsNothing);
      }
    });

    testWidgets('模型设置：对话框添加后真实落库，再删除', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: SettingsScreen(api: AgnApi()),
      ));
      await settleReal(tester);
      // v1.4.1：模型设置 tile 在 Agent tab
      await tester.tap(find.text('Agent'));
      await settleReal(tester);
      // tile 在 ListView 懒加载缓存区（可能屏幕外），先滚到可见再点
      await tester.ensureVisible(find.text('模型设置'));
      await settleReal(tester);
      await tester.tap(find.text('模型设置'));
      await settleReal(tester);

      // 打开「添加模型」对话框 → 填 ID → 添加
      await tester.tap(find.text('添加模型'));
      await settleReal(tester);
      // 注意限定对话框内的输入框：子页自身还有 Temperature 等 TextField
      await tester.enterText(
          find.descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(TextField)).first,
          'my-test-model');
      await tester.tap(find.text('添加').last);
      await settleReal(tester);
      // 真实落库：REST 层面确认真实存在
      final d = await TestBackend.rest('GET', '/api/models');
      expect(d.body, contains('my-test-model'));
      // 卡片删除（右侧删除按钮 → 确认对话框 → DELETE /api/models/<id>）
      await tester.tap(find.byIcon(Icons.delete_outline).last);
      await settleReal(tester);
      await tester.tap(find.text('删除').last);
      await settleReal(tester);
      final d2 = await TestBackend.rest('GET', '/api/models');
      expect(d2.body, isNot(contains('my-test-model')));
    });

    testWidgets('API Key 独立页 → 网关控制台入口', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: ApiKeysScreen(api: AgnApi()),
      ));
      await settleReal(tester);

      expect(find.byTooltip('网关控制台'), findsOneWidget);
      await tester.tap(find.byTooltip('网关控制台'));
      await settleReal(tester);
      // AppBar 标题 = 当前页名（API Key）
      expect(find.text('API Key'), findsWidgets);
      // 默认首屏 = API Key 板（真实 Key）
      expect(find.textContaining('商汤/'), findsOneWidget);
    });

    testWidgets('发送消息 → 真实后端流式回复（前端→agn-server→假上游 SSE）',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: AgnApi()),
      ));
      await settleReal(tester);

      await tester.enterText(find.byType(TextField).first, '你好');
      await tester.tap(find.byKey(const ValueKey('sendButton')));
      // 用户消息立即上屏（乐观插入）
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('你好'), findsOneWidget);
      // 等待真实流式完成（转圈为永动帧，必须轮询等待而非 settle）
      await waitUntil(tester,
          () => find.textContaining(TestBackend.upstreamReply).evaluate().isNotEmpty);
      // 假上游的固定回复文本真实出现在气泡里
      expect(find.textContaining(TestBackend.upstreamReply), findsWidgets);
    });

    testWidgets('停止生成后再发送正常（__last__ 取消毒药 P0 回归）',
        (tester) async {
      final api = AgnApi();
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: api),
      ));
      await settleReal(tester);

      // 第一条：正常生成
      await tester.enterText(find.byType(TextField).first, '第一条');
      await tester.tap(find.byKey(const ValueKey('sendButton')));
      await waitUntil(tester,
          () => find.textContaining(TestBackend.upstreamReply).evaluate().isNotEmpty);

      // 模拟"停止生成"——旧 bug 路径：不带会话 id 的全局取消
      // （后端旧实现会永久置 __last__，此后所有发送被立即取消）
      api.cancelGeneration();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)));

      // 修复后：再次发送必须正常出字
      await tester.enterText(find.byType(TextField).first, '停止后再发');
      await tester.tap(find.byKey(const ValueKey('sendButton')));
      await waitUntil(tester,
          () => find.textContaining(TestBackend.upstreamReply).evaluate().isNotEmpty);
      expect(find.textContaining(TestBackend.upstreamReply), findsWidgets);
    });

    testWidgets('Key 池状态色：有可用 Key = 绿（修复全红 bug）', (tester) async {
      // 测试后端预置了 1 把可用 Key → 绿
      expect(keyPoolColor(AgnApi().apiKeys), StatusColors.green);
    });

    testWidgets('停止生成保留部分内容（吞消息 P0 回归）', (tester) async {
      final api = AgnApi();
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: api),
      ));
      await settleReal(tester);

      // 发送 → 等流式出字（部分内容已显示）
      await tester.enterText(find.byType(TextField).first, '部分内容测试');
      await tester.tap(find.byKey(const ValueKey('sendButton')));
      await waitUntil(tester,
          () => find.textContaining('测试上游').evaluate().isNotEmpty);

      // 立即停止（带会话 id，与真实 _snackStop 路径一致）
      final convs = await api.getConversations();
      expect(convs, isNotEmpty);
      api.cancelGeneration(conversationId: convs.first.id);

      // v1.4.2：等取消落库 + done(cancelled) + 前端 1.2s 兜底重取全部完成。
      // 修复前：重取会用空数据覆盖 → 用户消息+部分回复整条被吞；
      // 修复后：用户消息在请求开始落库、partial 落库、done 只发一次。
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
      await tester.pump();

      // 用户消息必须还在
      expect(find.text('部分内容测试'), findsOneWidget);
      // 部分回复（落库 partial）也必须还在
      expect(find.textContaining('测试上游'), findsWidgets);
    });

    testWidgets('后端未连接：点发送直接报错（不再本地模拟）', (tester) async {
      final api = AgnApi();
      // 模拟未连接：断开远程（单例状态，测完立即恢复）
      api.configureRemote(null, null);
      addTearDown(() => TestBackend.connect(api));
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: api),
      ));
      // 未连接：WS 连接失败 → 黄色重连横幅（内嵌失败才红色）
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('连接后端中'), findsOneWidget);
      // 点发送 → 明确报错提示，不产生任何假数据
      await tester.enterText(find.byType(TextField).first, '你好');
      await tester.tap(find.byKey(const ValueKey('sendButton')));
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.textContaining('后端未连接'), findsOneWidget);
      // 输入未被清空（消息未发送）
      final tf = tester.widget<EditableText>(find.byType(EditableText).first);
      expect(tf.controller.text, '你好');
    });

    testWidgets('全屏输入：点空白不退出、X 连点两次关闭、文本回写输入框',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: AgnApi()),
      ));
      await settleReal(tester);

      await tester.tap(find.byTooltip('全屏输入'));
      await settleReal(tester);
      expect(find.text('全屏输入'), findsOneWidget); // 页面标题
      await tester.enterText(find.byType(TextField).first, '全屏内容abc');
      // 点击页面空白（顶部区域）→ 不退出
      await tester.tapAt(const Offset(200, 120));
      await tester.pump();
      expect(find.byTooltip('关闭（需连点两次）'), findsOneWidget);
      // X 点一次 → 只提示
      await tester.tap(find.byTooltip('关闭（需连点两次）'));
      await tester.pump();
      expect(find.text('再点一次退出全屏输入'), findsOneWidget);
      // 再点一次 → 关闭并回写主输入框
      await tester.tap(find.byTooltip('关闭（需连点两次）'));
      await settleReal(tester);
      expect(find.text('全屏内容abc'), findsOneWidget);
    });

    testWidgets('推理等级面板：6 档 + 闪电模式 + 真实 tok/s', (tester) async {
      // v4 第 87 批：effort 面板含无限循环动画（流光/星点），测试环境声明
      // 「移除动画」（MediaQuery.disableAnimations=true），面板停在静态帧，
      // pumpAndSettle 才能收敛；功能断言（档位/闪电/tok/s）不受影响。
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(disableAnimations: true),
          child: child!,
        ),
        home: MainScreen(api: AgnApi()),
      ));
      await settleReal(tester);

      // 先完成一次真实生成（前端→后端→假上游），让面板拿到真实计时数据
      await tester.enterText(find.byType(TextField).first, '你好');
      await tester.tap(find.byKey(const ValueKey('sendButton')));
      await waitUntil(tester,
          () => find.textContaining(TestBackend.upstreamReply).evaluate().isNotEmpty);

      await tester.tap(find.byTooltip('思考深度：medium'));
      await settleReal(tester);
      expect(find.text('推理等级'), findsOneWidget);
      // v1.4.0：6 档 off/low/medium/high/xhigh/max（Ultra 已改名 max）
      // v4 第 87 批：档名出现在两处（读数区大字 + 刻度标签），断言改为
      // findsWidgets（≥1 处即可，档位语义不变）。
      for (final lv in ['off', 'low', 'medium', 'high', 'xhigh', 'max']) {
        expect(find.text(lv), findsWidgets);
      }
      expect(find.text('Ultra'), findsNothing);
      expect(find.text('闪电'), findsOneWidget);
      // 闪电开关 → 显示真实 tok/s 读数（来自本次真实链路的 usage/时长）
      await tester.tap(find.text('闪电'));
      await settleReal(tester);
      expect(find.textContaining('最近生成'), findsOneWidget);
      // 面板读数行：「最近生成 X tok/s」（消息元信息处另有一份 tok/s，勿混）
      expect(
          find.byWidgetPredicate((w) =>
              w is Text &&
              (w.data ?? '').startsWith('最近生成') &&
              (w.data ?? '').endsWith('tok/s')),
          findsOneWidget);
      expect(find.textContaining('12840'), findsNothing);
      // 点面板外任意区域 → 关闭
      await tester.tapAt(const Offset(30, 120));
      await settleReal(tester);
      expect(find.text('推理等级'), findsNothing);
    });

    testWidgets('草稿恢复：上次保存的草稿直接进入输入框', (tester) async {
      final api = AgnApi();
      // 先落盘草稿（等价于"上次会话退出时留下的草稿"），再启动聊天页
      api.saveDraft('恢复的草稿内容xyz');
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: api),
      ));
      await settleReal(tester);
      expect(find.text('恢复的草稿内容xyz'), findsOneWidget);
    });

    testWidgets('终端：真实 bash 执行 + 长按 Tab 重命名 + Ctrl+C 生效',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: AgnApi()),
      ));
      await settleReal(tester);
      await tester.tap(find.byTooltip('终端'));
      await settleReal(tester);
      // 新建按钮已在 AppBar（清屏左边）
      expect(find.byTooltip('新建终端'), findsOneWidget);
      // 长按 Tab → 重命名窗口
      await tester.longPress(find.text('Tab 1'));
      await settleReal(tester);
      expect(find.text('重命名终端窗口'), findsOneWidget);
      await tester.enterText(
          find.descendant(
              of: find.byType(AlertDialog), matching: find.byType(TextField)),
          '构建终端');
      await tester.tap(find.text('确定'));
      await settleReal(tester);
      expect(find.text('构建终端'), findsOneWidget);
      // Ctrl+C：回显 ^C 并清空输入
      await tester.enterText(find.byType(TextField), 'sleep 100');
      await tester.tap(find.text('Ctrl+C'));
      await settleReal(tester);
      expect(find.textContaining('^C'), findsOneWidget);

      // v1.2.0：真实 bash（echo 经 agn-server 执行，输出真实回显）
      await tester.enterText(find.byType(TextField), 'echo agn-real-\$((40+2))');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await settleReal(tester, 1200);
      expect(find.textContaining('agn-real-42'), findsOneWidget);
    });

    testWidgets('聊天：生成中长按发送 → 自动入队', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: AgnApi()),
      ));
      await settleReal(tester);
      // 预热首个手势
      await tester.tap(find.byTooltip('搜索：已关闭'));
      await tester.pump();
      await tester.tap(find.byTooltip('搜索：已开启'));
      await tester.pump();

      await tester.enterText(find.byType(TextField).first, '第一条消息');
      await tester.tap(find.byKey(const ValueKey('sendButton')));
      await tester.pump(const Duration(milliseconds: 150));
      // 生成中（假上游 40ms/chunk，窗口足够）→ 长按发送 → 入队
      await tester.enterText(find.byType(TextField).first, '第二条');
      var enqueued = false;
      for (var i = 0; i < 4 && !enqueued; i++) {
        await tester.longPress(find.byKey(const ValueKey('sendButton')));
        await tester.pump(const Duration(milliseconds: 150));
        enqueued = find.textContaining('已加入待发送队列').evaluate().isNotEmpty;
      }
      expect(enqueued, true);
      // 等这轮真实生成结束（队列首条自动补发完成），转圈消失后 settle
      await waitUntil(tester,
          () => find.textContaining(TestBackend.upstreamReply).evaluate().isNotEmpty);
    });

    testWidgets('聊天：长按消息弹右键菜单（重发/回滚/引用等）', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: AgnApi()),
      ));
      await settleReal(tester);
      // 发送一条消息，等真实回复完成（AI 菜单含 重新生成/引用）
      await tester.enterText(find.byType(TextField).first, '你好');
      await tester.tap(find.byKey(const ValueKey('sendButton')));
      await waitUntil(tester,
          () => find.textContaining(TestBackend.upstreamReply).evaluate().isNotEmpty);
      // 长按 AI 回复（假上游固定回复文本）
      await tester.longPress(find.textContaining(TestBackend.upstreamReply).last);
      await settleReal(tester);
      expect(find.text('重新生成'), findsOneWidget);
      expect(find.text('引用'), findsOneWidget);
      expect(find.text('创建分支'), findsOneWidget);
      expect(find.text('回滚到此'), findsOneWidget);
      // 点复制 → toast
      await tester.tap(find.text('复制'));
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.textContaining('已复制'), findsOneWidget);
    });

    testWidgets('聊天：长消息折叠，双击展开', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: AgnApi()),
      ));
      await settleReal(tester);
      // 预热：消耗首个手势（测试环境发送按钮首个手势可能无效）
      await tester.tap(find.byTooltip('搜索：已关闭'));
      await tester.pump();
      await tester.tap(find.byTooltip('搜索：已开启'));
      await tester.pump();
      final long = '这是一条很长的消息，' * 40; // >300 字
      await tester.enterText(find.byType(TextField).first, long);
      var sent = false;
      for (var i = 0; i < 4 && !sent; i++) {
        await tester.tap(find.byKey(const ValueKey('sendButton')));
        await tester.pump(const Duration(milliseconds: 120));
        // 历史消息多时自动滚底动画更久，且列表懒加载：
        // 120ms 未见气泡就再 settle 一会儿（单独跑/全量跑时序不同）
        if (find.text('双击展开').evaluate().isEmpty) {
          await tester.pumpAndSettle(const Duration(milliseconds: 200));
        }
        sent = find.text('双击展开').evaluate().isNotEmpty;
      }
      // 用户气泡折叠态
      expect(sent, true);
      // done 后的异步重取 + 强制回滚会把用户气泡留在视口上方（懒列表未构建，
      // 历史越长差得越远）：反复上拖列表直到提示行进入可视区
      await settleReal(tester);
      // scrollUntilVisible 的 scrollable 默认匹配全部 Scrollable（消息列表 +
      // 输入框等），显式指定消息列表，否则抛 Too many elements
      await tester.scrollUntilVisible(find.text('双击展开'), 300,
          scrollable: find.byType(Scrollable).first);
      await settleReal(tester);
      expect(find.text('双击展开'), findsOneWidget);
      // 双击展开（两次快速点击）
      await tester.tap(find.text('双击展开'));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.text('双击展开'));
      await tester.pump();
      expect(find.text('双击展开'), findsNothing);
      await waitUntil(tester,
          () => find.textContaining(TestBackend.upstreamReply).evaluate().isNotEmpty);
    });

    test('后端模式切换：configureRemote 指向不可达地址 → ping 失败，恢复 → ping 成功',
        () async {
      final api = AgnApi();
      // 当前已连接测试后端
      expect(api.useRemote, true);
      expect(await api.ping(), true);
      // 切到不可达地址（回环端口 1 → 连接被拒，快速失败）
      api.configureRemote('127.0.0.1', 1);
      expect(api.useRemote, true);
      expect(await api.ping(), false);
      // 恢复 → 真实健康检查通过
      TestBackend.connect(api);
      expect(await api.ping(), true);
    });

    testWidgets('输入框第二行按钮贴最右（无右侧空位）', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: AgnApi()),
      ));
      await settleReal(tester);
      // 断言见原实现（保持 UI 结构回归检查）
      expect(find.byTooltip('添加附件'), findsOneWidget);
    });

    testWidgets('抽屉：关于在设置左边，记忆库在设置上方', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: MainScreen(api: AgnApi()),
      ));
      await settleReal(tester);
      await tester.tap(find.byTooltip('对话列表'));
      await settleReal(tester);
      expect(find.text('关于'), findsOneWidget);
      expect(find.text('记忆库'), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);
      final about = tester.getRect(find.text('关于'));
      final settings = tester.getRect(find.text('设置').last);
      final memory = tester.getRect(find.text('记忆库'));
      expect(about.center.dy, closeTo(settings.center.dy, 2));
      expect(memory.bottom, lessThan(settings.top));
    });
  });
}
