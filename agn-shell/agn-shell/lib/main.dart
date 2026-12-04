/// AGN Studios 入口。
///
/// v1.1.0：自给自足 —— 「App 自带后端」= 进程内启动真实 agn-server
/// （REST + WS + JSON 持久化 + 真实终端/文件/LLM 代理），数据存 App 文档目录。
/// 设置页改主题色/纯黑/模式/字体缩放后，经 configRevision 通知实时重建主题。
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'services/agn_api.dart';
import 'services/agn_theme.dart';
import 'services/brand.dart';
import 'crash_guard.dart';
import 'screens/main_screen.dart';
import 'screens/oobe_screen.dart';
// v4 需求清单 13-F（第 109 批）：Patch 执行界面（启动时发现激活态进入）。
import 'screens/patch_run_screen.dart';
import 'services/patch_ui.dart';
import 'l10n/app_strings.dart';

Future<void> main() async {
  HttpOverrides.global = _MyHttpOverrides();
  WidgetsFlutterBinding.ensureInitialized();
  // v1.4.34 审计 I5（第四十二批）：崩溃防护——三层防线（framework/
  // widget 降级/platform async），异常上报 Kotlin 落盘。必须在
  // runApp 之前安装。
  installCrashGuard();
  // v1.2.0：自给自足 —— 「App 自带后端」= 进程内启动真实 agn-server。
  AgnApi.embeddedEnabled = true;
  // ⚠️ 首帧优先：内嵌后端与配置拉取都放在 runApp **之后**异步进行。
  // 此前把它们 await 在 runApp 之前，一旦后端启动慢/挂起（真机 IO、端口
  // 竞争等），首帧永远不出 → 表现为「启动卡灰屏」。现在最坏情况也只是
  // 先看到启动页，随后由连接横幅显示「连接后端中…」。
  unawaited(_bootBackend());
  runApp(const AgnApp());
}

/// 后台拉起内嵌后端 + 预热配置（全部带超时兜底，绝不影响首帧）
Future<void> _bootBackend() async {
  // v1.4.2：启动提速三步——
  // ① 直读本地持久化配置（毫秒级）：主题/语言/字号立即生效
  await AgnApi.instance.loadCachedConfig();
  // ② 启动内嵌后端（唯一关键路径；数据同步已在内部后台化）
  try {
    await AgnApi.instance
        .applyServerConfig()
        .timeout(const Duration(seconds: 15), onTimeout: () {
      debugPrint('[AGN] 内嵌后端启动超时（15s），继续启动 UI');
    });
  } catch (e) {
    debugPrint('[AGN] 内嵌后端启动失败: $e');
  }
  // ③ 后端在跑即放行主界面（不等全量同步；会话列表由 MainScreen 自行拉取）
  AgnApi.instance.backendReady.value = true;
  // ④ 正式配置拉取放后台（以服务端为准覆盖本地缓存）
  unawaited(AgnApi.instance
      .getConfig()
      .timeout(const Duration(seconds: 10), onTimeout: () {
    debugPrint('[AGN] 配置拉取超时（10s），沿用本地缓存配置');
    return <String, dynamic>{};
  }).catchError((e) {
    debugPrint('[AGN] 配置拉取失败: $e');
    return <String, dynamic>{};
  }));
  debugPrint('[AGN] boot: useRemote=${AgnApi.instance.useRemote} '
      'err=${AgnApi.instance.embeddedError}');
}

class _MyHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.badCertificateCallback = (cert, host, port) => true;
    return client;
  }
}

class AgnApp extends StatefulWidget {
  const AgnApp({super.key});
  @override
  State<AgnApp> createState() => _AgnAppState();
}

class _AgnAppState extends State<AgnApp> {
  bool _oobeCompleted = false;
  bool _checkingOobe = true;

  @override
  void initState() {
    super.initState();
    _checkOobe();
  }

  Future<void> _checkOobe() async {
    try {
      final oobeDone = await OobeScreen.isCompleted()
          .timeout(const Duration(seconds: 5), onTimeout: () => false);
      if (!mounted) return;
      setState(() {
        _oobeCompleted = oobeDone;
        _checkingOobe = false;
      });
      // v4 第 109 批：OOBE 完成后检查是否有激活/未完成的 patch
      if (oobeDone) unawaited(_checkPatch());
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _oobeCompleted = false;
        _checkingOobe = false;
      });
    }
  }

  void _onOobeComplete() {
    setState(() => _oobeCompleted = true);
    // v4 第 109 批验收修复：OOBE 走完后同样要查 patch（原实现只有
    // 「启动时 OOBE 已完成」路径才查——首次安装走完 OOBE 的用户会永远
    // 卡在 _patchChecked=false 占位页，主界面不上屏）。
    unawaited(_checkPatch());
  }

  // ---------------- v4 需求清单 13-F（第 109 批）：patch 模式 ----------------
  /// 启动时检查是否有已激活 / 未完成的 patch：有 → 先挂执行页。
  /// 无可用包 / 后端未连接 / 查询失败 → 一律正常进入主界面（不阻塞启动）。
  Map<String, dynamic>? _patchState;
  List<String> _patchStepNames = const [];
  String _patchName = '';
  String _patchId = '';
  int _patchTotalSteps = 0;
  bool _patchChecked = false;
  bool _patchRunning = false;

  Future<void> _checkPatch() async {
    try {
      final r = await PatchApi(AgnApi.instance)
          .list()
          .timeout(const Duration(seconds: 8));
      if (!mounted) return;
      final st = r.state;
      if (!hasPendingPatch(st)) {
        setState(() {
          _patchChecked = true;
          _patchState = null;
        });
        return;
      }
      // 找到对应包，拿步骤名（进度条下方展示当前步骤名）
      final id = (st!['id'] ?? '').toString();
      final pkg = r.patches.where((p) => p.id == id).toList();
      setState(() {
        _patchChecked = true;
        _patchState = st;
        _patchId = id;
        _patchName = pkg.isNotEmpty ? pkg.first.name : id;
        _patchTotalSteps = pkg.isNotEmpty
            ? pkg.first.stepCount
            : (st['total_steps'] is int ? st['total_steps'] as int : 0);
        _patchStepNames = const [];
        _patchRunning = true;
      });
    } catch (_) {
      // 后端未就绪 / 查询失败：不阻塞启动，正常进主界面
      if (!mounted) return;
      setState(() => _patchChecked = true);
    }
  }

  Future<void> _patchRunBackend() async {
    // 执行失败直接向上抛：执行页会保留当前进度并提示，不谎报完成。
    // v5 审计 P2-28：去掉 60 秒 timeout——此前大包执行超 60s 被掐断，
    // 用户看到假失败（后端仍在执行，前端已显示「执行出错」）。现在
    // 不设上限，进度由事件轮询（P1-16）实时可见，长执行不再误报。
    await PatchApi(AgnApi.instance).run(_patchId);
  }

  /// v5 审计 P1-15/P1-16：patch 执行事件轮询（透传 REST /api/patches/events）。
  /// 查询失败返回 null（轮询协程如实停止视觉推进，保留当前进度）。
  Future<Map<String, dynamic>?> _patchPollEvents(int since) async {
    try {
      return await PatchApi(AgnApi.instance).events(since: since);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final api = AgnApi(baseUrl: 'http://127.0.0.1:11828');
    // 设置实时生效：监听 configRevision，主题色/纯黑/模式/字体缩放即时重建
    return ValueListenableBuilder<int>(
      valueListenable: api.configRevision,
      builder: (ctx, _, __) {
        final general = Map<String, dynamic>.from(
            (api.configSnapshot['general'] ?? const {}) as Map);
        final fontScale = switch (general['font_scale']) {
          '小' => 0.9,
          '大' => 1.15,
          '特大' => 1.3,
          _ => 1.0,
        };
        return ValueListenableBuilder<bool>(
          valueListenable: api.backendReady,
          builder: (ctx2, ready, ___) {
            // v1.4.0：后端就绪后再进主界面（用户建议的时序——后端没起来就
            // 挂载聊天页必然先显示"重连中"）。boot 完成即 ready（无论成败，
            // 失败时由横幅显示原因）；30 秒兜底强制进入，绝不永久卡启动页。
            final showSplash = _checkingOobe || (!_oobeCompleted ? false : !ready);
            // v1.4.23：语言设置可点——5 语切换 MaterialApp locale 与 tr() 字典
            final langCode = (general['language_code'] ?? 'zh') as String;
            // configRevision 变更会重建 MaterialApp 及其子树，tr() 随即按
            // 新 locale 返回对应语言（zh/en/ja/ko/zh_hant）。
            AgnStrings.locale = switch (langCode) {
              'en' => 'en',
              'ja' => 'ja',
              'ko' => 'ko',
              'zh_hant' => 'zh_hant',
              _ => 'zh',
            };
            final locale = switch (langCode) {
              'en' => const Locale('en'),
              'ja' => const Locale('ja'),
              'ko' => const Locale('ko'),
              'zh_hant' => const Locale('zh', 'TW'),
              _ => const Locale('zh'),
            };
            return MaterialApp(
              title: 'AGN Studios',
              debugShowCheckedModeBanner: false,
              locale: locale,
              supportedLocales: const [
                Locale('zh'),
                Locale('en'),
                Locale('ja'),
                Locale('ko'),
                Locale('zh', 'TW'),
              ],
              localizationsDelegates: const [
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              theme: AgnTheme.fromConfig(general),
              home: showSplash
                  ? _SplashGate(api: api)
                  : (_oobeCompleted
                      // v4 第 109 批：patch 检查未完成 → 显示极简加载页，
                      // 防止先渲染主界面再跳 patch 界面的闪屏（_patchChecked 门禁）。
                      ? (!_patchChecked
                          // 静态占位（禁用 CircularProgressIndicator：永动帧源
                          // 会让 pumpAndSettle 永不收敛——87 批前车之鉴）。
                          ? const Scaffold(
                              body: Center(child: Icon(Icons.schedule)))
                          : (_patchRunning && _patchState != null
                              // v4 第 109 批：有激活/未完成 patch → 先进 patch 模式
                              ? PatchRunScreen(
                              state: _patchState!,
                              patchName: _patchName,
                              patchId: _patchId,
                              totalSteps: _patchTotalSteps,
                              stepNames: _patchStepNames,
                              onRun: _patchRunBackend,
                              onPollEvents: _patchPollEvents,
                              onFinished: () async {
                                if (!mounted) return;
                                setState(() => _patchRunning = false);
                              },
                              )
                          : MainScreen(api: api)))
                      : OobeScreen(onComplete: _onOobeComplete)),
              builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx)
                    .copyWith(textScaler: TextScaler.linear(fontScale)),
                child: child!,
              ),
            );
          },
        );
      },
    );
  }
}

/// 启动页：等待内嵌后端就绪；30 秒兜底超时强制放行（后端可能真的起不来）
class _SplashGate extends StatefulWidget {
  const _SplashGate({required this.api});
  final AgnApi api;
  @override
  State<_SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<_SplashGate> {
  Timer? _bailout;

  @override
  void initState() {
    super.initState();
    // boot 最长 25s（15s 后端 + 10s 配置），30s 兜底：超时也放行进主界面
    _bailout = Timer(const Duration(seconds: 30), () {
      if (!AgnApi.instance.backendReady.value) {
        debugPrint('[AGN] 启动页 30s 兜底放行（boot 未完成）');
        AgnApi.instance.backendReady.value = true;
      }
    });
  }

  @override
  void dispose() {
    _bailout?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ShaderMask(
              shaderCallback: (b) => Brand.logoGradient.createShader(b),
              child: const Text('⚡ AGN Studios',
                  style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      color: Colors.white)),
            ),
            const SizedBox(height: 12),
            Text(tr('内嵌后端启动中…'),
                style: TextStyle(fontSize: 12, color: Colors.grey[500])),
          ],
        ),
      ),
    );
  }
}
