/// v4 需求清单 13-F（第 109 批）：Patch 管理页。
///
/// - 入口：设置 → 其他 → Patch（[SettingsScreen] 内的 tile）；
/// - 列表：已导入包（id / 名称 / 版本 / 步骤数 / 激活态徽标）；
/// - 右上角加号：导入外部包（file_picker 选 .zip → base64 → 后端 import）；
/// - 点包：底部菜单「激活（3 秒确认）/ 删除」；
/// - 3 秒确认：倒计时按钮 3→2→1 期间禁用（文案：该包可修改 AGN 任意
///   功能，权限极高）；倒计时结束后才能点确认。
///
/// 边界如实声明：当前无可用包、无公开渠道（不进插件市场不提供获取途径）。
/// 空列表即真实空态，不内置任何示例包。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../services/agn_api.dart';
import '../services/agn_theme.dart';
import '../services/brand.dart';
import '../services/patch_ui.dart';
import '../widgets/top_toast.dart';

class PatchManageScreen extends StatefulWidget {
  const PatchManageScreen({super.key, required this.api});
  final AgnApi api;
  @override
  State<PatchManageScreen> createState() => _PatchManageScreenState();
}

class _PatchManageScreenState extends State<PatchManageScreen> {
  late final PatchApi _patch = PatchApi(widget.api);
  List<PatchPkgView> _items = const [];
  Map<String, dynamic>? _state;
  bool _loading = true;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await _patch.list();
      if (!mounted) return;
      setState(() {
        _items = r.patches;
        _state = r.state;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  /// 右上角加号：选 zip → base64 → 后端导入。
  Future<void> _importPackage() async {
    try {
      final f = await FilePicker.pickFile(
          type: FileType.custom, allowedExtensions: ['zip']);
      if (f == null || !mounted) return;
      final path = f.path;
      if (path == null) {
        if (mounted) TopToast.show(context, tr('无法读取所选文件'));
        return;
      }
      setState(() => _busy = true);
      final bytes = await File(path).readAsBytes();
      final pkg = await _patch.import(base64Encode(bytes));
      if (!mounted) return;
      setState(() => _busy = false);
      TopToast.show(
          context, trParams('已导入「{p0}」{p1} 个步骤', {'p0': pkg.name, 'p1': pkg.stepCount}));
      _reload();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      // 如实展示后端校验错误（manifest 缺字段 / zip 结构错等）
      TopToast.show(context, trParams('导入失败：{p0}', {'p0': e}), error: true);
    }
  }

  /// 点包 → 底部菜单。
  Future<void> _openPackage(PatchPkgView pkg) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppC.sheet,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            dense: true,
            title: Text(pkg.name,
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            subtitle: Text(
                trParams('{p0} · {p1} 个步骤 · {p2}', {
                  'p0': pkg.id,
                  'p1': pkg.stepCount,
                  'p2': pkg.version,
                }),
                style: TextStyle(fontSize: 11, color: AppC.fg3)),
          ),
          const Divider(height: 1),
          ListTile(
            dense: true,
            leading: Icon(Icons.play_arrow_outlined,
                size: 20, color: Brand.primary),
            title: Text(tr('激活'), style: const TextStyle(fontSize: 14)),
            subtitle: Text(tr('启用后下次重启进入 patch 模式执行'),
                style: TextStyle(fontSize: 11, color: AppC.fg3)),
            onTap: () => Navigator.pop(ctx, 'activate'),
          ),
          ListTile(
            dense: true,
            leading: const Icon(Icons.delete_outline,
                size: 20, color: Colors.redAccent),
            title: Text(tr('删除'),
                style: const TextStyle(fontSize: 14, color: Colors.redAccent)),
            onTap: () => Navigator.pop(ctx, 'delete'),
          ),
        ]),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'activate') {
      await _confirmActivate(pkg);
    } else if (action == 'delete') {
      await _deletePackage(pkg);
    }
  }

  /// 3 秒确认对话框：倒计时期间确认按钮禁用，不可跳过。
  Future<void> _confirmActivate(PatchPkgView pkg) async {
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _PatchActivateConfirmDialog(pkgName: pkg.name),
    );
    if (ok != true || !mounted) return;
    try {
      await _patch.activate(pkg.id);
      if (!mounted) return;
      TopToast.show(context, tr('已激活，下次启动将进入 patch 模式'));
      _reload();
    } catch (e) {
      if (!mounted) return;
      TopToast.show(context, trParams('激活失败：{p0}', {'p0': e}), error: true);
    }
  }

  Future<void> _deletePackage(PatchPkgView pkg) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(trParams('删除「{p0}」？', {'p0': pkg.name}),
            style: const TextStyle(fontSize: 15)),
        content: Text(tr('包文件将被删除，激活态一并清除，不可恢复。'),
            style: TextStyle(fontSize: 12, color: AppC.fg2)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'), style: TextStyle(color: AppC.fg3))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('删除'),
                  style: const TextStyle(color: Colors.redAccent))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await _patch.delete(pkg.id);
      if (!mounted) return;
      TopToast.show(context, tr('已删除'));
      _reload();
    } catch (e) {
      if (!mounted) return;
      TopToast.show(context, trParams('删除失败：{p0}', {'p0': e}), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        elevation: 0,
        title: Text(tr('Patch'), style: const TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            tooltip: tr('导入外部包'),
            icon: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.add),
            onPressed: _busy ? null : _importPackage,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _reload,
        child: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(
          child: SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2)));
    }
    if (_error != null) {
      return ListView(children: [
        Padding(
          padding: const EdgeInsets.all(20),
          child: Column(children: [
            Icon(Icons.error_outline, size: 32, color: AppC.err),
            const SizedBox(height: 10),
            Text(trParams('加载失败：{p0}', {'p0': _error}),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppC.err)),
            const SizedBox(height: 10),
            TextButton(onPressed: _reload, child: Text(tr('重试'))),
          ]),
        ),
      ]);
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: Colors.redAccent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.redAccent.withValues(alpha: 0.35)),
          ),
          child: Row(children: [
            const Icon(Icons.warning_amber_rounded,
                size: 16, color: Colors.redAccent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                tr('Patch 包可修改 AGN 任意功能，权限极高。请只导入你完全信任的来源。'),
                style: const TextStyle(fontSize: 11.5, height: 1.5),
              ),
            ),
          ]),
        ),
        if (hasPendingPatch(_state)) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: Brand.primary.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(children: [
              Icon(Icons.restore, size: 16, color: Brand.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isResumingPatch(_state)
                      ? tr('有未完成的 Patch：上次未完成，下次启动继续执行')
                      : tr('有已激活的 Patch：下次启动将进入 patch 模式执行'),
                  style: TextStyle(fontSize: 11.5, color: Brand.primary),
                ),
              ),
            ]),
          ),
        ],
        const SizedBox(height: 12),
        if (_items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Column(children: [
              Icon(Icons.healing_outlined, size: 40, color: AppC.fg3),
              const SizedBox(height: 12),
              Text(tr('暂无 Patch 包'),
                  style: TextStyle(fontSize: 13, color: AppC.fg2)),
              const SizedBox(height: 6),
              // 边界如实声明：不提供获取途径
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  tr('AGN 不提供 Patch 包的获取渠道，也不进入插件市场。若你已从可信来源获得 .zip 包，可点右上角加号导入。'),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11, height: 1.6, color: AppC.fg3),
                ),
              ),
            ]),
          )
        else
          ..._items.map((p) {
            final activated = _state != null &&
                (_state!['id'] ?? '').toString() == p.id &&
                const ['pending', 'running', 'done']
                    .contains((_state!['status'] ?? '').toString());
            return Card(
              color: AppC.card,
              elevation: 0,
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                dense: true,
                leading: Icon(Icons.healing,
                    size: 22,
                    color: activated ? Brand.primary : AppC.fg3),
                title: Row(children: [
                  Flexible(
                      child: Text(p.name,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w600))),
                  const SizedBox(width: 6),
                  Text(p.version,
                      style: TextStyle(fontSize: 10.5, color: AppC.fg3)),
                  if (activated) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        color: Brand.primary.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(tr('已激活'),
                          style:
                              TextStyle(fontSize: 10, color: Brand.primary)),
                    ),
                  ],
                ]),
                subtitle: Text(
                  p.description.isEmpty
                      ? trParams('{p0} · {p1} 个步骤',
                          {'p0': p.id, 'p1': p.stepCount})
                      : trParams('{p0} · {p1} 个步骤 · {p2}', {
                          'p0': p.id,
                          'p1': p.stepCount,
                          'p2': p.description,
                        }),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: AppC.fg3),
                ),
                trailing: Icon(Icons.chevron_right, size: 18, color: AppC.fg3),
                onTap: () => _openPackage(p),
              ),
            );
          }),
      ],
    );
  }
}

/// 3 秒确认对话框（倒计时不可跳过）。
class _PatchActivateConfirmDialog extends StatefulWidget {
  const _PatchActivateConfirmDialog({required this.pkgName});
  final String pkgName;
  @override
  State<_PatchActivateConfirmDialog> createState() =>
      _PatchActivateConfirmDialogState();
}

class _PatchActivateConfirmDialogState
    extends State<_PatchActivateConfirmDialog> {
  PatchCountdown _cd = const PatchCountdown.start();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      final next = _cd.tick();
      if (!mounted) return;
      setState(() => _cd = next);
      if (next.canConfirm) t.cancel();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppC.card,
      title: Row(children: [
        const Icon(Icons.warning_amber_rounded,
            size: 20, color: Colors.redAccent),
        const SizedBox(width: 6),
        Expanded(
          child: Text(trParams('启用「{p0}」？', {'p0': widget.pkgName}),
              style: const TextStyle(fontSize: 15)),
        ),
      ]),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tr('该包可修改 AGN 任意功能，权限极高。'),
              style: const TextStyle(
                  fontSize: 13,
                  height: 1.6,
                  fontWeight: FontWeight.w600,
                  color: Colors.redAccent)),
          const SizedBox(height: 8),
          Text(
              tr('启用后，下次重启应用将进入 patch 模式，按包内设定逐步执行。执行过程可中断，下次启动会从断点继续直到完成。'),
              style: TextStyle(fontSize: 11.5, height: 1.6, color: AppC.fg2)),
        ],
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消'), style: TextStyle(color: AppC.fg3))),
        // 倒计时期间禁用（不可跳过）
        TextButton(
          onPressed: _cd.canConfirm ? () => Navigator.pop(context, true) : null,
          child: Text(
            _cd.canConfirm
                ? tr('确认启用')
                : trParams('请稍候 {p0}', {'p0': _cd.remaining}),
            style: TextStyle(
                color: _cd.canConfirm ? Colors.redAccent : AppC.fg3,
                fontWeight: _cd.canConfirm ? FontWeight.w600 : null),
          ),
        ),
      ],
    );
  }
}