/// 全屏输入页 —— 独立路由页（非 Dialog，四周没有可点的遮罩）。
///
/// - 点击四周空白**不会**退出；返回键 / X 号需要**连点两次**（防误触）
/// - 底部工具栏：撤销 / 重做 / 复制 / 粘贴 / 常用语（小浮窗，可新建）
/// - 文本变更实时保存草稿（App 被杀后重启恢复到输入框）
library;

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/agn_api.dart';
import '../services/agn_theme.dart';
import '../services/brand.dart';
import '../widgets/top_toast.dart';
import '../l10n/app_strings.dart';

class FullscreenInputPage extends StatefulWidget {
  final AgnApi api;
  final String initialText;

  /// 退出（X 双击 / 返回键双击 / 完成）时回写文本到主输入框
  final ValueChanged<String> onDone;

  const FullscreenInputPage({
    super.key,
    required this.api,
    required this.initialText,
    required this.onDone,
  });

  @override
  State<FullscreenInputPage> createState() => _FullscreenInputPageState();
}

class _FullscreenInputPageState extends State<FullscreenInputPage> {
  late final TextEditingController _ctrl =
      TextEditingController(text: widget.initialText);
  final _focus = FocusNode();

  // —— 撤销 / 重做 ——
  final List<String> _undoStack = [];
  final List<String> _redoStack = [];
  late String _lastText = widget.initialText;
  static const _historyLimit = 300;

  // —— 双击退出 ——
  bool _confirmExit = false;
  Timer? _confirmTimer;

  // —— 常用语浮窗 ——
  bool _snippetsOpen = false;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_onChanged);
    // 常用语异步加载（文件 IO / 首次播种）
    widget.api.ensureSnippetsLoaded().then((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _confirmTimer?.cancel();
    _ctrl.removeListener(_onChanged);
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged() {
    final t = _ctrl.text;
    if (t == _lastText) return;
    _undoStack.add(_lastText);
    if (_undoStack.length > _historyLimit) _undoStack.removeAt(0);
    _redoStack.clear();
    _lastText = t;
    widget.api.saveDraft(t); // 实时草稿
    setState(() {});
  }

  bool get _canUndo => _undoStack.isNotEmpty;
  bool get _canRedo => _redoStack.isNotEmpty;

  void _applyText(String t) {
    _ctrl.removeListener(_onChanged); // 快照回写不算新输入
    _ctrl.text = t;
    _ctrl.selection = TextSelection.collapsed(offset: t.length);
    _ctrl.addListener(_onChanged);
    _lastText = t;
    widget.api.saveDraft(t);
    setState(() {});
  }

  void _undo() {
    if (!_canUndo) return;
    _redoStack.add(_lastText);
    _applyText(_undoStack.removeLast());
  }

  void _redo() {
    if (!_canRedo) return;
    _undoStack.add(_lastText);
    _applyText(_redoStack.removeLast());
  }

  void _copy() {
    final sel = _ctrl.selection;
    final hasSelection = sel.isValid &&
        !sel.isCollapsed &&
        sel.start >= 0 &&
        sel.end <= _ctrl.text.length;
    final text = hasSelection
        ? _ctrl.text.substring(sel.start, sel.end)
        : _ctrl.text;
    if (text.isEmpty) return;
    Clipboard.setData(ClipboardData(text: text));
    TopToast.show(context, hasSelection ? tr('已复制所选内容') : tr('已复制全部内容'));
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData('text/plain');
    final text = data?.text ?? '';
    if (text.isEmpty) {
      TopToast.show(context, tr('剪贴板为空'));
      return;
    }
    final sel = _ctrl.selection;
    final pos = ((sel.isValid && sel.baseOffset >= 0)
            ? sel.baseOffset
            : _ctrl.text.length)
        .clamp(0, _ctrl.text.length);
    _ctrl.text = _ctrl.text.replaceRange(pos, pos, text);
    _ctrl.selection = TextSelection.collapsed(offset: pos + text.length);
  }

  /// 返回键 / X 号：第一次按下提示，第二次真正退出
  void _requestExit() {
    if (_confirmExit) {
      widget.onDone(_ctrl.text);
      Navigator.of(context).pop();
      return;
    }
    setState(() => _confirmExit = true);
    _confirmTimer?.cancel();
    _confirmTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted) setState(() => _confirmExit = false);
    });
  }

  void _finish() {
    widget.onDone(_ctrl.text);
    Navigator.of(context).pop();
  }

  void _insertAtCursor(String insert) {
    final sel = _ctrl.selection;
    final pos = ((sel.isValid && sel.baseOffset >= 0)
            ? sel.baseOffset
            : _ctrl.text.length)
        .clamp(0, _ctrl.text.length);
    _ctrl.text = _ctrl.text.replaceRange(pos, pos, insert);
    _ctrl.selection = TextSelection.collapsed(offset: pos + insert.length);
  }

  // ============ 常用语小浮窗 ============
  void _addSnippet() {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('新建常用语'), style: TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 3,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
              hintText: tr('常用语内容…'), hintStyle: TextStyle(fontSize: 12)),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('取消'))),
          TextButton(
            onPressed: () {
              final t = ctrl.text.trim();
              if (t.isEmpty) return;
              widget.api.snippets.add({
                'id': 's${DateTime.now().millisecondsSinceEpoch}',
                'content': t,
              });
              widget.api.persistSnippets();
              Navigator.pop(ctx);
              if (mounted) setState(() {});
              TopToast.show(context, tr('常用语已添加'));
            },
            child: Text(tr('添加'), style: TextStyle(color: Brand.primary)),
          ),
        ],
      ),
    );
  }

  Widget _buildSnippetsPanel() {
    final items = widget.api.snippets;
    return Material(
      color: Colors.transparent,
      child: Container(
        width: 264,
        constraints: const BoxConstraints(maxHeight: 320),
        decoration: BoxDecoration(
          color: AppC.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white.withOpacity(0.10)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.5),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
              child: Row(
                children: [
                  Icon(Icons.notes_outlined,
                      size: 14, color: Brand.primary),
                  const SizedBox(width: 6),
                  Text(tr('常用语'),
                      style: TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  GestureDetector(
                    onTap: _addSnippet,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Brand.primary.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(tr('+ 新建'),
                          style: TextStyle(
                              fontSize: 10, color: Brand.primary)),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 28, minHeight: 28),
                    icon: const Icon(Icons.close, size: 14),
                    color: Colors.grey[500],
                    onPressed: () => setState(() => _snippetsOpen = false),
                  ),
                ],
              ),
            ),
            Flexible(
              child: items.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(tr('暂无常用语，点「+ 新建」添加'),
                          style: TextStyle(
                              fontSize: 11, color: Colors.grey[600])),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
                      itemCount: items.length,
                      separatorBuilder: (_, __) =>
                          Divider(height: 0.5, color: Colors.grey[850]),
                      itemBuilder: (ctx, i) {
                        final content = items[i]['content'] as String;
                        return InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () {
                            _insertAtCursor(content);
                            setState(() => _snippetsOpen = false);
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 7),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(content,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                          fontSize: 11,
                                          height: 1.4,
                                          color: Color(0xFFD8D8D8))),
                                ),
                                const SizedBox(width: 4),
                                GestureDetector(
                                  onTap: () {
                                    widget.api.snippets.removeAt(i);
                                    widget.api.persistSnippets();
                                    setState(() {});
                                  },
                                  child: Icon(Icons.delete_outline,
                                      size: 13, color: Colors.grey[600]),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  // ============ 底部工具栏 ============
  Widget _tool(String label,
      {VoidCallback? onTap, bool enabled = true, bool active = false}) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
          decoration: BoxDecoration(
            color: active
                ? Brand.primary.withOpacity(0.15)
                : AppC.card,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: active
                  ? Brand.primary.withOpacity(0.4)
                  : Colors.transparent,
              width: 0.8,
            ),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 12,
                  color: enabled
                      ? (active ? Brand.primary : AppC.fgSoft)
                      : Colors.grey[700])),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.of(context).padding;
    return PopScope(
      canPop: false, // 返回键拦截 → 双击退出
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _requestExit();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF111111),
        body: SafeArea(
          child: Column(
            children: [
              // —— 顶栏：X（双击关闭）+ 提示 + 完成 ——
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 8, 0),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: tr('关闭（需连点两次）'),
                      icon: Icon(Icons.close,
                          size: 20,
                          color: _confirmExit
                              ? StatusColors.red
                              : Colors.grey[400]),
                      onPressed: _requestExit,
                    ),
                    const SizedBox(width: 2),
                    Expanded(
                      child: Text(
                        _confirmExit ? tr('再点一次退出全屏输入') : tr('全屏输入'),
                        style: TextStyle(
                          fontSize: 12,
                          color: _confirmExit
                              ? StatusColors.red
                              : Colors.grey[600],
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _finish,
                      style: TextButton.styleFrom(
                        foregroundColor: Brand.primary,
                        padding:
                            const EdgeInsets.symmetric(horizontal: 12),
                      ),
                      child: Text(tr('完成'),
                          style: TextStyle(fontSize: 13)),
                    ),
                  ],
                ),
              ),
              // —— 编辑区（四周空白点击不退出：无遮罩、无 barrier）——
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: TextField(
                        controller: _ctrl,
                        focusNode: _focus,
                        autofocus: true,
                        maxLines: null,
                        expands: true,
                        keyboardType: TextInputType.multiline,
                        textAlignVertical: TextAlignVertical.top,
                        style: const TextStyle(
                            fontSize: 14.5,
                            height: 1.6,
                            color: Color(0xFFE4E4E4)),
                        cursorColor: Brand.primary,
                        decoration: InputDecoration(
                          hintText: tr('输入消息…'),
                          hintStyle: TextStyle(
                              color: Colors.grey[700], fontSize: 14),
                          contentPadding: const EdgeInsets.fromLTRB(
                              16, 12, 16, 12),
                          border: InputBorder.none,
                        ),
                      ),
                    ),
                    // 常用语小浮窗（右下角悬浮）
                    if (_snippetsOpen)
                      Positioned(
                        right: 12,
                        bottom: 12,
                        child: _buildSnippetsPanel(),
                      ),
                  ],
                ),
              ),
              // —— 底部工具栏：撤销 / 重做 / 复制 / 粘贴 / 常用语 ——
              Container(
                width: double.infinity,
                color: AppC.card2,
                padding: EdgeInsets.fromLTRB(8, 6, 8, 6 + pad.bottom),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _tool(tr('撤销'),
                          onTap: _undo,
                          enabled: _canUndo),
                      _tool(tr('重做'),
                          onTap: _redo,
                          enabled: _canRedo),
                      _tool(tr('复制'), onTap: _copy),
                      _tool(tr('粘贴'), onTap: _paste),
                      _tool(tr('常用语'),
                          onTap: () =>
                              setState(() => _snippetsOpen = !_snippetsOpen),
                          active: _snippetsOpen),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
