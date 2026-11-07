/// OOBE (Out-Of-Box Experience) — v1.4.0 六步开箱流程：
///
/// 欢迎 → 基础权限（通知/存储/相机/悬浮窗，点击弹系统授权框）→
/// 工作模式（Normal/Shizuku/Dhizuku/DeviceOwner/ROOT，选择后自动调起
/// 授权窗口或执行操作）→ 配置终端（Termux / 内置 Ubuntu rootfs 下载）→
/// 电池优化 + 自启动 → APIKey 配置（base url / keys / 模型自动获取 +
/// 识图自动决策 + rpm/tpm）→ 完成（写 oobe_done.flag）
///
/// v1.4.4（三轮验收修复）：
/// - 断点续传：每步进入即写 oobe_progress，中途关闭下次从断开步骤开始
/// - 权限页：lifecycle resumed 自动刷新（悬浮窗从系统设置返回立即更新）
/// - 相机：permanentlyDenied 时引导去应用设置页（否则永远不再弹窗）
/// - Shizuku/Dhizuku：真正调起对方授权弹窗（原生 SDK requestPermission）
/// - 每步未完成 → 「下一步」置灰 + 提示条件 + 可跳过（防永久卡死）
/// - 终端步：显式「下载并安装」按钮 + 进度
/// - 完成时自动开启「广播到局域网」（免得用户手动改）
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../services/agn_api.dart';
import '../services/brand.dart';
import '../services/agn_theme.dart';
import '../services/system_channel.dart';
import '../l10n/app_strings.dart';

class OobeScreen extends StatefulWidget {
  final VoidCallback onComplete;
  const OobeScreen({super.key, required this.onComplete});

  @override
  State<OobeScreen> createState() => _OobeScreenState();

  static Future<String> _getFlagPath() async {
    final docsDir = await getApplicationDocumentsDirectory();
    return '${docsDir.path}/oobe_done.flag';
  }

  static Future<bool> isCompleted() async {
    try {
      final path = await _getFlagPath();
      return File(path).existsSync();
    } catch (_) {
      return false;
    }
  }

  static Future<void> markCompleted() async {
    try {
      final path = await _getFlagPath();
      File(path).writeAsStringSync('done');
    } catch (_) {}
  }

  // ================= v1.4.4：断点续传 =================
  static Future<String> _getProgressPath() async {
    final docsDir = await getApplicationDocumentsDirectory();
    return '${docsDir.path}/oobe_progress';
  }

  /// 读取上次进行到的步骤（无记录/已完成时返回 0）
  static Future<int> loadProgress() async {
    try {
      final f = File(await _getProgressPath());
      if (f.existsSync()) {
        return int.tryParse(f.readAsStringSync().trim()) ?? 0;
      }
    } catch (_) {}
    return 0;
  }

  static Future<void> saveProgress(int step) async {
    try {
      File(await _getProgressPath()).writeAsStringSync('$step');
    } catch (_) {}
  }

  static Future<void> clearProgress() async {
    try {
      final f = File(await _getProgressPath());
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }
}

class _OobeScreenState extends State<OobeScreen>
    with WidgetsBindingObserver {
  int _step = 0;
  static final _titles = [
    tr('欢迎使用 AGN Studios'),
    tr('申请基础权限'),
    tr('选择工作模式'),
    tr('配置终端'),
    tr('电池优化与自启动'),
    tr('APIKey 配置'),
    tr('全部完成'),
  ];

  // —— Step1 权限状态 ——
  final Map<String, bool> _perm = {
    '通知': false, '存储': false, '相机': false, '悬浮窗': false,
  };
  bool _cameraDeniedForever = false; // 拒绝且不再询问 → 引导去应用设置

  // —— Step2 工作模式 ——
  String _mode = 'Normal';
  String _modeStatus = '';
  bool _modeBusy = false;

  // —— Step3 终端 ——
  String _terminal = tr('内置 Ubuntu');
  String _terminalStatus = '';
  bool _builtinInstalled = false;
  bool _downloading = false;
  double _dlProgress = 0;
  Timer? _dlTimer;

  // —— Step4 电池 ——
  bool _batteryOk = false;

  // —— Step5 APIKey ——
  final _baseCtrl = TextEditingController();
  final _keysCtrl = TextEditingController();
  final _rpmCtrl = TextEditingController(text: '60');
  final _tpmCtrl = TextEditingController(text: '15000');
  bool _fetching = false;
  List<Map<String, dynamic>> _fetchedModels = [];
  final Set<String> _selectedModels = {};
  String _keyMsg = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _restore();
  }

  /// 恢复断点 + 刷新权限/终端/电池状态
  Future<void> _restore() async {
    final saved = await OobeScreen.loadProgress();
    if (saved > 0 && saved < _titles.length && mounted) {
      setState(() => _step = saved);
    }
    await _refreshPerms();
    await _refreshStates();
  }

  /// 终端安装状态与电池豁免（进 OOBE / 从设置页返回时刷新）
  Future<void> _refreshStates() async {
    try {
      final t = Map<String, dynamic>.from(
          (AgnApi.instance.configSnapshot['terminal'] ?? <String, dynamic>{})
              as Map);
      _builtinInstalled = (t['builtin_installed'] ?? false) == true;
      _batteryOk = await SystemChannel.isIgnoringBatteryOptimizations();
      if (mounted) setState(() {});
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // v1.4.4：从系统设置页（悬浮窗授权/应用详情/自启动）返回时立即刷新，
    // 此前只有重新请求时才查一次，状态要"等一会"才更新
    if (state == AppLifecycleState.resumed) {
      _refreshPerms();
      _refreshStates();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _dlTimer?.cancel();
    _baseCtrl.dispose();
    _keysCtrl.dispose();
    _rpmCtrl.dispose();
    _tpmCtrl.dispose();
    super.dispose();
  }

  Future<void> _refreshPerms() async {
    // 插件缺失（桌面/测试环境）时安静降级为未授权，不崩页面
    try {
      _perm['通知'] = await Permission.notification.isGranted;
      _perm['存储'] = await Permission.photos.isGranted ||
          await Permission.storage.isGranted;
      _perm['相机'] = await Permission.camera.isGranted;
      _perm['悬浮窗'] = await SystemChannel.canDrawOverlays();
    } catch (_) {
      for (final k in _perm.keys) {
        _perm[k] = false;
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _askPerm(String name) async {
    switch (name) {
      case '通知':
        await Permission.notification.request();
      case '存储':
        // Android 13+ 用 photos（媒体），旧系统 storage
        final r = await Permission.photos.request();
        if (!r.isGranted) await Permission.storage.request();
      case '相机':
        final r = await Permission.camera.request();
        // v1.4.4：永久拒绝时 request() 不再弹窗（"点击无反应"的根因）——
        // 引导去应用设置页手动开启
        if (r.isPermanentlyDenied) {
          _cameraDeniedForever = true;
          await openAppSettings();
        }
      case '悬浮窗':
        await SystemChannel.requestOverlayPermission();
    }
    await _refreshPerms();
  }

  // ================= 工作模式自动授权 =================
  Future<void> _applyMode() async {
    setState(() {
      _modeBusy = true;
      _modeStatus = tr('执行中…');
    });
    final msg = switch (_mode) {
      'Normal' => tr('✓ 普通模式：仅使用 App 自身权限，无需额外授权。'),
      'Shizuku' => await _setupShizuku(),
      'Dhizuku' => await _setupDhizuku(),
      'DeviceOwner' => await _setupOwner(),
      'ROOT' => await _setupRoot(),
      _ => tr('未知模式'),
    };
    await AgnApi.instance
        .patchConfig({'debugger': {'level': _mode.toLowerCase()}});
    if (!mounted) return;
    setState(() {
      _modeBusy = false;
      _modeStatus = msg;
    });
  }

  Future<String> _setupShizuku() async {
    const pkg = 'moe.shizuku.privileged.api';
    if (!await SystemChannel.isAppInstalled(pkg)) {
      await SystemChannel.openApp('com.android.vending');
      return tr('未检测到 Shizuku：已尝试打开应用商店，请安装 Shizuku 后回来点「授权 / 执行」。');
    }
    // v1.4.4：server 运行 → 直接调起 Shizuku 官方授权弹窗
    //（"是否允许 AGN Studios 使用 Shizuku"），不再是"自己去 Shizuku 里授权"
    final r = await SystemChannel.requestShizukuPermission()
        .timeout(const Duration(seconds: 30), onTimeout: () => 'timeout');
    return switch (r) {
      'granted' => tr('✓ Shizuku 授权成功，提权工具可用。'),
      'denied' => tr('授权被拒绝。重新点「授权 / 执行」可再次弹出授权窗口。'),
      'server_not_running' => tr('Shizuku server 未运行（授权窗口弹不出来）：请打开 Shizuku 点「启动」（无线调试或 Root 方式），运行后回来重试。'),
      _ => trParams('无法调起 Shizuku 授权弹窗（{p0}）。请确认 Shizuku 正在运行后重试。', {'p0': r}),
    };
  }

  Future<String> _setupDhizuku() async {
    // v1.4.5：包名修正——Dhizuku 真实包名是 com.rosan.dhizuku（io.github.iamr0s
    // /Rosan），dev.kdrag0n.dhizuku 是早期误用的命名空间，永远检测不到
    final installed =
        await SystemChannel.isAppInstalled('com.rosan.dhizuku');
    if (!installed) {
      await SystemChannel.openApp('com.android.vending');
      return tr('未检测到 Dhizuku：已尝试打开应用商店，请安装后回来点「授权 / 执行」。');
    }
    // v1.4.4：直接调起 Dhizuku 官方授权弹窗
    final r = await SystemChannel.requestDhizukuPermission()
        .timeout(const Duration(seconds: 30), onTimeout: () => 'timeout');
    return switch (r) {
      'granted' => tr('✓ Dhizuku 授权成功（Dhizuku 代持 Device Owner 并转发提权请求）。'),
      'denied' => tr('授权被拒绝。重新点「授权 / 执行」可再次弹出授权窗口。'),
      _ => trParams('无法调起 Dhizuku 授权弹窗（{p0}）。请打开 Dhizuku 确认其已激活后重试。', {'p0': r}),
    };
  }

  Future<String> _setupOwner() async {
    if (await SystemChannel.isDeviceOwner()) {
      return tr('✓ 本 App 已是 Device Owner。');
    }
    // Dhizuku 同款路径：root（或 Shizuku adb）执行 dpm set-device-owner
    final err = await SystemChannel.activateDeviceOwner();
    if (err == null) return tr('✓ Device Owner 激活成功（dpm set-device-owner）。');
    if (await SystemChannel.shizukuServerRunning()) {
      return trParams('Root 途径失败（{p0}）。Shizuku 已运行：可在 Shizuku 终端中执行 `adb shell dpm set-device-owner` 后重试。', {'p0': err});
    }
    return trParams('激活失败：{p0}。Device Owner 需 Root 或 Shizuku（adb）途径。', {'p0': err});
  }

  Future<String> _setupRoot() async {
    final has = await SystemChannel.hasRoot();
    if (!has) {
      return tr('未检测到 Root（Magisk/KernelSU/APatch 均未安装或未授权）。');
    }
    // 主动触发管理器授权弹窗
    final out = await SystemChannel.runSuCommand('id');
    if (out != null && out.contains('uid=0')) {
      return trParams('✓ Root 授权成功（{p0}）。工具调用将自动使用 su 提权。', {'p0': out});
    }
    return tr('请在 Root 管理器弹出的授权框中允许本 App，然后重新点「授权 / 执行」。');
  }

  // ================= 终端 =================
  Future<void> _selectTerminal(String v) async {
    setState(() => _terminal = v);
    await AgnApi.instance.patchConfig({
      'terminal': {'mode': _terminal == 'Termux' ? 'termux' : 'builtin'}
    });
  }

  /// Termux 安装检测（显式按钮，不再自动跳商店）
  /// v1.4.12：已安装 ≠ 可用——必须开启 allow-external-apps 才能被外部
  /// 调起；文案不再笼统打 ✓（验收反馈"提示可用但实际用不了"）
  Future<void> _checkTermux() async {
    const pkg = 'com.termux';
    if (await SystemChannel.isAppInstalled(pkg)) {
      setState(() => _terminalStatus =
          tr('已检测到 Termux 安装。注意：这只是"已安装"，还必须在 Termux 中开启外部应用访问才会真正生效：\n① 打开 Termux，执行：mkdir -p ~/.termux && echo "allow-external-apps=true" >> ~/.termux/termux.properties\n② 完全退出 Termux 后重新打开；\n③ 未完成上述设置时，AGN 会自动改用内置终端执行命令。'));
    } else {
      await SystemChannel.openApp('com.android.vending');
      if (!mounted) return;
      setState(() => _terminalStatus =
          tr('未检测到 Termux：已打开应用商店，请下载安装 Termux，安装后回来点「检测 Termux」。未安装时 AGN 始终使用内置终端。'));
    }
  }

  Future<void> _startRootfsDownload() async {
    setState(() {
      _downloading = true;
      _dlProgress = 0;
      _terminalStatus = tr('开始下载 Ubuntu rootfs（多镜像自动回退）…');
    });
    try {
      final api = AgnApi.instance;
      await api.httpRaw('POST', '/api/tools/install-rootfs', {});
      _dlTimer?.cancel();
      _dlTimer = Timer.periodic(const Duration(milliseconds: 800), (t) async {
        try {
          final snap = await api.httpRaw('GET', '/api/tools/install-rootfs')
              as Map<String, dynamic>;
          final prog = ((snap['progress'] as num?) ?? 0).toDouble();
          final st = (snap['status'] ?? '') as String;
          if (!mounted) return;
          setState(() {
            _dlProgress = prog;
            _terminalStatus = st == 'done'
                ? tr('✓ 内置终端安装完成（Ubuntu rootfs 就绪）')
                : st == 'error'
                    ? trParams('下载失败：{p0}（失败原因会保留在此处）', {'p0': snap['error']})
                    : '$st…${prog.toStringAsFixed(0)}%';
          });
          if (st == 'done') {
            t.cancel();
            _builtinInstalled = true;
            await AgnApi.instance
                .patchConfig({'terminal': {'builtin_installed': true}});
            if (mounted) setState(() => _downloading = false);
          } else if (st == 'error') {
            t.cancel();
            if (mounted) setState(() => _downloading = false);
          }
        } catch (_) {}
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _terminalStatus = trParams('下载启动失败：{p0}', {'p0': e});
      });
    }
  }

  // ================= APIKey 配置 =================
  Future<void> _fetchModels() async {
    final base = _baseCtrl.text.trim();
    final firstKey = _keysCtrl.text
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .firstOrNull;
    if (base.isEmpty || firstKey == null) {
      setState(() => _keyMsg = tr('请先填写 base url 和至少一个 API Key'));
      return;
    }
    setState(() {
      _fetching = true;
      _keyMsg = tr('正在获取模型列表…');
    });
    try {
      final models = await AgnApi.instance.fetchUpstreamModels(base, firstKey);
      if (!mounted) return;
      setState(() {
        _fetchedModels = models;
        _selectedModels
          ..clear()
          ..addAll(models.take(5).map((m) => m['id'] as String));
        _keyMsg = trParams('获取到 {p0} 个模型，勾选要启用的（已按常见模型自动标注识图能力）', {'p0': models.length});
        _fetching = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _keyMsg = trParams('获取失败：{p0}（可稍后在网关页手动添加模型）', {'p0': e});
        _fetching = false;
      });
    }
  }

  Future<void> _saveKeys() async {
    final base = _baseCtrl.text.trim();
    final keys = _keysCtrl.text
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (base.isEmpty || keys.isEmpty) {
      setState(() => _keyMsg = tr('base url 和 API Key 都不能为空'));
      return;
    }
    setState(() => _keyMsg = tr('保存中…'));
    try {
      final api = AgnApi.instance;
      final name = Uri.tryParse(base)?.host ?? tr('自定义提供商');
      final rpm = int.tryParse(_rpmCtrl.text) ?? 60;
      final tpm = int.tryParse(_tpmCtrl.text) ?? 15000;
      final prov = await api.createProvider(name, base, 'openai',
          rpmLimit: rpm, tpmLimit: tpm);
      await api.addApiKeys(prov?['name'] ?? name, keys.join('\n'));
      var added = 0;
      for (final m in _fetchedModels) {
        final id = m['id'] as String;
        if (!_selectedModels.contains(id)) continue;
        final ok = await api.addModel(
          id: id,
          prov: prov?['name'] ?? name,
          effort: RegExp(r'(o1|o3|o4|deepseek-r|think|reason)',
                  caseSensitive: false)
              .hasMatch(id),
          ctx: 32768,
        );
        if (ok) added++;
        // 识图标注（常见模型自动决策）
        if (m['vision'] == true) {
          await api.updateModel(id, {'vision': true});
        }
      }
      if (!mounted) return;
      setState(() => _keyMsg = trParams('✓ 已保存：提供商「{p0}」+ {p1} 把 Key + {p2} 个模型', {'p0': prov?['name'] ?? name, 'p1': keys.length, 'p2': added}));
    } catch (e) {
      if (!mounted) return;
      setState(() => _keyMsg = trParams('保存失败：{p0}', {'p0': e}));
    }
  }

  // ================= 步骤完成判定（未完成 → 下一步置灰） =================
  bool get _canProceed {
    return switch (_step) {
      1 => _perm.values.every((v) => v), // 基础权限全部授权
      2 => _mode == 'Normal' || _modeStatus.startsWith('✓'), // 模式执行成功
      3 => _builtinInstalled || _terminalStatus.startsWith('✓'), // 终端就绪
      4 => _batteryOk, // 电池优化已豁免
      5 => _keyMsg.startsWith('✓'), // APIKey 保存成功
      _ => true,
    };
  }

  String get _blockReason => switch (_step) {
        1 => tr('完成全部基础权限授权后可继续'),
        2 => tr('先选择模式并点「授权 / 执行」，成功（✓）后可继续'),
        3 => tr('先完成终端安装（✓）后可继续'),
        4 => tr('先完成电池优化豁免后可继续'),
        5 => tr('先填写并保存 API Key（✓）后可继续'),
        _ => '',
      };

  // ================= UI =================
  void _next() {
    if (_step < _titles.length - 1) {
      final next = _step + 1;
      OobeScreen.saveProgress(next);
      setState(() => _step = next);
      _refreshStates();
    } else {
      _finish();
    }
  }

  /// 跳过当前步（置灰时的逃生口，防永久卡死；进度照记）
  void _skip() {
    if (_step < _titles.length - 1) {
      final next = _step + 1;
      OobeScreen.saveProgress(next);
      setState(() => _step = next);
      _refreshStates();
    } else {
      _finish();
    }
  }

  Future<void> _finish() async {
    // v1.4.4：自动开启「广播到局域网」——OOBE 完成即可被局域网访问，
    // 不用再手动改设置（验收反馈：完成不了还得手动改，不然没法用）
    await AgnApi.instance
        .patchConfig({'server': {'broadcast_lan': true}});
    await OobeScreen.markCompleted();
    await OobeScreen.clearProgress();
    widget.onComplete();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        elevation: 0,
        automaticallyImplyLeading: false,
        title: Text(trParams('开箱设置 · {p0}/{p1}', {'p0': _step + 1, 'p1': _titles.length}),
            style: const TextStyle(fontSize: 15)),
      ),
      body: Column(
        children: [
          LinearProgressIndicator(
            value: (_step + 1) / _titles.length,
            minHeight: 2.5,
            backgroundColor: const Color(0xFF222228),
            valueColor: AlwaysStoppedAnimation(Brand.primary),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Text(_titles[_step],
                    style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: Colors.white)),
                const SizedBox(height: 6),
                Text(_subtitle,
                    style: TextStyle(
                        fontSize: 12.5,
                        color: Colors.grey[500],
                        height: 1.6)),
                const SizedBox(height: 18),
                ..._stepBody(),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (!_canProceed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(children: [
                    Text(_blockReason,
                        style: TextStyle(
                            fontSize: 11.5, color: Colors.grey[550])),
                    const Spacer(),
                    TextButton(
                        onPressed: _skip,
                        child: Text(tr('跳过此步 →'),
                            style: TextStyle(fontSize: 12))),
                  ]),
                ),
              Row(children: [
                if (_step > 0)
                  TextButton(
                      onPressed: () => setState(() => _step--),
                      child: Text(tr('上一步'))),
                const Spacer(),
                FilledButton(
                  style: FilledButton.styleFrom(
                      backgroundColor: Brand.primary,
                      foregroundColor: Colors.black,
                      disabledBackgroundColor:
                          Brand.primary.withOpacity(0.25),
                      disabledForegroundColor: Colors.white54,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 28, vertical: 12)),
                  // v1.4.4：未完成 → 置灰不可点
                  onPressed: _canProceed ? _next : null,
                  child: Text(
                      _step == _titles.length - 1 ? tr('开始使用') : tr('下一步')),
                ),
              ]),
            ]),
          ),
        ],
      ),
    );
  }

  String get _subtitle => switch (_step) {
        0 => tr('AGN2.0 · 本机自带后端 + 多 Key 网关 + 工具调用。\n以下几步把权限、工作模式、终端与模型配好，全部可稍后在设置中修改。\n中途退出也不要紧——下次打开会从断开的地方继续。'),
        1 => tr('点「授权」会弹出系统授权框；全部授权后才能继续（也可点右下角跳过，稍后在设置里补）。'),
        2 => tr('选择提权方式。点「授权 / 执行」会直接弹出对应的授权窗口（Shizuku/Dhizuku 由对方弹出"是否允许"，无需手动前往）。'),
        3 => tr('内置终端 = 下载 Ubuntu rootfs（多镜像加速，约 30MB）；Termux = 复用已装的 Termux 执行命令。'),
        4 => tr('防止后台被杀：关闭电池优化 + 厂商自启动白名单。'),
        5 => tr('填 base url 与 API Key（每行一个）。可自动获取模型列表；常见模型自动判断识图能力；可配置 rpm/tpm 限制。'),
        _ => tr('全部就绪！已自动开启「广播到局域网」。随时可在「设置」里调整每一项。'),
      };

  List<Widget> _stepBody() {
    switch (_step) {
      case 0:
        return [
          ShaderMask(
            shaderCallback: (b) => Brand.logoGradient.createShader(b),
            child: const Text('⚡ AGN Studios',
                style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.bold,
                    color: Colors.white)),
          ),
        ];
      case 1:
        return [
          for (final name in _perm.keys)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                _perm[name] == true
                    ? Icons.check_circle
                    : Icons.radio_button_unchecked,
                color: _perm[name] == true
                    ? AppC.okStrong
                    : Colors.grey[600],
                size: 20,
              ),
              title: Text(tr(name),
                  style:
                      const TextStyle(fontSize: 14, color: Colors.white)),
              subtitle: Text(
                  name == '相机' && _cameraDeniedForever && _perm[name] != true
                      ? tr('已被永久拒绝：请到应用设置页手动开启（点「授权」直达）')
                      : _perm[name] == true
                          ? tr('已授权')
                          : tr('未授权'),
                  style:
                      TextStyle(fontSize: 11, color: Colors.grey[500])),
              trailing: _perm[name] == true
                  ? null
                  : OutlinedButton(
                      onPressed: () => _askPerm(name),
                      child: Text(tr('授权'),
                          style: TextStyle(fontSize: 12))),
            ),
        ];
      case 2:
        return [
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(
                  value: 'Normal',
                  label: Text('Normal', style: TextStyle(fontSize: 11))),
              ButtonSegment(
                  value: 'Shizuku',
                  label: Text('Shizuku', style: TextStyle(fontSize: 11))),
              ButtonSegment(
                  value: 'Dhizuku',
                  label: Text('Dhizuku', style: TextStyle(fontSize: 11))),
            ],
            selected: {_mode}.where((m) => m != 'DeviceOwner' && m != 'ROOT').toSet(),
            onSelectionChanged: (s) {
              if (s.isEmpty) return;
              setState(() {
                _mode = s.first;
                _modeStatus = '';
              });
            },
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
          ),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(
                  value: 'DeviceOwner',
                  label:
                      Text('DeviceOwner', style: TextStyle(fontSize: 11))),
              ButtonSegment(
                  value: 'ROOT',
                  label: Text('ROOT', style: TextStyle(fontSize: 11))),
            ],
            // 默认 Normal 时本组无选中（五个模式分两组展示），必须允许空选中
            selected:
                {_mode}.where((m) => m == 'DeviceOwner' || m == 'ROOT').toSet(),
            emptySelectionAllowed: true,
            onSelectionChanged: (s) {
              if (s.isEmpty) return;
              setState(() {
                _mode = s.first;
                _modeStatus = '';
              });
            },
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: _modeBusy ? null : _applyMode,
            child: Text(_modeBusy ? tr('执行中…') : tr('授权 / 执行')),
          ),
          if (_modeStatus.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_modeStatus,
                  style: TextStyle(
                      fontSize: 12,
                      height: 1.6,
                      color: _modeStatus.startsWith('✓')
                          ? AppC.ok
                          : AppC.warn)),
            ),
        ];
      case 3:
        return [
          SegmentedButton<String>(
            segments: [
              ButtonSegment(
                  value: tr('内置 Ubuntu'),
                  label:
                      Text(tr('内置 Ubuntu'), style: TextStyle(fontSize: 12))),
              ButtonSegment(
                  value: 'Termux',
                  label: Text('Termux', style: TextStyle(fontSize: 12))),
            ],
            selected: {_terminal},
            onSelectionChanged: (s) => _selectTerminal(s.first),
          ),
          const SizedBox(height: 14),
          // v1.4.4：显式下载按钮（此前选择即静默开始下载，用户找不到入口）
          if (_terminal == '内置 Ubuntu')
            OutlinedButton.icon(
              onPressed: _downloading ? null : _startRootfsDownload,
              icon: Icon(_builtinInstalled
                  ? Icons.refresh
                  : Icons.download_outlined),
              label: Text(_builtinInstalled
                  ? tr('已安装 · 重新下载')
                  : tr('下载并安装 Ubuntu rootfs')),
            )
          else
            OutlinedButton.icon(
              onPressed: _checkTermux,
              icon: const Icon(Icons.terminal_outlined),
              label: Text(tr('检测 Termux 安装')),
            ),
          if (_downloading) ...[
            const SizedBox(height: 10),
            LinearProgressIndicator(
                value: _dlProgress / 100,
                valueColor: AlwaysStoppedAnimation(Brand.primary)),
            const SizedBox(height: 4),
            Text(trParams('下载中 {p0}%', {'p0': _dlProgress.toStringAsFixed(0)}),
                style: TextStyle(
                    fontSize: 11, color: Colors.grey[500])),
          ],
          if (_terminalStatus.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(_terminalStatus,
                  style: TextStyle(
                      fontSize: 12,
                      height: 1.6,
                      color: _terminalStatus.startsWith('✓')
                          ? AppC.ok
                          : Colors.grey[500])),
            ),
        ];
      case 4:
        return [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.battery_saver,
                color: _batteryOk ? AppC.ok : AppC.warn),
            title: Text(tr('电池优化豁免'),
                style: TextStyle(fontSize: 14, color: Colors.white)),
            subtitle: Text(
                _batteryOk ? tr('✓ 已豁免') : tr('弹出系统授权框，选择「允许」'),
                style: TextStyle(
                    fontSize: 11,
                    color: _batteryOk ? AppC.ok : Colors.grey[500])),
            trailing: _batteryOk
                ? null
                : OutlinedButton(
                    onPressed: () async {
                      await SystemChannel
                          .requestIgnoreBatteryOptimizations();
                      _refreshStates();
                    },
                    child: Text(tr('授权'))),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.play_circle_outline,
                color: AppC.ok),
            title: Text(tr('自启动设置'),
                style: TextStyle(fontSize: 14, color: Colors.white)),
            subtitle: Text(tr('跳转厂商自启动管理页，把本 App 加入白名单'),
                style: TextStyle(fontSize: 11, color: Colors.grey[500])),
            trailing: OutlinedButton(
                onPressed: () => SystemChannel.openAutostartSettings(),
                child: Text(tr('前往'))),
          ),
        ];
      case 5:
        return [
          TextField(
            controller: _baseCtrl,
            style: const TextStyle(fontSize: 13, color: Colors.white),
            decoration: _dec(tr('Base URL（如 https://api.example.com/v1）')),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _keysCtrl,
            maxLines: 4,
            style: const TextStyle(fontSize: 13, color: Colors.white),
            decoration: _dec(tr('API Keys（每行一个）')),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _rpmCtrl,
                keyboardType: TextInputType.number,
                style: const TextStyle(fontSize: 13, color: Colors.white),
                decoration: _dec(tr('RPM 限制')),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _tpmCtrl,
                keyboardType: TextInputType.number,
                style: const TextStyle(fontSize: 13, color: Colors.white),
                decoration: _dec(tr('TPM 限制')),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            OutlinedButton.icon(
              onPressed: _fetching ? null : _fetchModels,
              icon: const Icon(Icons.cloud_download_outlined, size: 16),
              label: Text(tr('自动获取模型')),
            ),
            const SizedBox(width: 10),
            FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: Brand.primary,
                  foregroundColor: Colors.black),
              onPressed: _saveKeys,
              child: Text(tr('保存')),
            ),
          ]),
          if (_keyMsg.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(_keyMsg,
                  style: TextStyle(
                      fontSize: 12,
                      height: 1.6,
                      color: _keyMsg.startsWith('✓')
                          ? AppC.ok
                          : Colors.grey[500])),
            ),
          if (_fetchedModels.isNotEmpty) ...[
            const SizedBox(height: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: _fetchedModels.length,
                itemBuilder: (ctx, i) {
                  final m = _fetchedModels[i];
                  final id = m['id'] as String;
                  final sel = _selectedModels.contains(id);
                  return CheckboxListTile(
                    dense: true,
                    value: sel,
                    controlAffinity: ListTileControlAffinity.leading,
                    activeColor: Brand.primary,
                    title: Text(id,
                        style: const TextStyle(
                            fontSize: 12.5, color: Colors.white)),
                    subtitle: Text(
                        m['vision'] == true ? tr('识图 ✓（自动判定）') : tr('文本'),
                        style: TextStyle(
                            fontSize: 10,
                            color: m['vision'] == true
                                ? AppC.ok
                                : Colors.grey[600])),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        _selectedModels.add(id);
                      } else {
                        _selectedModels.remove(id);
                      }
                    }),
                  );
                },
              ),
            ),
          ],
        ];
      default:
        return [
          ListTile(
            leading:
                Icon(Icons.check_circle, color: AppC.okStrong),
            title: Text(tr('配置完成'),
                style: TextStyle(fontSize: 15, color: Colors.white)),
            subtitle: Text(
                tr('已自动开启「广播到局域网」，局域网设备可直接访问本机后端。\n模型 / Key / 权限 / 终端均可在「设置」中随时修改'),
                style: TextStyle(fontSize: 11, color: Colors.grey)),
          ),
        ];
    }
  }

  InputDecoration _dec(String hint) => InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(fontSize: 11.5, color: Colors.grey[600]),
        filled: true,
        fillColor: AppC.field,
        isDense: true,
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: AppC.border)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: AppC.border)),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: Brand.primary)),
      );
}
