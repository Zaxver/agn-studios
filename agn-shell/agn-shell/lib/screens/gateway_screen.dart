/// 网关控制台 — 多提供商 Key 池路由控制台。
///
/// - 底部导航：API Key / 提供商 / 设置（IndexedStack 常驻，切 tab 即重取）
/// - 提供商：列表 + 详情（基本信息 / 速率 RPM·TPM）
/// - 设置：基本（冷却/重试/等待）+ 路由策略 + 模型组 + 回收站
///   （v1.4.14：对外 API / 本地鉴权 / 服务信息 / 导入导出按验收移除，
///    余额探测轮询同步下线）
library;

import 'package:flutter/material.dart';
import '../services/agn_api.dart';
import 'api_keys_screen.dart';
import '../services/agn_theme.dart';
import '../widgets/top_toast.dart';
import '../l10n/app_strings.dart';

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
  static final _tabLabels = ['API Key', tr('提供商'), tr('设置')];
  static const _tabIcons = [
    Icons.vpn_key_outlined,
    Icons.layers_outlined,
    Icons.settings_outlined,
  ];
  // v1.4.4：AppBar「+」转发给提供商 tab 的内部新建对话框
  final GlobalKey<_ProvidersTabState> _providersKey =
      GlobalKey<_ProvidersTabState>();
  // v1.4.14：切 tab 即刷新——Key/提供商可能在其他 tab 被增删，
  // IndexedStack 常驻构建不会自己重取，切过去必须显式 reload
  final GlobalKey<ApiKeysBoardState> _apiKeysKey =
      GlobalKey<ApiKeysBoardState>();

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
              tooltip: tr('新建提供商'),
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
          ApiKeysBoard(key: _apiKeysKey, api: widget.api),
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
        onDestinationSelected: (i) {
          setState(() => _tab = i);
          // v1.4.14：切到 API Key / 提供商时重取，另一 tab 的增删立即可见
          if (i == 0) _apiKeysKey.currentState?.reload();
          if (i == 1) _providersKey.currentState?.refresh();
        },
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

  @override
  void initState() {
    super.initState();
    // v1.4.1：IndexedStack 常驻构建（设置 tab 并入后），首帧时远程提供商
    // 可能尚未同步——空列表会锁死在「暂无提供商」。与 ApiKeysBoard 对齐：
    // initState 拉取后刷新。
    refresh();
    // v1.4.14：余额探测与轮询整体下线（禁用余额查询并关闭显示）
  }

  /// 重取提供商（公开入口：切 tab / 外部改动后调用）
  Future<void> refresh() async {
    await widget.api.syncGateway();
    if (mounted) setState(() {});
  }

  /// v1.4.4：AppBar「+」的转发入口
  void openCreateDialog() => _showCreateDialog();

  @override
  void dispose() {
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
    // v5 审计 P0-10：预设下拉——17 家内置预设一键填充名称/URL/协议，
    // 拉取失败/为空时如实不渲染下拉（手填路径零回归）。
    var presets = <Map<String, dynamic>>[];
    try {
      presets = await widget.api.providerPresets();
    } catch (_) {}
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          backgroundColor: AgC.card,
          title: Text(tr('新建提供商'), style: TextStyle(fontSize: 15)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (presets.isNotEmpty) ...[
                Align(
                  alignment: Alignment.centerLeft,
                  child: DropdownButton<String>(
                    value: null,
                    isExpanded: true,
                    hint: Text(tr('从预设选择（可选）'),
                        style: TextStyle(
                            fontSize: 12, color: AgC.textTertiary)),
                    items: [
                      for (final p in presets)
                        DropdownMenuItem(
                          value: (p['name'] ?? '').toString(),
                          child: Text((p['name'] ?? '').toString(),
                              style: const TextStyle(fontSize: 12)),
                        ),
                    ],
                    onChanged: (v) {
                      final p = presets.firstWhere(
                        (e) => (e['name'] ?? '').toString() == v,
                        orElse: () => const <String, dynamic>{},
                      );
                      if (p.isEmpty) return;
                      setDialog(() {
                        nameCtrl.text = (p['name'] ?? '').toString();
                        urlCtrl.text = (p['base'] ?? 'https://').toString();
                        // 后端预设协议是规范名（openai_chat 等），
                        // 本对话框 proto 仅有 openai/anthropic 两选：
                        // anthropic_messages → anthropic，其余 → openai。
                        final pr = (p['protocol'] ?? '').toString();
                        proto = pr.startsWith('anthropic') ? 'anthropic' : 'openai';
                      });
                    },
                  ),
                ),
                const SizedBox(height: 8),
              ],
              TextField(
                controller: nameCtrl,
                // v1.4.12：不自动弹键盘
                style: TextStyle(
                    fontSize: 13, color: AgC.textPrimary),
                decoration: InputDecoration(
                    labelText: tr('名称'),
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
                child: Text(tr('取消'))),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('创建'),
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
        widget.toast(tr('提供商已创建'));
      } else {
        widget.toast(tr('创建失败（后端未连接）'));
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
          child: Text(tr('还没有提供商'),
              style: TextStyle(
                  fontSize: 15, color: AgC.textSecondary)),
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
            label: Text(tr('新建提供商')),
          ),
        ),
      ]);
    }
    if (_sel >= provs.length) _sel = 0;
    final p = provs[_sel];
    if (_nameCtrl.text.isEmpty) _loadToCtrls(p);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      children: [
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
        _SectionTitle(p['name'] as String, trParams('协议 {p0}', {'p0': p['proto']})),
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('基本信息'),
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AgC.textPrimary)),
              const SizedBox(height: 8),
              _field(tr('名称'), _nameCtrl),
              _field('Base URL', _urlCtrl, mono: true),
              Divider(color: AgC.border, height: 20),
              Text(tr('速率'),
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AgC.textPrimary)),
              const SizedBox(height: 8),
              _field('RPM', _rpmCtrl),
              _field('TPM', _tpmCtrl),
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
                        widget.toast(ok ? tr('提供商已保存') : tr('保存失败（后端未连接）'));
                        setState(() {});
                      },
                      child: Text(tr('保存')),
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
                      widget.toast(ok ? tr('提供商已删除') : tr('删除失败（后端异常）'));
                      if (mounted) setState(() => _sel = 0);
                    },
                    child: Text(tr('删除')),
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

  bool _loading = true;
  final _cooldownCtrl = TextEditingController();
  final _retryCtrl = TextEditingController();
  final _holdCtrl = TextEditingController();
  /// v1.4.2：路由策略排序键（路由策略排序键，≤3 个）
  List<String> _sorts = [];
  /// v1.4.4：模型组（组名 → 成员模型 id 列表；/v1 请求组名时组内轮换）
  Map<String, dynamic> _groups = {};

  static final _sortKeyOptions = [
    ('A', tr('成功率优先')),
    ('B', tr('rpm 余量')),
    ('C', tr('tpm 余量')),
    ('D', tr('首字延迟')),
    ('K', tr('综合可用度')),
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
      _loading = false;
      _cooldownCtrl.text = '${(g['cooldown'] ?? 30) as num}';
      _retryCtrl.text = '${(g['max_retry'] ?? 3) as num}';
      _holdCtrl.text = '${(g['hold'] ?? 0) as num}';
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
    super.dispose();
  }

  Future<void> _saveBasic() async {
    final patch = <String, dynamic>{
      'cooldown': (int.tryParse(_cooldownCtrl.text.trim()) ?? 30).clamp(0, 3600),
      'max_retry': (int.tryParse(_retryCtrl.text.trim()) ?? 3).clamp(1, 10),
      // v1.4.17：hold 语义 -1=不等待直接报错 / 0=一直等到有 Key 恢复 / N=最长 N 秒
      'hold': (int.tryParse(_holdCtrl.text.trim()) ?? 0).clamp(-1, 86400),
    };
    final ok = await widget.api.patchGatewaySettings(patch);
    if (!mounted) return;
    _toast(ok ? tr('网关设置已保存') : tr('保存失败（后端未连接）'));
    if (ok) _load();
  }

  /// v1.4.2：切换路由排序键（≤3 个，顺序即优先级；即时 PATCH 保存）
  Future<void> _toggleSortKey(String key) async {
    final next = List<String>.of(_sorts);
    if (next.contains(key)) {
      next.remove(key);
    } else {
      if (next.length >= 3) {
        _toast(tr('最多选择 3 个排序键'));
        return;
      }
      next.add(key);
    }
    setState(() => _sorts = next);
    final ok = await widget.api
        .patchGatewaySettings({'strategy': {'sort': next}});
    if (!mounted) return;
    _toast(ok ? tr('路由策略已保存') : tr('保存失败（后端未连接）'));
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
          title: Text(existingName == null ? tr('新建模型组') : tr('编辑模型组'),
              style: const TextStyle(fontSize: 15)),
          content: SizedBox(
            width: 340,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: nameCtrl,
                enabled: existingName == null,
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  hintText: tr('组名（作为 /v1 的 model id，如 claude-group）'),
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
                child: Text(tr('成员模型（请求组名时组内轮换 = 负载分散）'),
                    style: TextStyle(
                        fontSize: 11, color: AgC.textTertiary)),
              ),
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: widget.api.models.isEmpty
                    ? Text(tr('模型目录为空——先在提供商 tab 添加模型'),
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
                  child: Text(tr('删除组'), style: TextStyle(color: AppC.err))),
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('取消'))),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('保存'),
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
        _toast(tr('组名与成员都不能为空'));
        return;
      }
      next[name] = selected;
    }
    final saved =
        await widget.api.patchGatewaySettings({'groups': next});
    if (!mounted) return;
    _toast(saved ? tr('模型组已保存') : tr('保存失败（后端未连接）'));
    if (saved) _load();
  }

  @override
  Widget build(BuildContext context) {
    final recycled = widget.api.recycledCount;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        _SectionTitle(tr('基本')),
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
                    _field(tr('Key 失败冷却时间（秒）'), _cooldownCtrl,
                        hint: tr('Key 报错后冷却多久再参与路由')),
                    _field(tr('每请求最大换 Key 重试次数'), _retryCtrl,
                        hint: tr('请求失败时换一把 Key 重试')),
                    _field(tr('全部冷却等待（秒）'), _holdCtrl,
                        hint: tr('无可用 Key 时等待重试：0=一直等到有 Key 恢复；-1=不等待直接报错')),
                    const SizedBox(height: 4),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: AgC.pink,
                          foregroundColor: Colors.black,
                        ),
                        onPressed: _saveBasic,
                        child: Text(tr('保存设置')),
                      ),
                    ),
                  ],
                ),
        ),
        const SizedBox(height: 16),
        // v1.4.2：路由策略（路由策略排序键——≤3 个排序键，
        // 顺序即优先级；冷却分类 429/401/403/5xx 见 Key 卡错误详情）
        _SectionTitle(tr('路由策略')),
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _sorts.isEmpty
                    ? tr('当前：轮换优先（跳过冷却，默认行为）')
                    : trParams('当前：{p0}', {'p0': _sorts.map((s) => _sortKeyOptions.firstWhere((o) => o.$1 == s, orElse: () => (s, s)).$2).join(' → ')}),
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
            ],
          ),
        ),
        const SizedBox(height: 16),
        // v1.4.4：模型组（组名 → 成员轮换；/v1/messages 与 chat/completions 均支持）
        _SectionTitle(tr('模型组')),
        _Card(
          child: _loading
              ? const SizedBox.shrink()
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_groups.isEmpty)
                      Text(tr('暂无模型组'),
                          style: TextStyle(
                              fontSize: 12,
                              color: AgC.textTertiary))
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
                      label: Text(tr('新建模型组')),
                    ),
                  ],
                ),
        ),
        const SizedBox(height: 16),
        _SectionTitle(tr('回收站')),
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(trParams('已回收 {p0} 把无效 Key', {'p0': recycled}),
                  style: TextStyle(
                      fontSize: 13, color: AgC.textPrimary)),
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

}
