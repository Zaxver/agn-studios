/// 网关控制台 — 多提供商 Key 池路由控制台。
///
/// 结构抄 index.html：
/// - 顶栏：标题 = 当前页面名（与底部按钮统一）
/// - 底部导航：API Key / 提供商（模型 tab 已并入设置页「模型设置」）
/// - 统计：总览 stat-grid（成功/失败/换Key/成功率/Token）+ 24h 请求直方图
///   （绿=成功 红=失败）+ 24h Token 用量 + 按提供商/模型/Key 三张表
/// - 提供商：左列表（色点+名+Key数 badge）+ 右详情（基本信息/配额与速率）
/// - 模型：subtabs（模型信息/模型组管理）+ 过滤 chips + 模型卡片（启用开关）
/// - 策略：过滤器（不改变模型组/提供商）+ 优先策略（关键字 3/4/5）+
///   演示 dry-run（路由结果 banner + 候选表）
/// - 设置：基本（冷却/重试/全冷却等待，真实读写服务端）+ 本地鉴权 +
///   服务信息（固定 11828 回环）+ 配置文件（导出/导入 JSON）+ 回收站
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import '../services/agn_api.dart';
import 'api_keys_screen.dart';
import '../services/agn_theme.dart';
import '../widgets/top_toast.dart';

class GatewayScreen extends StatefulWidget {
  final AgnApi api;
  /// 初始 tab（0=API Key 1=提供商 2=模型）；设置页「添加模型」直达模型 tab
  final int initialTab;
  const GatewayScreen({super.key, required this.api, this.initialTab = 0});

  @override
  State<GatewayScreen> createState() => _GatewayScreenState();
}

class _GatewayScreenState extends State<GatewayScreen> {
  late int _tab = widget.initialTab.clamp(0, 2); // 默认首屏 = API Key
  // v1.4.1：设置 tab 并入（冷却/重试/等待/导入导出/IP 限流）——
  // 设置页「API Keys」直达本页，不再经中间页二次点击（验收：仍需二次进入）
  static const _tabLabels = ['API Key', '提供商', '设置'];
  static const _tabIcons = [
    Icons.vpn_key_outlined,
    Icons.layers_outlined,
    Icons.settings_outlined,
  ];
  // v1.4.4：AppBar「+」转发给提供商 tab 的内部新建对话框
  final GlobalKey<_ProvidersTabState> _providersKey =
      GlobalKey<_ProvidersTabState>();

  void _toast(String msg) => TopToast.show(context, msg);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AgC.bg,
      appBar: AppBar(
        backgroundColor: AgC.bg,
        elevation: 0,
        title: Text(_tabLabels[_tab],
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: AgC.textPrimary)),
        iconTheme: IconThemeData(color: AgC.textPrimary),
        // v1.4.4：提供商 tab 常驻「+」——空态页此前只有"点击上方"文案
        // 而上方什么都没有，用户找不到新建入口
        actions: [
          if (_tab == 1)
            IconButton(
              tooltip: '新建提供商',
              icon: Icon(Icons.add, color: AgC.textPrimary),
              onPressed: () {
                // 转发给 _ProvidersTab 内部的新建对话框（经 key 调用）
                _providersKey.currentState?.openCreateDialog();
              },
            ),
        ],
      ),
      body: IndexedStack(
        index: _tab,
        children: [
          ApiKeysBoard(api: widget.api),
          _ProvidersTab(key: _providersKey, api: widget.api, toast: _toast),
          // v1.4.1：GatewaySettingsContent 内部是 shrinkWrap + NeverScrollable
          // 的 ListView（原设计嵌在设置中间页的滚动容器里），并入 tab 后
          // 必须补外层滚动，否则底部（导入导出/回收站）永远不可达。
          SingleChildScrollView(
            child: GatewaySettingsContent(api: widget.api),
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        backgroundColor: AgC.card,
        indicatorColor: AgC.pink.withOpacity(0.15),
        height: 64,
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          for (var i = 0; i < _tabLabels.length; i++)
            NavigationDestination(
              icon: Icon(_tabIcons[i],
                  size: 20,
                  color: _tab == i
                      ? AgC.pink
                      : AgC.textSecondary),
              label: _tabLabels[i],
            ),
        ],
      ),
    );
  }
}

// ================================================================
// 通用小组件
// ================================================================

class _SectionTitle extends StatelessWidget {
  final String text;
  final String? note;
  const _SectionTitle(this.text, [this.note]);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(text,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AgC.textPrimary)),
          if (note != null) ...[
            const SizedBox(width: 8),
            Text(note!,
                style: TextStyle(
                    fontSize: 11, color: AgC.textTertiary)),
          ],
        ],
      ),
    );
  }
}

/// 卡片容器（.card card-pad）
class _Card extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  const _Card({required this.child, this.padding = const EdgeInsets.all(14)});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: AgC.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AgC.border, width: 0.8),
      ),
      child: child,
    );
  }
}

// ================================================================
// 提供商（providers）
// ================================================================
class _ProvidersTab extends StatefulWidget {
  final AgnApi api;
  final void Function(String) toast;
  const _ProvidersTab({super.key, required this.api, required this.toast});

  @override
  State<_ProvidersTab> createState() => _ProvidersTabState();
}

class _ProvidersTabState extends State<_ProvidersTab> {
  int _sel = 0;
  final _nameCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  final _rpmCtrl = TextEditingController();
  final _tpmCtrl = TextEditingController();
  // v1.4.5：余额轮询（网关 quota 特性）——服务端每 10 分钟自动探测，
  // 这里再挂一个同步轮询 + 手动刷新
  Map<String, dynamic> _balances = {};
  bool _balanceProbing = false;
  Timer? _balancePoll;

  @override
  void initState() {
    super.initState();
    // v1.4.1：IndexedStack 常驻构建（设置 tab 并入后），首帧时远程提供商
    // 可能尚未同步——空列表会锁死在「暂无提供商」。与 ApiKeysBoard 对齐：
    // initState 拉取后刷新。
    _refresh();
    _loadBalances();
    _balancePoll = Timer.periodic(
        const Duration(minutes: 10), (_) => _loadBalances());
  }

  Future<void> _loadBalances({bool refresh = false}) async {
    final d = await widget.api.fetchProviderBalances(refresh: refresh);
    if (!mounted) return;
    setState(() {
      _balances =
          (d['balances'] as Map?)?.cast<String, dynamic>() ?? const {};
      _balanceProbing = d['probing'] == true;
    });
  }

  Future<void> _refresh() async {
    await widget.api.syncGateway();
    if (mounted) setState(() {});
  }

  /// v1.4.4：AppBar「+」的转发入口
  void openCreateDialog() => _showCreateDialog();

  /// 余额行文案（详情卡显示用）
  String _balanceText(String provName) {
    final b = _balances[provName];
    if (b == null) {
      return _balanceProbing ? '探测中…' : '暂无数据';
    }
    final st = (b['state'] ?? '') as String;
    if (st == 'ok') {
      final total = (b['total'] as num?)?.toDouble() ?? 0;
      final used = (b['used'] as num?)?.toDouble() ?? 0;
      return '\$${used.toStringAsFixed(2)} / \$${total.toStringAsFixed(2)}';
    }
    if (st == 'unavailable') return '无可用 Key';
    return '上游不支持查询';
  }

  Color _balanceColor(String provName) {
    final b = _balances[provName];
    final st = (b?['state'] ?? '') as String;
    if (st == 'ok') {
      final total = (b?['total'] as num?)?.toDouble() ?? 0;
      final used = (b?['used'] as num?)?.toDouble() ?? 0;
      if (total <= 0) return AgC.warnText;
      return used / total > 0.9 ? AgC.warnText : AgC.okText;
    }
    return AgC.textTertiary;
  }

  @override
  void dispose() {
    _balancePoll?.cancel();
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _rpmCtrl.dispose();
    _tpmCtrl.dispose();
    super.dispose();
  }

  /// 新建提供商（对话框：名称 / Base URL / 协议）
  Future<void> _showCreateDialog() async {
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController(text: 'https://');
    String proto = 'openai';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          backgroundColor: AgC.card,
          title: const Text('新建提供商', style: TextStyle(fontSize: 15)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                // v1.4.12：不自动弹键盘
                style: TextStyle(
                    fontSize: 13, color: AgC.textPrimary),
                decoration: InputDecoration(
                    labelText: '名称',
                    labelStyle: TextStyle(
                        fontSize: 12, color: AgC.textTertiary)),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: urlCtrl,
                style: TextStyle(
                    fontSize: 13,
                    color: AgC.textPrimary,
                    fontFamily: 'monospace'),
                decoration: InputDecoration(
                    labelText: 'Base URL',
                    labelStyle: TextStyle(
                        fontSize: 12, color: AgC.textTertiary)),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final p in const ['openai', 'anthropic'])
                    GestureDetector(
                      onTap: () => setDialog(() => proto = p),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: proto == p
                              ? AgC.pink.withOpacity(0.15)
                              : AgC.raised,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                              color: proto == p
                                  ? AgC.pink
                                  : AgC.border),
                        ),
                        child: Text(p,
                            style: TextStyle(
                                fontSize: 11,
                                color: proto == p
                                    ? AgC.pink
                                    : AgC.textSecondary)),
                      ),
                    ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('创建',
                  style: TextStyle(color: AgC.pink)),
            ),
          ],
        ),
      ),
    );
    if (ok == true && nameCtrl.text.trim().isNotEmpty) {
      final created = await widget.api.createProvider(
        nameCtrl.text.trim(),
        urlCtrl.text.trim(),
        proto,
      );
      if (!mounted) return;
      if (created != null) {
        setState(() {
          _sel = widget.api.providers.length - 1;
          _nameCtrl.clear();
          _urlCtrl.clear();
        });
        widget.toast('提供商已创建');
      } else {
        widget.toast('创建失败（后端未连接）');
      }
    }
  }

  void _loadToCtrls(Map<String, dynamic> p) {
    _nameCtrl.text = p['name'] ?? '';
    _urlCtrl.text = p['base'] ?? '';
    _rpmCtrl.text = '${p['rpmLimit'] ?? 0}';
    _tpmCtrl.text = '${p['tpmLimit'] ?? 0}';
  }

  @override
  Widget build(BuildContext context) {
    final provs = widget.api.providers;
    if (provs.isEmpty) {
      // v1.4.4：空态页此前只有"点击上方「+ 新建提供商」"文案而上方没有
      // 按钮（找不到新建入口的根因）——补上新建按钮
      return ListView(padding: const EdgeInsets.all(16), children: [
        const SizedBox(height: 24),
        Center(
          child: Text('还没有提供商',
              style: TextStyle(
                  fontSize: 15, color: AgC.textSecondary)),
        ),
        const SizedBox(height: 6),
        Center(
          child: Text('添加 OpenAI 兼容 API 提供商与 Key 池',
              style:
                  TextStyle(fontSize: 12, color: AgC.textTertiary)),
        ),
        const SizedBox(height: 20),
        Align(
          alignment: Alignment.center,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: AgC.pink,
              foregroundColor: Colors.black,
              padding:
                  const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
            ),
            onPressed: () => _showCreateDialog(),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('新建提供商'),
          ),
        ),
      ]);
    }
    if (_sel >= provs.length) _sel = 0;
    final p = provs[_sel];
    if (_nameCtrl.text.isEmpty) _loadToCtrls(p);
    final kc = widget.api.apiKeys.where((k) => k.prov == p['name']).length;
    final mc = widget.api.models.where((m) => m['prov'] == p['id']).length;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      children: [
        // —— 新建提供商（最上方）——
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: AgC.pink,
              side: BorderSide(color: AgC.pink),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              textStyle: const TextStyle(fontSize: 12),
            ),
            onPressed: () => _showCreateDialog(),
            icon: const Icon(Icons.add, size: 16),
            label: const Text('新建提供商'),
          ),
        ),
        const SizedBox(height: 12),
        // —— 提供商列表——
        _Card(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Column(
            children: [
              for (var i = 0; i < provs.length; i++)
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    setState(() {
                      _sel = i;
                      _nameCtrl.clear();
                      _urlCtrl.clear();
                      _loadToCtrls(provs[i]);
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 6, vertical: 10),
                    decoration: BoxDecoration(
                      border: Border(
                          bottom: BorderSide(
                              color: AgC.border.withOpacity(0.6),
                              width: 0.6)),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 8, height: 8,
                          decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AgC.provDots[
                                  (provs[i]['dot'] ?? 0) as int]),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(provs[i]['name'] as String,
                              style: TextStyle(
                                  fontSize: 13,
                                  color: AgC.textPrimary)),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: AgC.raised,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: AgC.border),
                          ),
                          child: Text(
                            '${widget.api.apiKeys.where((k) => k.prov == provs[i]['name']).length}',
                            style: TextStyle(
                                fontSize: 11,
                                color: AgC.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // —— 详情 ——
        _SectionTitle(p['name'] as String, '协议 ${p['proto']}'),
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('基本信息',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AgC.textPrimary)),
              const SizedBox(height: 8),
              _field('名称', _nameCtrl),
              _field('Base URL', _urlCtrl, mono: true),
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 4),
                child: Text(
                  '托管模型 $mc 个 · Key $kc 把（Key 在 API Key 板统一管理）',
                  style: TextStyle(
                      fontSize: 11, color: AgC.textTertiary),
                ),
              ),
              // v1.4.5：余额/用量行（网关 quota 轮询；one-api 系探测，
              // 不支持的上游显示"上游不支持查询"）+ 手动刷新
              Divider(color: AgC.border, height: 20),
              Row(children: [
                Text('余额',
                    style: TextStyle(
                        fontSize: 12, color: AgC.textSecondary)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _balanceText(p['name'] as String),
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _balanceColor(p['name'] as String)),
                  ),
                ),
                if (_balanceProbing)
                  const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                GestureDetector(
                  onTap: () => _loadBalances(refresh: true),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(Icons.refresh, size: 16,
                        color: AgC.textSecondary),
                  ),
                ),
              ]),
              Divider(color: AgC.border, height: 20),
              Text('配额与速率',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AgC.textPrimary)),
              const SizedBox(height: 2),
              Text('RPM/TPM 可手填或采用自动检测结果',
                  style: TextStyle(
                      fontSize: 11, color: AgC.textTertiary)),
              const SizedBox(height: 8),
              _field('RPM', _rpmCtrl),
              _field('TPM', _tpmCtrl),
              _kv('配额重置时间', '${p['resetAt'] ?? '-'}'),
              _kv('重置配额（token）', '${p['resetQuota'] ?? 0}'),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: AgC.pink,
                        foregroundColor: Colors.black,
                      ),
                      onPressed: () async {
                        final ok = await widget.api.updateProvider(
                            p['id'] as String, {
                          'name': _nameCtrl.text.trim(),
                          'base': _urlCtrl.text.trim(),
                          'rpmLimit': int.tryParse(_rpmCtrl.text) ?? 0,
                          'tpmLimit': int.tryParse(_tpmCtrl.text) ?? 0,
                        });
                        widget.toast(ok ? '提供商已保存' : '保存失败（后端未连接）');
                        setState(() {});
                      },
                      child: const Text('保存'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AgC.errText,
                      side: BorderSide(color: AgC.errText.withOpacity(0.6)),
                    ),
                    onPressed: () async {
                      final ok = await widget.api.deleteProvider(p['id'] as String);
                      widget.toast(ok ? '提供商已删除' : '删除失败（后端异常）');
                      if (mounted) setState(() => _sel = 0);
                    },
                    child: const Text('删除'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _field(String label, TextEditingController ctrl, {bool mono = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(
                  fontSize: 11, color: AgC.textTertiary)),
          const SizedBox(height: 4),
          TextField(
            controller: ctrl,
            style: TextStyle(
                fontSize: 13,
                color: AgC.textPrimary,
                fontFamily: mono ? 'monospace' : null),
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: AgC.raised,
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: AgC.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: AgC.pink),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _kv(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Text(label,
              style: TextStyle(
                  fontSize: 11, color: AgC.textTertiary)),
          const Spacer(),
          Text(value,
              style: TextStyle(
                  fontSize: 13, color: AgC.textPrimary)),
        ],
      ),
    );
  }
}

// ================================================================
// 设置（settings）
/// 含基本设置 / 本地鉴权 / 服务信息 / 配置文件 / 回收站。
/// 全部字段真实读写服务端 config.gateway（GET|PATCH /api/gateway）。
class GatewaySettingsContent extends StatefulWidget {
  final AgnApi api;
  final void Function(String)? toast;
  const GatewaySettingsContent({super.key, required this.api, this.toast});

  @override
  State<GatewaySettingsContent> createState() => _GatewaySettingsContentState();
}

class _GatewaySettingsContentState extends State<GatewaySettingsContent> {
  void _toast(String msg) {
    final t = widget.toast;
    if (t != null) {
      t(msg);
    } else {
      TopToast.show(context, msg);
    }
  }

  Map<String, dynamic>? _gw;
  bool _loading = true;
  final _cooldownCtrl = TextEditingController();
  final _retryCtrl = TextEditingController();
  final _holdCtrl = TextEditingController();
  final _authTokenCtrl = TextEditingController();
  /// v1.4.2：路由策略排序键（路由策略排序键，≤3 个）
  List<String> _sorts = [];
  /// v1.4.4：模型组（组名 → 成员模型 id 列表；/v1 请求组名时组内轮换）
  Map<String, dynamic> _groups = {};

  static const _sortKeyOptions = [
    ('A', '成功率优先'),
    ('B', 'rpm 余量'),
    ('C', 'tpm 余量'),
    ('D', '首字延迟'),
    ('K', '综合可用度'),
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final g = await widget.api.getGatewaySettings();
    if (!mounted) return;
    final st = g['strategy'] is Map
        ? Map<String, dynamic>.from(g['strategy'] as Map)
        : <String, dynamic>{};
    setState(() {
      _gw = g;
      _loading = false;
      _cooldownCtrl.text = '${(g['cooldown'] ?? 30) as num}';
      _retryCtrl.text = '${(g['max_retry'] ?? 3) as num}';
      _holdCtrl.text = '${(g['hold'] ?? 120) as num}';
      _authTokenCtrl.text = (g['auth_token'] ?? '') as String;
      _sorts = [for (final s in (st['sort'] as List? ?? const [])) s.toString()];
      _groups = g['groups'] is Map
          ? Map<String, dynamic>.from(g['groups'] as Map)
          : <String, dynamic>{};
    });
  }

  @override
  void dispose() {
    _cooldownCtrl.dispose();
    _retryCtrl.dispose();
    _holdCtrl.dispose();
    _authTokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveBasic() async {
    final patch = <String, dynamic>{
      'cooldown': (int.tryParse(_cooldownCtrl.text.trim()) ?? 30).clamp(0, 3600),
      'max_retry': (int.tryParse(_retryCtrl.text.trim()) ?? 3).clamp(1, 10),
      'hold': (int.tryParse(_holdCtrl.text.trim()) ?? 120).clamp(0, 600),
    };
    final ok = await widget.api.patchGatewaySettings(patch);
    if (!mounted) return;
    _toast(ok ? '网关设置已保存' : '保存失败（后端未连接）');
    if (ok) _load();
  }

  /// v1.4.2：切换路由排序键（≤3 个，顺序即优先级；即时 PATCH 保存）
  Future<void> _toggleSortKey(String key) async {
    final next = List<String>.of(_sorts);
    if (next.contains(key)) {
      next.remove(key);
    } else {
      if (next.length >= 3) {
        _toast('最多选择 3 个排序键');
        return;
      }
      next.add(key);
    }
    setState(() => _sorts = next);
    final ok = await widget.api
        .patchGatewaySettings({'strategy': {'sort': next}});
    if (!mounted) return;
    _toast(ok ? '路由策略已保存' : '保存失败（后端未连接）');
  }

  Future<void> _saveAuth(bool enabled) async {
    final ok = await widget.api.patchGatewaySettings({
      'auth_enabled': enabled,
      'auth_token': _authTokenCtrl.text.trim(),
    });
    if (!mounted) return;
    _toast(ok
        ? (enabled ? '本地鉴权已开启' : '本地鉴权已关闭')
        : '保存失败（后端未连接）');
    if (ok) _load();
  }

  // ============ v1.4.4：模型组（模型组管理） ============
  /// 新建/编辑模型组：组名 + 从模型目录勾选成员
  Future<void> _editGroup([String? existingName]) async {
    final nameCtrl = TextEditingController(text: existingName ?? '');
    final selected = existingName != null
        ? List<String>.of([
            for (final m in (_groups[existingName] as List? ?? const []))
              m.toString(),
          ])
        : <String>[];
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: AppC.card,
          title: Text(existingName == null ? '新建模型组' : '编辑模型组',
              style: const TextStyle(fontSize: 15)),
          content: SizedBox(
            width: 340,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: nameCtrl,
                enabled: existingName == null,
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  hintText: '组名（作为 /v1 的 model id，如 claude-group）',
                  hintStyle: TextStyle(
                      fontSize: 11, color: Colors.grey[600]),
                  filled: true,
                  fillColor: AppC.field,
                  isDense: true,
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: Text('成员模型（请求组名时组内轮换 = 负载分散）',
                    style: TextStyle(
                        fontSize: 11, color: AgC.textTertiary)),
              ),
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: widget.api.models.isEmpty
                    ? Text('模型目录为空——先在提供商 tab 添加模型',
                        style: TextStyle(
                            fontSize: 12, color: AgC.textTertiary))
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          for (final m in widget.api.models)
                            CheckboxListTile(
                              dense: true,
                              value: selected.contains(m['id']),
                              controlAffinity:
                                  ListTileControlAffinity.leading,
                              activeColor: AgC.pink,
                              title: Text('${m['id']}',
                                  style: TextStyle(
                                      fontSize: 12.5,
                                      color: AgC.textPrimary)),
                              subtitle: Text('${m['prov'] ?? ''}',
                                  style: TextStyle(
                                      fontSize: 10,
                                      color: AgC.textTertiary)),
                              onChanged: (v) => setD(() {
                                final id = m['id'] as String;
                                if (v == true) {
                                  selected.add(id);
                                } else {
                                  selected.remove(id);
                                }
                              }),
                            ),
                        ],
                      ),
              ),
            ]),
          ),
          actions: [
            if (existingName != null)
              TextButton(
                  onPressed: () => Navigator.pop(ctx, 'delete'),
                  child: Text('删除组', style: TextStyle(color: AppC.err))),
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('保存',
                  style: TextStyle(color: AgC.pink)),
            ),
          ],
        ),
      ),
    );
    if (ok == null || ok == false || !mounted) return;
    final next = Map<String, dynamic>.of(_groups);
    if (ok == 'delete') {
      next.remove(existingName);
    } else {
      final name = nameCtrl.text.trim();
      if (name.isEmpty || selected.isEmpty) {
        _toast('组名与成员都不能为空');
        return;
      }
      next[name] = selected;
    }
    final saved =
        await widget.api.patchGatewaySettings({'groups': next});
    if (!mounted) return;
    _toast(saved ? '模型组已保存' : '保存失败（后端未连接）');
    if (saved) _load();
  }

  /// 导出网关配置 JSON 到本机目录（真实文件）
  Future<void> _exportConfig() async {
    final text = await widget.api.exportGatewayConfig();
    if (text == null) {
      _toast('导出失败');
      return;
    }
    try {
      final dir = await getApplicationDocumentsDirectory();
      final f = File('${dir.path}/agn-gateway-'
          '${DateTime.now().millisecondsSinceEpoch ~/ 1000}.json');
      await f.writeAsString(text);
      _toast('已导出到 ${f.path}');
    } catch (e) {
      _toast('导出失败：$e');
    }
  }

  /// 导入网关配置 JSON（真实合并进后端）
  Future<void> _importConfig({bool legacy = false}) async {
    // file_picker 13.x：静态方法直接返回 List<PlatformFile>；
    // withData/bytes 已移除，统一用 readAsBytes() 跨平台读取
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json'],
    );
    if (files.isEmpty) return;
    final file = files.first;
    final text = utf8.decode(await file.readAsBytes());
    final n = await widget.api.importGatewayConfig(text, legacy: legacy);
    if (!mounted) return;
    if (n < 0) {
      _toast('导入失败：不是合法的网关配置 JSON');
    } else {
      _toast('已导入 $n 项（提供商/Key/模型'
          '${legacy ? '，全局设置保持不变' : '/网关参数'}）');
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final recycled = widget.api.recycledCount;
    final authOn = _gw?['auth_enabled'] == true;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        const _SectionTitle('基本', '真实读写服务端 config.gateway'),
        _Card(
          child: _loading
              ? const Padding(
                  padding: EdgeInsets.all(20),
                  child: Center(
                      child: CircularProgressIndicator(strokeWidth: 2)),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _field('Key 失败冷却时间（秒）', _cooldownCtrl,
                        hint: 'Key 报错后冷却多久再参与路由'),
                    _field('每请求最大换 Key 重试次数', _retryCtrl,
                        hint: '请求失败时换一把 Key 重试'),
                    _field('全部冷却最长等待（秒）', _holdCtrl,
                        hint: '所有 Key 都在冷却时最长等待恢复时间'),
                    const SizedBox(height: 4),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: AgC.pink,
                          foregroundColor: Colors.black,
                        ),
                        onPressed: _saveBasic,
                        child: const Text('保存设置'),
                      ),
                    ),
                  ],
                ),
        ),
        const SizedBox(height: 16),
        // v1.4.2：路由策略（路由策略排序键——≤3 个排序键，
        // 顺序即优先级；冷却分类 429/401/403/5xx 见 Key 卡错误详情）
        const _SectionTitle('路由策略', '候选 Key 排序规则（≤3 个，顺序即优先级）'),
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _sorts.isEmpty
                    ? '当前：轮换优先（跳过冷却，默认行为）'
                    : '当前：${_sorts.map((s) => _sortKeyOptions.firstWhere((o) => o.$1 == s, orElse: () => (s, s)).$2).join(' → ')}',
                style: TextStyle(fontSize: 12, color: AgC.textPrimary),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (k, label) in _sortKeyOptions)
                    GestureDetector(
                      onTap: () => _toggleSortKey(k),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 7),
                        decoration: BoxDecoration(
                          color: _sorts.contains(k)
                              ? AgC.pink
                              : AppC.sheet2,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                              color: _sorts.contains(k)
                                  ? AgC.pink
                                  : AgC.border),
                        ),
                        child: Text(
                          _sorts.contains(k)
                              ? '${_sorts.indexOf(k) + 1}. $label'
                              : label,
                          style: TextStyle(
                              fontSize: 12,
                              color: _sorts.contains(k)
                                  ? Colors.black
                                  : AgC.textSecondary),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Text('A 成功率 · B/C rpm/tpm 余量 · D 首字延迟 · K 综合可用度；'
                  '冷却自动分类：429 按 Retry-After、401/403/配额耗尽隔离 30 分钟、'
                  '5xx/网络错误 5 秒。',
                  style: TextStyle(
                      fontSize: 11, color: AgC.textTertiary, height: 1.5)),
            ],
          ),
        ),
        const SizedBox(height: 16),
        // v1.4.4：模型组（组名 → 成员轮换；/v1/messages 与 chat/completions 均支持）
        const _SectionTitle('模型组', '把多个模型映射为一个入口名，组内轮换分散负载'),
        _Card(
          child: _loading
              ? const SizedBox.shrink()
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_groups.isEmpty)
                      Text('暂无模型组。请求不存在的 model id 时会报错；'
                          '建组后客户端请求组名即可。',
                          style: TextStyle(
                              fontSize: 12,
                              color: AgC.textTertiary, height: 1.5))
                    else
                      for (final e in _groups.entries)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(e.key,
                                        style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                            color: AgC.textPrimary)),
                                    const SizedBox(height: 2),
                                    Text(
                                        ((e.value as List? ?? const [])
                                                .join('、')),
                                        style: TextStyle(
                                            fontSize: 11,
                                            color: AgC.textTertiary)),
                                  ],
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                icon: Icon(Icons.edit_outlined,
                                    size: 18,
                                    color: AgC.textSecondary),
                                onPressed: () => _editGroup(e.key),
                              ),
                            ],
                          ),
                        ),
                    const SizedBox(height: 6),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AgC.pink,
                        side: BorderSide(color: AgC.pink),
                      ),
                      onPressed: () => _editGroup(),
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('新建模型组'),
                    ),
                  ],
                ),
        ),
        const SizedBox(height: 16),
        // v1.4.4：对外 API 提示（/v1 网关已上线）
        const _SectionTitle('对外 API', '局域网设备经本机 Key 池访问上游'),
        _Card(
          child: Text(
            'POST /v1/chat/completions（OpenAI 兼容）\n'
            'POST /v1/messages（Anthropic 协议，自动互译）\n'
            'GET  /v1/models（模型目录，含模型组）\n'
            '鉴权：请求头 x-agn-token（见下方"本地鉴权"）',
            style: TextStyle(
                fontSize: 12,
                color: AgC.textSecondary,
                height: 1.7,
                fontFamily: 'monospace'),
          ),
        ),
        const SizedBox(height: 16),
        const _SectionTitle('本地鉴权', 'x-agn-token 中间件'),
        _Card(
          child: _loading
              ? const SizedBox.shrink()
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        SizedBox(
                          height: 24,
                          width: 40,
                          child: Checkbox(
                            value: authOn,
                            activeColor: AgC.pink,
                            onChanged: (v) => _saveAuth(v ?? false),
                          ),
                        ),
                        Expanded(
                          child: Text(
                              authOn
                                  ? '已开启：所有 /api/* 请求需带 x-agn-token 头'
                                  : '已关闭：回环服务不校验请求来源',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: AgC.textSecondary)),
                        ),
                      ],
                    ),
                    if (authOn) ...[
                      const SizedBox(height: 8),
                      TextField(
                        controller: _authTokenCtrl,
                        style: TextStyle(
                            fontSize: 12, color: AgC.textPrimary),
                        decoration: InputDecoration(
                          labelText: '鉴权 Token',
                          labelStyle: TextStyle(
                              fontSize: 12, color: AgC.textTertiary),
                          isDense: true,
                          filled: true,
                          fillColor: AgC.raised,
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide:
                                BorderSide(color: AgC.border),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AgC.pink,
                            side: BorderSide(color: AgC.pink),
                          ),
                          onPressed: () => _saveAuth(true),
                          child: const Text('保存 Token'),
                        ),
                      ),
                    ],
                  ],
                ),
        ),
        const SizedBox(height: 16),
        const _SectionTitle('服务信息', '内嵌服务固定参数'),
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _kv('监听地址', '127.0.0.1（仅本机回环）'),
              _kv('API / WebUI 端口', '11828（启动时固定，不可配置）'),
              _kv('WebSocket', 'ws://127.0.0.1:11828/ws'),
              _kv('路由模式', '${_gw?['route_mode'] ?? 'main'}'),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const _SectionTitle('配置文件', 'gateway.json'),
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _btn('导出配置', _exportConfig),
                  _btn('导入配置', () => _importConfig()),
                  _btn('导入网关配置', () => _importConfig(legacy: true)),
                ],
              ),
              const SizedBox(height: 10),
              Text('导出为 JSON 文件（含提供商/Key/模型/网关参数）',
                  style: TextStyle(
                      fontSize: 11, color: AgC.textTertiary)),
              Text('导入即时热生效；自动识别 AGN 与旧版 gateway.json 原格式',
                  style: TextStyle(
                      fontSize: 11, color: AgC.textTertiary)),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const _SectionTitle('回收站'),
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('已回收 $recycled 把无效 Key',
                  style: TextStyle(
                      fontSize: 13, color: AgC.textPrimary)),
              const SizedBox(height: 4),
              Text('回收的 Key 不参与路由；在 API Key 板可再次回收无效 Key。',
                  style: TextStyle(
                      fontSize: 11, color: AgC.textTertiary)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _field(String label, TextEditingController ctrl, {String? hint}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(
                  fontSize: 11, color: AgC.textTertiary)),
          const SizedBox(height: 4),
          TextField(
            controller: ctrl,
            keyboardType: TextInputType.number,
            style: TextStyle(
                fontSize: 13, color: AgC.textPrimary),
            decoration: InputDecoration(
              hintText: hint,
              hintStyle: TextStyle(
                  fontSize: 10, color: AgC.textTertiary),
              isDense: true,
              filled: true,
              fillColor: AgC.raised,
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: AgC.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: AgC.pink),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _btn(String label, VoidCallback onPressed) {
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        foregroundColor: AgC.textSecondary,
        side: BorderSide(color: AgC.border),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        textStyle: const TextStyle(fontSize: 12),
      ),
      onPressed: onPressed,
      child: Text(label),
    );
  }

  Widget _kv(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Text(label,
              style: TextStyle(
                  fontSize: 11, color: AgC.textTertiary)),
          const Spacer(),
          Text(value,
              style: TextStyle(
                  fontSize: 13, color: AgC.textPrimary)),
        ],
      ),
    );
  }
}
