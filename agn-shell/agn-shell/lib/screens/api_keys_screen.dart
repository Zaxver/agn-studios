/// API Key 管理页 — 抄网关API Key 板。
///
/// 保留原版信息结构：
/// - 标题 + 「全局状态总览 · 跨所有提供商一张表 · 已回收 N 把」
/// - 添加卡：提供商下拉 + 多行 Key 输入（每行一个，可带名字）+ 添加
/// - 「移动所有无效Key至回收站」
/// - 过滤 chips：全部 / 可用 / 冷却中 / 异常
/// - Key 卡片（原版窄屏 table.cards 堆叠形态）：
///   名字 / Key(掩码) / 提供商 / 智能冷却时长 / 状态 / RPM / TPM /
///   利用率 / avg_TFTT / token 余额 / 账单 / 请求数 / 最近错误
/// - 行操作：显示 / 复制 / 编辑 / 删除
/// - 底部按钮：添加 Key / 回收无效 Key
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/agn_models.dart';
import '../services/agn_api.dart';
import 'gateway_screen.dart';
import '../services/agn_theme.dart';
import '../services/brand.dart';
import '../widgets/top_toast.dart';
import '../l10n/app_strings.dart';
import '../widgets/qr_scan_sheet.dart' show showQrScanSheet;

/// v1.4.20：是否仍需周期性重取 Key 状态。
/// 只要存在任一非 available 的 Key（cooling / invalid）或 IP 限流，就继续
/// 轮询；后端 GET /api/keys 会懒恢复到期状态，任意单个 Key 到期都会自动
/// 变「可用」。全部恢复后停止轮询，避免常驻空请求。
/// 抽成纯函数便于回归测试：旧实现要求「所有 Key 的 coolLeft 同时归零」才
/// 重取，多个 Key 到期时间错开时两个半条件互斥、几乎永不触发（本轮 bug）。
bool needsKeyStatusPoll(List<ApiKeyInfo> keys, int ipLeft) =>
    keys.any((k) => k.status != 'available') || ipLeft > 0;

/// API Key 板内容体（无 Scaffold，可嵌入网关控制台的 API Key tab）。
class ApiKeysBoard extends StatefulWidget {
  final AgnApi api;
  const ApiKeysBoard({super.key, required this.api});

  @override
  State<ApiKeysBoard> createState() => ApiKeysBoardState();
}

class ApiKeysBoardState extends State<ApiKeysBoard> {
  // —— 网关暗色 tokens（共享定义见 agn_theme.dart）——
  // v1.4.9：改为 getter——此前是 static 字段一次性快照（类首次加载时求值），
  // 设置页切换主题色后 _pink 固定旧色，表现为"API Keys 页按钮固定粉色"。
  static Color get _card => AgC.card;
  static Color get _raised => AgC.raised;
  static Color get _border => AgC.border;
  static Color get _textPrimary => AgC.textPrimary;
  static Color get _textSecondary => AgC.textSecondary;
  static Color get _textTertiary => AgC.textTertiary;
  static Color get _pink => AgC.pink;
  static Color get _pinkHover => AgC.pinkHover;
  static Color get _okText => AgC.okText;
  static Color get _warnBg => AgC.warnBg;
  static Color get _warnText => AgC.warnText;
  static Color get _errText => AgC.errText;

  List<ApiKeyInfo> _keys = [];
  String _filter = 'all'; // all / ok / cool / off
  final Set<String> _revealed = {}; // 已显示明文的 Key
  int _ipLeft = 0; // IP 限流全局剩余秒数（0=未限流）
  Timer? _tick; // 冷却倒计时秒表
  int _tickCount = 0; // v1.4.20：自动重取轮询计数
  bool _syncing = false; // v1.4.20：防并发重入

  @override
  void initState() {
    super.initState();
    reload();
    // 每秒：刷新冷却剩余秒数；只要还有非可用 Key 或 IP 限流，就周期性
    // 主动重取（后端 GET /api/keys 会懒恢复到期冷却/隔离），任意单个 Key
    // 到期都会在 ≤2s 内自动变「可用」。
    // v1.4.20 修复：旧条件是 `hadCooling && every(coolLeft<=0)`——多个 Key
    // 到期时间错开时两个半条件互斥，实际几乎永不触发；且 status 字段不随
    // 本地倒计时归零更新，导致「倒计时完只是时间消失、状态仍冷却中」，
    // 必须重进页面（initState → reload）才恢复。
    _tick = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted) return;
      _tickCount++;
      final needsPoll = needsKeyStatusPoll(_keys, _ipLeft);
      final ipWas = _ipLeft;
      if (ipWas > 0) _ipLeft = (_ipLeft - 1).clamp(0, 1 << 31);
      // 有倒计时/限流就逐帧刷新秒数显示（纯本地计算，无网络开销）
      if (needsPoll) setState(() {});
      if (needsPoll && _tickCount % 2 == 0) await _autoReload();
      if (ipWas == 1) await _reloadIp();
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _reloadIp() async {
    await widget.api.getGatewaySettings();
    if (!mounted) return;
    setState(() => _ipLeft = widget.api.ipLimitedLeft);
  }

  /// v1.4.14：重取 Key 池（网关页切 tab / 外部改动后调用，公开入口）
  /// v1.4.20：统一走 [_autoReload]，防并发、可 await（自动轮询使用）。
  void reload() {
    _autoReload();
  }

  Future<void> _autoReload() async {
    if (_syncing) return;
    _syncing = true;
    try {
      // 远程/内嵌后端：重新同步服务端 Key 池后再渲染；本地模式取本地镜像
      if (widget.api.useRemote) await widget.api.syncRemoteKeys();
      if (mounted) setState(() => _keys = widget.api.apiKeys);
      await _reloadIp();
    } finally {
      _syncing = false;
    }
  }

  List<ApiKeyInfo> get _filtered {
    switch (_filter) {
      case 'ok':
        return _keys.where((k) => k.valid && !k.cooling).toList();
      case 'cool':
        return _keys.where((k) => k.cooling).toList();
      case 'off':
        return _keys.where((k) => !k.valid).toList();
      default:
        return _keys;
    }
  }

  int get _invalidCount => _keys.where((k) => !k.valid).length;

  void _toast(String msg) => TopToast.show(context, msg);

  /// v1.4.17：一键解除全部冷却/隔离
  Future<void> _clearAllCooldown() async {
    final n = await widget.api.clearAllCooldowns();
    reload(); // void：刷新列表
    _toast(n > 0
        ? trParams('已解除 {p0} 把 Key 的冷却', {'p0': n})
        : tr('没有冷却中的 Key'));
  }

  /// 添加 Key（对话框：提供商下拉 + 多行输入，每行一个可带名字）
  Future<void> _addKeys() async {
    await showDialog(
      context: context,
      builder: (ctx) => _AddKeysDialog(
        api: widget.api,
        onAdded: (n) {
          reload();
          _toast(trParams('已添加 {p0} 个 Key', {'p0': n}));
        },
      ),
    );
  }

  Future<void> _recycle() async {
    final n = await widget.api.recycleInvalidKeys();
    reload();
    _toast(n > 0 ? trParams('已回收 {p0} 把', {'p0': n}) : tr('没有无效 Key'));
  }

  Future<void> _delete(ApiKeyInfo k) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _raised,
        title: Text(tr('删除该 Key？'), style: TextStyle(fontSize: 15)),
        content: Text(k.displayName, style: TextStyle(color: _textSecondary)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('取消'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('删除'), style: TextStyle(color: _errText)),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.api.deleteApiKey(k.kid);
      reload();
      _toast(tr('已删除'));
    }
  }

  Future<void> _edit(ApiKeyInfo k) async {
    final nameCtrl = TextEditingController(text: k.dname);
    final keyCtrl = TextEditingController(text: k.realKey);
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _raised,
        title: Text(tr('编辑 Key 信息'), style: TextStyle(fontSize: 15)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              style: TextStyle(color: _textPrimary, fontSize: 13),
              decoration: InputDecoration(
                labelText: tr('名字'),
                labelStyle: TextStyle(color: _textTertiary, fontSize: 12),
                hintText: tr('留空 = 显示掩码 Key'),
                hintStyle: TextStyle(color: _textTertiary, fontSize: 11),
                enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: _border)),
              ),
            ),
            TextField(
              controller: keyCtrl,
              style: TextStyle(color: _textPrimary, fontSize: 13),
              decoration: InputDecoration(
                labelText: 'Key',
                labelStyle: TextStyle(color: _textTertiary, fontSize: 12),
                enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: _border)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('取消'))),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await widget.api.updateApiKey(k.kid,
                  dname: nameCtrl.text.trim(), realKey: keyCtrl.text.trim());
              reload();
              _toast(tr('已保存'));
            },
            child: Text(tr('保存'), style: TextStyle(color: _pink)),
          ),
        ],
      ),
    );
  }

  void _copy(ApiKeyInfo k) {
    Clipboard.setData(ClipboardData(text: k.realKey));
    _toast(tr('已复制'));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              children: [
                // —— IP 限流横幅（网关自动检测：同源 Key 连续 429）——
                if (_ipLeft > 0)
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _warnBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                          color: _warnText.withOpacity(0.5), width: 0.8),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.public_off_outlined,
                                size: 16, color: _warnText),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(trParams('检测到按 IP 限流：同类 Key 已全部同步冷却，剩余 {p0}s 后自动恢复', {'p0': _ipLeft}),
                                style: TextStyle(
                                    fontSize: 11.5, color: _warnText),
                              ),
                            ),
                          ],
                        ),
                        // v1.4.1：被限流提供商明细（名称 + 各自剩余秒，实时递减）
                        for (final e in widget.api.ipLimited.entries)
                          Padding(
                            padding: const EdgeInsets.only(left: 24, top: 2),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text('· ${e.key}',
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: _warnText
                                              .withOpacity(0.85))),
                                ),
                                Text(
                                  trParams('剩余 {p0}s', {'p0': ((e.value - DateTime.now().millisecondsSinceEpoch) ~/ 1000).clamp(0, 1 << 31)}),
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: _warnText
                                          .withOpacity(0.85)),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                // —— 过滤 chips ——
                _buildChips(),
                const SizedBox(height: 12),
                // —— Key 卡片列表（table.cards 堆叠形态）——
                if (_filtered.isEmpty)
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 40),
                    child: Center(
                      child: Text(tr('无'), style: TextStyle(color: _textTertiary, fontSize: 13)),
                    ),
                  )
                else
                  ..._filtered.map(_buildKeyCard),
              ],
            ),
          ),
          // —— 底部按钮（抄网关：添加 / 回收）——
          _buildBottomBar(),
      ],
    );
  }

  Widget _buildChips() {
    final chips = <(String, String, int)>[
      ('all', tr('全部'), _keys.length),
      ('ok', tr('可用'), _keys.where((k) => k.valid && !k.cooling).length),
      ('cool', tr('冷却中'), _keys.where((k) => k.cooling).length),
      ('off', tr('异常'), _keys.where((k) => !k.valid).length),
    ];
    return Wrap(
      spacing: 8,
      children: chips.map((c) {
        final active = _filter == c.$1;
        return GestureDetector(
          onTap: () => setState(() => _filter = c.$1),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: active
                  ? AgnTheme.accent.withOpacity(0.15)
                  : _raised,
              borderRadius: BorderRadius.circular(50),
              border: Border.all(
                color: active ? AgnTheme.accent : _border,
              ),
            ),
            child: Text('${c.$2} ${c.$3}',
                style: TextStyle(
                    fontSize: 12,
                    color: active ? _pinkHover : _textSecondary)),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildKeyCard(ApiKeyInfo k) {
    // v1.4.13：状态只用**框轮廓颜色**表达，不再把整个卡片填充成状态色
    // （验收反馈：整框黄/红太刺眼，应参考状态色描边）
    final (Color borderColor, Color statusText, String statusLabel) =
        switch (k.status) {
      'cooling' => (
        _warnText,
        _warnText,
        k.coolLeft > 0 ? trParams('冷却中 · 剩余 {p0}s', {'p0': k.coolLeft}) : tr('冷却中')
      ),
      'invalid' => (_errText, _errText, tr('异常')),
      _ => (_okText, _okText, tr('可用')),
    };
    // 标题：提供商/key名字（无名字显示 key 后四位）
    final title = k.dname.isNotEmpty
        ? '${k.prov}/${k.dname}'
        : '${k.prov}/${k.realKey.length >= 4 ? k.realKey.substring(k.realKey.length - 4) : k.realKey}';
    final showKey = _revealed.contains(k.kid);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor.withOpacity(0.75), width: 1.3),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 第 1 行：提供商/key名字 + 状态
          Row(
            children: [
              Expanded(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _textPrimary)),
              ),
              if (k.status != 'available')
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: statusText.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(50),
                    border: Border.all(color: statusText.withOpacity(0.5)),
                  ),
                  child: Text(statusLabel,
                      style: TextStyle(
                          fontSize: 10,
                          color: statusText,
                          fontWeight: FontWeight.w600)),
                ),
              // v1.4.2：手动解除冷却/隔离（冷却与异常态可用）
              if (k.status != 'available')
                GestureDetector(
                  onTap: () async {
                    await widget.api.releaseKeyCooldown(k.kid);
                    await widget.api.syncRemoteKeys();
                    if (mounted) setState(() => _keys = widget.api.apiKeys);
                    if (mounted) {
                      TopToast.show(context, trParams('已解除 {p0} 的冷却', {'p0': k.kid}));
                    }
                  },
                  child: Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(tr('解除冷却'),
                        style: TextStyle(
                            fontSize: 10,
                            color: Brand.primary,
                            decoration: TextDecoration.underline)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          // 第 2 行：Key 掩码/明文（点「显示」切换）+ 最近错误
          Row(
            children: [
              Expanded(
                child: Text(
                  showKey ? k.realKey : k.masked,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11.5,
                      color: k.lastErr.isNotEmpty && !showKey
                          ? _errText
                          : _textTertiary,
                      fontFamily: 'monospace'),
                ),
              ),
              GestureDetector(
                onTap: () => setState(() {
                  if (!_revealed.add(k.kid)) _revealed.remove(k.kid);
                }),
                child: Text(showKey ? tr('隐藏') : tr('显示'),
                    style: TextStyle(fontSize: 10, color: _pink)),
              ),
            ],
          ),
          if (k.lastErr.isNotEmpty) ...[
            const SizedBox(height: 2),
            // v1.4.0：失败消息完整显示（不截断、可全选复制）
            SelectableText(k.lastErr,
                style: TextStyle(fontSize: 10.5, color: _errText)),
          ],
          const SizedBox(height: 4),
          // v1.4.10：移除常驻统计行（RPM/TPM/利用率/avg_TFTT/token 余额/
          // 账单余额/请求数）——卡片平时只保留 Key 与操作，出错时显示
          // 上方 lastErr 完整错误信息。
          // 第 4 行：编辑 / 删除 / 复制
          Row(
            children: [
              _smallBtn(tr('编辑'), () => _edit(k)),
              const SizedBox(width: 8),
              _smallBtn(tr('删除'), () => _delete(k),
                  color: _errText, borderColor: _errText.withOpacity(0.6)),
              const Spacer(),
              _smallBtn(tr('复制'), () => _copy(k)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _smallBtn(String label, VoidCallback onTap,
      {Color? color, Color? borderColor}) {
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: color ?? _textSecondary,
        side: BorderSide(color: borderColor ?? _border),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        minimumSize: const Size(0, 30),
        textStyle: const TextStyle(fontSize: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      child: Text(label),
    );
  }

  Widget _buildBottomBar() {
    return Container(
      padding: EdgeInsets.fromLTRB(
          16, 10, 16, 10 + MediaQuery.of(context).padding.bottom),
      decoration: BoxDecoration(
        color: _card,
        border: Border(top: BorderSide(color: _border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: _pink,
                    foregroundColor: const Color(0xFF1A0D12),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: _addKeys,
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(tr('添加 Key')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _textSecondary,
                    side: BorderSide(color: _border),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: _invalidCount > 0 ? _recycle : null,
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: Text(tr('回收无效 Key')),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // —— Key 池状态比例条（绿=可用 / 黄=冷却 / 红=异常，逻辑同旧圆环）——
          _KeyPoolBar(keys: _keys),
          // v1.4.17：一键解除全部冷却/隔离（有冷却或异常 Key 时显示）
          if (_keys.any((k) => k.cooling || !k.valid))
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _clearAllCooldown,
                icon: const Icon(Icons.bolt, size: 14),
                label: Text(tr('一键解除冷却'),
                    style: const TextStyle(fontSize: 11)),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 28),
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Key 池状态比例条：按各状态占比横向分段着色
class _KeyPoolBar extends StatelessWidget {
  final List<ApiKeyInfo> keys;
  const _KeyPoolBar({required this.keys});

  @override
  Widget build(BuildContext context) {
    final total = keys.length;
    final ok = keys.where((k) => k.valid && !k.cooling).length;
    final cool = keys.where((k) => k.cooling).length;
    final off = keys.where((k) => !k.valid).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: SizedBox(
            height: 5,
            child: Row(
              children: [
                if (ok > 0)
                  Expanded(flex: ok, child: Container(color: AgC.okText)),
                if (cool > 0)
                  Expanded(flex: cool, child: Container(color: AgC.warnText)),
                if (off > 0)
                  Expanded(flex: off, child: Container(color: AgC.errText)),
                if (total == 0)
                  Expanded(child: Container(color: AgC.border)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          trParams('Key 池：可用 {p0} · 冷却 {p1} · 异常 {p2}（共 {p3}）', {'p0': ok, 'p1': cool, 'p2': off, 'p3': total}),
          style: TextStyle(fontSize: 10, color: AgC.textTertiary),
        ),
      ],
    );
  }
}

/// 添加 Key 对话框（原顶部添加卡的功能，合并进左下角「添加 Key」按钮）
class _AddKeysDialog extends StatefulWidget {
  final AgnApi api;
  final ValueChanged<int> onAdded;
  const _AddKeysDialog({required this.api, required this.onAdded});

  @override
  State<_AddKeysDialog> createState() => _AddKeysDialogState();
}

class _AddKeysDialogState extends State<_AddKeysDialog> {
  String _prov = '';
  final _inputCtrl = TextEditingController();
  @override
  void dispose() {
    _inputCtrl.dispose();
    super.dispose();
  }
  List<String> get _provOptions {
    final names = widget.api.providers
        .map((p) => p['name'] as String)
        .where((n) => n.isNotEmpty)
        .toSet()
        .toList();
    return names;
  }
  @override
  Widget build(BuildContext context) {
    final options = _provOptions;
    // 没有提供商时：提示先添加提供商，不显示 Key 输入区
    if (options.isEmpty) {
      return AlertDialog(
        backgroundColor: AgC.raised,
        title: Text(tr('添加 Key'), style: TextStyle(fontSize: 15)),
        content: Text(
          tr('请先添加至少一个提供商，再添加 API Key。'),
          style: TextStyle(color: AgC.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('知道了')),
          ),
        ],
      );
    }
    if (_prov.isEmpty || !options.contains(_prov)) _prov = options.first;
    return AlertDialog(
      backgroundColor: AgC.raised,
      title: Text(tr('添加 Key'), style: TextStyle(fontSize: 15)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 提供商下拉（动态：来自提供商目录）
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: AgC.card,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AgC.border),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: _prov,
                isExpanded: true,
                dropdownColor: AgC.raised,
                borderRadius: BorderRadius.circular(8),
                style: TextStyle(color: AgC.textPrimary, fontSize: 13),
                items: options
                    .map((p) => DropdownMenuItem(value: p, child: Text(p)))
                    .toList(),
                onChanged: (v) => setState(() => _prov = v ?? _prov),
              ),
            ),
          ),
          const SizedBox(height: 10),
          // Key 多行输入
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: AgC.card,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AgC.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _inputCtrl,
                  autofocus: true,
                  maxLines: 3,
                  style: TextStyle(
                      color: AgC.textPrimary, fontSize: 13, fontFamily: 'monospace'),
                  decoration: InputDecoration(
                    hintText: tr('粘贴 API Key，多个每行一个；可在 Key 前加名字，空格分隔'),
                    hintStyle: TextStyle(color: AgC.textTertiary, fontSize: 11),
                    border: InputBorder.none,
                  ),
                ),
                // v3 审计不完整#24（第六十八批）：扫码导入（拍照/相册 →
                // MLKit 本地识别 → 自动填入）。
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () async {
                      final values = await showQrScanSheet(context);
                      if (values == null || values.isEmpty) return;
                      setState(() {
                        final cur = _inputCtrl.text;
                        _inputCtrl.text = cur.isEmpty
                            ? values.join('\n')
                            : '$cur\n${values.join('\n')}';
                      });
                    },
                    icon: const Icon(Icons.qr_code_scanner, size: 16),
                    label: Text(tr('扫码导入'), style: const TextStyle(fontSize: 12)),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('取消'))),
        TextButton(
          onPressed: () async {
            final raw = _inputCtrl.text.trim();
            if (raw.isEmpty) return;
            final n = await widget.api.addApiKeys(_prov, raw);
            if (!mounted) return;
            Navigator.pop(context);
            widget.onAdded(n);
          },
          child: Text(tr('添加'), style: TextStyle(color: AgC.pink)),
        ),
      ],
    );
  }
}

/// API Key 独立页（Scaffold 壳）：AppBar + ApiKeysBoard。
/// AppBar 右侧入口 → 网关控制台（统计/提供商/模型/策略/设置）。
class ApiKeysScreen extends StatefulWidget {
  final AgnApi api;
  const ApiKeysScreen({super.key, required this.api});

  @override
  State<ApiKeysScreen> createState() => _ApiKeysScreenState();
}

class _ApiKeysScreenState extends State<ApiKeysScreen> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AgC.bg,
      appBar: AppBar(
        backgroundColor: AgC.bg,
        elevation: 0,
        title: Text('API Key',
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: AgC.textPrimary)),
        iconTheme: IconThemeData(color: AgC.textPrimary),
        actions: [
          IconButton(
            tooltip: tr('网关控制台'),
            icon: const Icon(Icons.dashboard_outlined, size: 20),
            onPressed: () => Navigator.push(context, MaterialPageRoute(
                builder: (_) => GatewayScreen(api: widget.api))),
          ),
        ],
      ),
      body: ApiKeysBoard(api: widget.api),
    );
  }
}
