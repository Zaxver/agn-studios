// v3 报告 B8（第六十批）：消息收藏夹页面。
//
// - 数据源：/api/message-favorites（L3 批 REST 三条，前端此前零引用）；
// - 列表：收藏条目卡片（角色徽标 / 会话标题 / 内容摘要 / 备注可编辑）；
// - 操作：长按 → 删除；复制内容；按角色过滤 chips；
// - 不伪造：加载失败如实显示错误（不显示空列表冒充成功）。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_strings.dart';
import '../services/agn_api.dart';
import '../services/agn_theme.dart';
import '../services/brand.dart';

class MessageFavoritesScreen extends StatefulWidget {
  const MessageFavoritesScreen({
    super.key,
    required this.api,
    // v5 P2-21：跳转源会话回调（宿主传 MainScreen 的会话切换逻辑；
    // 缺省 null 时入口隐藏——跳转能力不伪造）。
    this.onJumpToConv,
  });
  final AgnApi api;
  final void Function(String convId)? onJumpToConv;

  @override
  State<MessageFavoritesScreen> createState() => _MessageFavoritesScreenState();
}

class _MessageFavoritesScreenState extends State<MessageFavoritesScreen> {
  List<Map<String, dynamic>> _items = [];
  bool _loading = true;
  String? _error;
  String _roleFilter = 'all'; // all / user / assistant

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
      final list = await widget.api.listMessageFavorites(
          role: _roleFilter == 'all' ? null : _roleFilter);
      if (!mounted) return;
      setState(() {
        _items = list;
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

  Future<void> _delete(Map<String, dynamic> fav) async {
    final id = (fav['id'] ?? '').toString();
    final ok = await widget.api.deleteMessageFavorite(id);
    if (!mounted) return;
    if (ok) {
      _reload();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('删除失败（条目可能已不存在）'))));
    }
  }

  Future<void> _editNote(Map<String, dynamic> fav) async {
    final controller =
        TextEditingController(text: (fav['note'] ?? '').toString());
    final note = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.sheet,
        title: Text(tr('编辑备注'), style: const TextStyle(fontSize: 15)),
        content: TextField(
          controller: controller,
          maxLines: 3,
          autofocus: true,
          decoration: InputDecoration(hintText: tr('备注（可留空）')),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('取消'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
              child: Text(tr('保存'))),
        ],
      ),
    );
    if (note == null) return;
    // v5 P2-21：改走 PATCH /api/message-favorites/<id>（原「删旧插新」
    // hack 会换 id + 丢失 savedAt，正式端点保留原条目只改 note）。
    final ok = await widget.api.patchMessageFavorite(
        (fav['id'] ?? '').toString(), note);
    if (!mounted) return;
    if (ok) {
      _reload();
    } else {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(tr('保存失败（条目可能已不存在）'))));
    }
  }

  /// v5 P2-21：收藏卡片操作菜单（跳转源会话 / 复制内容 / 编辑备注 / 删除）。
  void _showFavMenu(Map<String, dynamic> fav) {
    final content = (fav['content'] ?? '').toString();
    showModalBottomSheet(
      context: context,
      backgroundColor: AppC.sheet,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.onJumpToConv != null)
              ListTile(
                leading: const Icon(Icons.chat_bubble_outline, size: 20),
                title: Text(tr('跳转源会话')),
                onTap: () {
                  Navigator.pop(ctx);
                  widget.onJumpToConv!(
                      (fav['convId'] ?? '').toString());
                },
              ),
            ListTile(
              leading: const Icon(Icons.copy, size: 20),
              title: Text(tr('复制内容')),
              onTap: () {
                Navigator.pop(ctx);
                Clipboard.setData(ClipboardData(text: content));
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text(tr('已复制'))));
              },
            ),
            ListTile(
              leading: const Icon(Icons.edit_note, size: 20),
              title: Text(tr('编辑备注')),
              onTap: () {
                Navigator.pop(ctx);
                _editNote(fav);
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_outline,
                  size: 20, color: AppC.err),
              title: Text(tr('删除收藏'),
                  style: TextStyle(color: AppC.err)),
              onTap: () {
                Navigator.pop(ctx);
                _delete(fav);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppC.sheet2,
      appBar: AppBar(
        backgroundColor: AppC.sheet2,
        title: Text(tr('收藏夹'), style: const TextStyle(fontSize: 16)),
      ),
      body: Column(
        children: [
          // 角色过滤 chips。
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                for (final (v, label) in [
                  ('all', tr('全部')),
                  ('user', tr('用户消息')),
                  ('assistant', tr('助手消息')),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(label, style: const TextStyle(fontSize: 12)),
                      selected: _roleFilter == v,
                      onSelected: (_) {
                        setState(() => _roleFilter = v);
                        _reload();
                      },
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : _error != null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(tr('加载失败'),
                                style: TextStyle(
                                    fontSize: 13, color: AppC.err)),
                            const SizedBox(height: 8),
                            Text(_error!,
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 11, color: AppC.fg3)),
                          ],
                        ),
                      )
                    : _items.isEmpty
                        ? Center(
                            child: Text(tr('暂无收藏（长按消息即可收藏）'),
                                style: TextStyle(
                                    fontSize: 13, color: AppC.fg3)))
                        : RefreshIndicator(
                            onRefresh: _reload,
                            child: ListView.builder(
                              padding: const EdgeInsets.all(12),
                              itemCount: _items.length,
                              itemBuilder: (ctx, i) {
                                final fav = _items[i];
                                return _favCard(fav);
                              },
                            ),
                          ),
          ),
        ],
      ),
    );
  }

  Widget _favCard(Map<String, dynamic> fav) {
    final role = (fav['role'] ?? '').toString();
    final isUser = role == 'user';
    final content = (fav['content'] ?? '').toString();
    final note = (fav['note'] ?? '').toString();
    final convTitle = (fav['convTitle'] ?? '').toString();
    return Card(
      color: AppC.card2,
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        onTap: () {
          Clipboard.setData(ClipboardData(text: content));
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(tr('已复制'))));
        },
        // v5 P2-21：长按弹操作菜单（跳转源会话 / 复制 / 编辑备注 / 删除），
        // 替代原「长按直接删」（误触风险 + 操作不可发现）。
        onLongPress: () => _showFavMenu(fav),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                      isUser
                          ? Icons.person_outline
                          : Icons.smart_toy_outlined,
                      size: 14,
                      color: isUser ? Brand.primary : const Color(0xFF388E3C)),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      convTitle.isEmpty ? tr('（无标题会话）') : convTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11, color: AppC.fg3),
                    ),
                  ),
                  if (note.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Flexible(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFF2A2A1A),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(note,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 10, color: Color(0xFFFFE0B2))),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              Text(
                content,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: Color(0xFFDDDDDD)),
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  InkWell(
                    onTap: () => _editNote(fav),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      child: Text(tr('备注'),
                          style:
                              TextStyle(fontSize: 11, color: AppC.fg3)),
                    ),
                  ),
                  InkWell(
                    onTap: () => _delete(fav),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      child: Text(tr('删除'),
                          style: TextStyle(fontSize: 11, color: AppC.err)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}