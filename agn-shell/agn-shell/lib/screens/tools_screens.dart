/// 记忆库 + 调试器 —— UI 参考成熟实现（SettingsSection 卡片风格）。
/// 所有增删改真实走 AgnApi（远程落库服务端 / 本地内存）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import '../services/agn_api.dart';
import '../services/brand.dart';
import '../services/agn_theme.dart';
import '../widgets/top_toast.dart';
import '../l10n/app_strings.dart';
import '../tavern_card.dart';
import '../lorebook.dart';

// ================================================================
// 记忆库（经典记忆库风格）
// ================================================================
class MemoryScreen extends StatefulWidget {
  final AgnApi api;
  const MemoryScreen({super.key, required this.api});

  @override
  State<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends State<MemoryScreen> {
  IconData _sourceIcon(String source) {
    switch (source) {
      case '手动添加':
        return Icons.edit_note_outlined;
      case 'DevLog':
        return Icons.article_outlined;
      default:
        return Icons.auto_awesome_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final memories = widget.api.memories;
    return Scaffold(
      appBar: AppBar(
        elevation: 0,
        title: Text(tr('记忆库'), style: TextStyle(fontSize: 16)),
      ),
      floatingActionButton: FloatingActionButton(
        backgroundColor: Brand.primary,
        foregroundColor: Colors.black,
        onPressed: () => _addMemory(context),
        child: const Icon(Icons.add),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome_outlined, size: 18, color: cs.primary),
              const SizedBox(width: 6),
              Text(tr('长期记忆'),
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: cs.primary)),
            ],
          ),
          const SizedBox(height: 8),
          if (memories.isEmpty)
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 60),
                child: Text(tr('暂无记忆，点击 + 添加'),
                    style: TextStyle(fontSize: 13, color: Colors.grey[600])),
              ),
            )
          else
            Card(
              color: cs.surfaceContainerLow.withOpacity(0.55),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: cs.outlineVariant, width: 0.5),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < memories.length; i++)
                    ListTile(
                      dense: true,
                      leading: Icon(
                        _sourceIcon(memories[i]['source'] as String),
                        size: 18,
                        color: Brand.primary,
                      ),
                      title: Text(memories[i]['content'] as String,
                          style: const TextStyle(fontSize: 13)),
                      subtitle: Text(
                          '${memories[i]['time']} · ${memories[i]['source']}',
                          style: TextStyle(
                              fontSize: 10, color: Colors.grey[600])),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline,
                            size: 16, color: Colors.grey),
                        onPressed: () async {
                          final id = memories[i]['id'] as String;
                          final ok = await widget.api.deleteMemory(id);
                          if (!mounted) return;
                          setState(() {});
                          TopToast.show(context, ok ? tr('已删除') : tr('删除失败'));
                        },
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _addMemory(BuildContext context) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('添加记忆'), style: TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          // v1.4.12：不自动弹键盘
          maxLines: 3,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
              hintText: tr('要记住的内容…'), hintStyle: TextStyle(fontSize: 12)),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('添加'), style: TextStyle(color: Brand.primary)),
          ),
        ],
      ),
    );
    final t = ctrl.text.trim();
    ctrl.dispose();
    if (ok != true || t.isEmpty) return;
    final done = await widget.api.addMemory(t);
    if (!mounted) return;
    setState(() {});
    TopToast.show(context, done ? tr('已添加') : tr('添加失败（后端未连接）'));
  }
}


// ================================================================
// 角色卡管理（经典风格独立页：卡片列表 + 新建/编辑对话框 + 删除确认）
// 设置页「角色卡管理」与聊天框角色卡按钮的「管理」都跳转到这里。
// 所有操作真实走 AgnApi（远程 POST/PATCH/DELETE /api/personas）。
// ================================================================
class PersonaManageScreen extends StatefulWidget {
  final AgnApi api;
  final Map<String, dynamic>? activePersona; // 当前会话使用的角色卡
  const PersonaManageScreen({super.key, required this.api, this.activePersona});

  @override
  State<PersonaManageScreen> createState() => _PersonaManageScreenState();
}

class _PersonaManageScreenState extends State<PersonaManageScreen> {
  String? _activeId;
  // v1.4.34 审计 v3 #14（第六十五批）：快捷消息绑定多选态（编辑对话框内）。
  List<String> _qpBound = <String>[];

  @override
  void initState() {
    super.initState();
    _activeId = widget.activePersona?['id'] as String?;
    // 打开管理页时预拉快捷消息表（编辑对话框绑定区数据源；失败静默——
    // 对话框内仍可编辑其余字段，绑定区仅不展示）。
    widget.api.loadQuickMessages().then((_) {
      if (mounted) setState(() {});
    }).catchError((_) {});
  }

  List<Map<String, dynamic>> get _personas => widget.api.personas;

  /// v1.4.0：全字段编辑（参考成熟实现的角色卡页）——
  /// 基础（头像/名称/描述）+ 角色内容（设定/开场白/附加信息）+
  /// 高级（高级自定义提示词/标记/标签）。default 卡无头像。
  Future<void> _editDialog([Map<String, dynamic>? p]) async {
    // v1.4.34 审计 R3：删去 emoji 头像功能，头像只从相册选择
    var avatar = (p?['avatar'] as String?) ?? '';
    // v1.4.34 审计 v3 #14：快捷消息绑定初值（对话框内可增删；保存时提交）。
    _qpBound = (p?['quickMessageIds'] is List)
        ? (p!['quickMessageIds'] as List)
            .map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList()
        : <String>[];
    final nameCtrl = TextEditingController(text: p?['name'] as String? ?? '');
    final descCtrl = TextEditingController(text: p?['desc'] as String? ?? '');
    final promptCtrl =
        TextEditingController(text: p?['prompt'] as String? ?? '');
    final settingCtrl = TextEditingController(
        text: p?['character_setting'] as String? ?? '');
    final openingCtrl = TextEditingController(
        text: p?['opening_statement'] as String? ?? '');
    final otherCtrl = TextEditingController(
        text: p?['other_content_chat'] as String? ?? '');
    final advCtrl = TextEditingController(
        text: p?['advanced_custom_prompt'] as String? ?? '');
    final marksCtrl = TextEditingController(text: p?['marks'] as String? ?? '');
    final tagsCtrl = TextEditingController(
        text: ((p?['tags'] as List?) ?? const []).join(', '));

    final ok = await showDialog<bool>(
      context: context,
      useSafeArea: false,
      builder: (ctx) => Dialog.fullscreen(
        child: Scaffold(
          backgroundColor: AppC.card2,
          appBar: AppBar(
            backgroundColor: AppC.card2,
            title: Text(p == null ? tr('新建角色卡') : tr('编辑角色卡'),
                style: const TextStyle(fontSize: 16)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(tr('保存'),
                    style:
                        TextStyle(fontSize: 14, color: Brand.primary)),
              ),
            ],
          ),
            body: ListView(
            padding: const EdgeInsets.all(14),
            children: [
              // —— 头像（v1.4.34 审计 R3：仅相册选图，无 emoji）——
              Text(tr('头像（default 卡留空即无头像）'),
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              StatefulBuilder(builder: (ctx2, setAv) => Row(
                children: [
                  // 相册头像预览（无则显示占位）
                  Container(
                    width: 44,
                    height: 44,
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: AppC.field,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppC.border, width: 1),
                    ),
                    child: avatar.isNotEmpty && widget.api.dataDirPath != null
                        ? Image.file(
                            File('${widget.api.dataDirPath}/avatars/$avatar'),
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => Center(
                                child: Icon(Icons.image_outlined,
                                    size: 20, color: AppC.fgSoft)),
                          )
                        : Center(
                            child: Icon(Icons.add_photo_alternate_outlined,
                                size: 20, color: AppC.fgSoft)),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton.icon(
                    onPressed: () async {
                      try {
                        final x = await ImagePicker().pickImage(
                            source: ImageSource.gallery,
                            imageQuality: 85);
                        if (x == null) return;
                        // 拷贝进应用私有目录（相册临时文件随时可能被清理）
                        final dir = Directory(
                            '${widget.api.dataDirPath ?? ''}/avatars');
                        if (!dir.existsSync()) {
                          dir.createSync(recursive: true);
                        }
                        final ext = x.name.contains('.')
                            ? x.name.split('.').last.toLowerCase()
                            : 'jpg';
                        final fn =
                            'pa${DateTime.now().millisecondsSinceEpoch}.$ext';
                        await File(x.path).copy('${dir.path}/$fn');
                        setAv(() => avatar = fn);
                      } catch (e) {
                        if (ctx2.mounted) {
                          TopToast.show(ctx2, trParams('选择失败: {p0}', {'p0': e}), error: true);
                        }
                      }
                    },
                    icon: const Icon(Icons.photo_outlined, size: 16),
                    label: Text(tr('从相册选择'),
                        style: TextStyle(fontSize: 12)),
                  ),
                  if (avatar.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    TextButton(
                      onPressed: () => setAv(() => avatar = ''),
                      child: Text(tr('清除'),
                          style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ],
              )),
              const SizedBox(height: 12),
              _dlgField(tr('名称'), nameCtrl),
              _dlgField(tr('一句话描述'), descCtrl),
              _dlgField(tr('系统提示词（persona prompt）'), promptCtrl, maxLines: 4),
              const SizedBox(height: 6),
              _dlgField(tr('角色设定'), settingCtrl, maxLines: 4),
              _dlgField(tr('开场白（新对话首条消息）'), openingCtrl, maxLines: 3),
              _dlgField(tr('附加信息（聊天时随提示注入）'), otherCtrl, maxLines: 3),
              _dlgField(tr('高级自定义提示词（优先级最高，覆盖冲突设定）'), advCtrl,
                  maxLines: 3),
              _dlgField(tr('标记（备注，如：测试中）'), marksCtrl),
              _dlgField(tr('标签（逗号分隔，如：助手,写作）'), tagsCtrl),
              const SizedBox(height: 12),
              // v1.4.34 审计 v3 #14（第六十五批）：快捷消息绑定多选区
              // （RikkaHub 式每助手独立绑定）。
              if (widget.api.quickMessages.isNotEmpty) ...[
                Text(tr('快捷消息绑定'),
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text(tr('勾选后本助手的聊天面板优先展示绑定短语'),
                    style: TextStyle(
                        fontSize: 10.5, color: Colors.grey[600])),
                const SizedBox(height: 6),
                _buildQuickBindingChips(
                    p, (ids) => _qpBound = ids),
              ],
              const SizedBox(height: 20),
            ],
          ),
        ),
      ),
    );
    if (ok != true) return;
    final name = nameCtrl.text.trim();
    if (name.isEmpty) {
      if (mounted) TopToast.show(context, tr('名称不能为空'));
      return;
    }
    final tags = tagsCtrl.text
        .split(RegExp('[,，]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    final fields = <String, dynamic>{
      'name': name,
      // v1.4.34 审计 R3：头像只走相册（avatar 字段），emoji 不再写库
      'avatar': avatar,
      'desc': descCtrl.text.trim(),
      'prompt': promptCtrl.text,
      'character_setting': settingCtrl.text,
      'opening_statement': openingCtrl.text,
      'other_content_chat': otherCtrl.text,
      'advanced_custom_prompt': advCtrl.text,
      'marks': marksCtrl.text,
      'tags': tags,
      // v1.4.34 审计 v3 #14（第六十五批）：快捷消息助手绑定。
      'quickMessageIds': _qpBound,
    };
    bool done;
    if (p == null) {
      final created = await widget.api.addPersona(
        name: name,
        desc: descCtrl.text.trim(),
        prompt: promptCtrl.text,
        characterSetting: settingCtrl.text,
        openingStatement: openingCtrl.text,
        otherContentChat: otherCtrl.text,
        advancedCustomPrompt: advCtrl.text,
        marks: marksCtrl.text,
        tags: tags,
      );
      // v1.4.12：新建后补写头像字段（addPersona 无 avatar 参数）
      if (created != null && avatar.isNotEmpty) {
        await widget.api.updatePersona(created['id'] as String,
            {'avatar': avatar});
      }
      // v1.4.34 审计 v3 #14：新建卡同法补写快捷消息绑定
      //（addPersona 走白名单 POST，不透传该字段——用 PATCH 补写）。
      if (created != null && _qpBound.isNotEmpty) {
        await widget.api.updatePersona(
            created['id'] as String, {'quickMessageIds': _qpBound});
      }
      done = created != null;
    } else {
      done = await widget.api.updatePersona(p['id'] as String, fields);
    }
    if (!mounted) return;
    setState(() {});
    TopToast.show(context,
        done ? (p == null ? tr('角色卡已创建') : tr('已保存')) : tr('保存失败（后端未连接）'));
  }

  Future<void> _confirmDelete(Map<String, dynamic> p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(trParams('删除「{p0}」？', {'p0': p['name']}), style: const TextStyle(fontSize: 15)),
        content: Text(tr('删除后无法恢复。'),
            style: TextStyle(fontSize: 13, color: Colors.grey)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('删除'),
                style: TextStyle(color: AppC.err)),
          ),
        ],
      ),
    );
    if (ok == true) {
      final done = await widget.api.deletePersona(p['id'] as String);
      if (!mounted) return;
      setState(() {
        if (_activeId == p['id']) _activeId = null;
      });
      TopToast.show(context, done ? tr('已删除') : tr('删除失败（后端未连接）'));
    }
  }

  // ===== v1.4.23：Tavern 角色卡导入 / 导出（复用 /api/personas，不改后端）=====

  Future<void> _importTavernCard() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json', 'png'],
      );
      if (files.isEmpty) return;
      final f = files.first;
      final bytes = await f.readAsBytes();
      final TavernCard card;
      if (f.name.toLowerCase().endsWith('.png')) {
        card = TavernCard.fromPngBytes(bytes);
      } else {
        final decoded = jsonDecode(utf8.decode(bytes));
        card =
            TavernCard.fromJson(Map<String, dynamic>.from(decoded as Map));
      }
      final pm = card.toPersonaMap();
      final created = await widget.api.addPersona(
        name: (pm['name'] ?? '').toString(),
        desc: (pm['desc'] ?? '').toString(),
        prompt: (pm['prompt'] ?? '').toString(),
        color: pm['color'] is int ? pm['color'] as int : 0xFFA5B4FC,
        characterSetting: (pm['character_setting'] ?? '').toString(),
        openingStatement: (pm['opening_statement'] ?? '').toString(),
        otherContentChat: (pm['other_content_chat'] ?? '').toString(),
        advancedCustomPrompt:
            (pm['advanced_custom_prompt'] ?? '').toString(),
        marks: (pm['marks'] ?? '').toString(),
        tags: (pm['tags'] is List)
            ? (pm['tags'] as List).map((e) => e.toString()).toList()
            : <String>[],
      );
      if (created != null) {
        // addPersona 无 avatar / tavern_card 参数；用 updatePersona 补写
        // （后端 PATCH 的 _mergeInto 会保留任意字段）。
        await widget.api.updatePersona(created['id'] as String, {
          kTavernCardKey: card.toJson(),
          if ((pm['avatar'] ?? '').toString().isNotEmpty)
            'avatar': pm['avatar'],
        });
      }
      if (!mounted) return;
      setState(() {});
      // v1.4.25：导入时如实汇报世界书条目数（压缩 iTXt PNG 也支持）
      final lb = parseLorebookFromCard(card);
      final lbCount = ((lb['entries'] as List?) ?? const []).length;
      TopToast.show(
        context,
        created != null
            ? '${trParams('已导入角色卡：{p0}', {'p0': card.name})}'
                '${lbCount > 0 ? ' · 世界书 $lbCount 条' : ''}'
            : tr('导入失败（后端未连接）'),
        error: created == null,
      );
    } catch (e) {
      if (mounted) {
        TopToast.show(context, trParams('导入失败：{p0}', {'p0': e}),
            error: true);
      }
    }
  }

  Future<void> _exportTavernCard() async {
    if (_personas.isEmpty) {
      TopToast.show(context, tr('暂无角色卡可导出'), error: true);
      return;
    }
    // v1.4.25：JSON（V2）与 PNG（tEXt 内嵌 chara）两种格式都真实可用。
    final choice = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => SimpleDialog(
        backgroundColor: AppC.card,
        title: Text(tr('导出 Tavern 角色卡'),
            style: const TextStyle(fontSize: 15)),
        children: [
          Padding(
            padding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Text(
                tr('支持 JSON（V2）与 PNG（tEXt 内嵌，可被其他前端导入）'),
                style: TextStyle(fontSize: 11, color: Colors.grey[600])),
          ),
          for (final asPng in const [false, true]) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
              child: Text(asPng ? tr('PNG 内嵌导出') : tr('JSON 导出'),
                  style: TextStyle(fontSize: 11, color: Colors.grey[500])),
            ),
            for (final p in _personas)
              SimpleDialogOption(
                onPressed: () =>
                    Navigator.pop(ctx, {'persona': p, 'png': asPng}),
                child: Text(
                    '${(p['name'] ?? '').toString()}  ·  '
                    '${asPng ? 'PNG' : 'JSON'}',
                    style: const TextStyle(fontSize: 13)),
              ),
          ],
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('取消'), style: const TextStyle(fontSize: 13)),
          ),
        ],
      ),
    );
    if (choice == null) return;
    try {
      final picked = Map<String, dynamic>.from(choice['persona'] as Map);
      final asPng = choice['png'] == true;
      final card = TavernCard.fromPersonaMap(picked);
      final dir = await getApplicationDocumentsDirectory();
      final safe = card.name.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
      final f = File(
          '${dir.path}/tavern-$safe.${asPng ? 'png' : 'json'}');
      if (asPng) {
        await f.writeAsBytes(exportTavernPng(card));
      } else {
        await f.writeAsString(card.toJsonString());
      }
      if (!mounted) return;
      TopToast.show(
          context, trParams('已导出到：{p0}', {'p0': f.path}));
    } catch (e) {
      if (mounted) {
        TopToast.show(context, trParams('导出失败: {p0}', {'p0': e}),
            error: true);
      }
    }
  }

  /// v1.4.25 §3-A8#60：世界书 / Lorebook 只读浏览（条目来自 Tavern 卡快照）。
  /// 编辑通过导入 Tavern V2 JSON 完成，避免自建一套与标准不兼容的格式。
  Future<void> _showLorebooks() async {
    final buf = StringBuffer();
    var total = 0;
    for (final p in _personas) {
      final card = p[kTavernCardKey];
      final entries = parseLorebook(
          card is Map ? card['character_book'] : p['character_book']);
      if (entries.isEmpty) continue;
      total += entries.length;
      buf.writeln('【${p['name']}】 ${entries.length} 条');
      for (final e in entries) {
        final c = e.content.replaceAll('\n', ' ');
        buf.writeln('  · ${e.keys.join('/')} → '
            '${c.length > 80 ? '${c.substring(0, 80)}…' : c}');
      }
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('世界书 / Lorebook'),
            style: const TextStyle(fontSize: 15)),
        content: SingleChildScrollView(
          child: Text(
            total == 0
                ? tr('暂无世界书条目（可通过 Tavern V2 JSON 导入）')
                : buf.toString().trim(),
            style: const TextStyle(fontSize: 12),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('关闭')),
          ),
        ],
      ),
    );
  }

  /// 编辑对话框内：快捷消息绑定多选 chips（v3 #14 第六十五批）。
  /// [p] 为 null = 新建；[onChanged] 回写编辑态（保存时随其余字段一并提交）。
  Widget _buildQuickBindingChips(Map<String, dynamic>? p,
      ValueChanged<List<String>> onChanged) {
    final all = widget.api.quickMessages;
    // 现值：角色卡已绑定 id（ghost id 同样保留展示——绑定意图如实可见）。
    var bound = (p?['quickMessageIds'] is List)
        ? (p!['quickMessageIds'] as List).map((e) => e.toString()).toList()
        : <String>[];
    return StatefulBuilder(
      builder: (ctx, setChips) => Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final m in all)
            FilterChip(
              selected: bound.contains(m['id']?.toString()),
              label: Text(
                ((m['content'] ?? '') as String).trim().isEmpty
                    ? (m['id']?.toString() ?? '')
                    : (m['content'] as String).trim().length > 14
                        ? '${(m['content'] as String).trim().substring(0, 14)}…'
                        : (m['content'] as String).trim(),
                style: TextStyle(
                    fontSize: 11,
                    color: bound.contains(m['id']?.toString())
                        ? Colors.black
                        : Colors.grey[400]),
              ),
              backgroundColor: AppC.field,
              selectedColor: Brand.primary.withValues(alpha: 0.6),
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              onSelected: (v) {
                setChips(() {
                  final id = m['id']?.toString();
                  if (id == null) return;
                  if (v) {
                    if (!bound.contains(id)) bound = [...bound, id];
                  } else {
                    bound = bound.where((x) => x != id).toList();
                  }
                  onChanged(bound);
                });
              },
            ),
        ],
      ),
    );
  }

  Widget _dlgField(String label, TextEditingController ctrl,
      {int maxLines = 1}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TextField(
        controller: ctrl,
        maxLines: maxLines,
        style: const TextStyle(fontSize: 13, height: 1.4),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: TextStyle(fontSize: 12, color: Colors.grey[600]),
          filled: true,
          fillColor: AppC.card2,
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: Color(0xFF2A2A2A))),
          focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: Brand.primary)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        elevation: 0,
        title: Text(tr('角色卡管理'), style: TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            tooltip: tr('导入角色卡'),
            icon: const Icon(Icons.file_download_outlined, size: 20),
            onPressed: () => _importTavernCard(),
          ),
          IconButton(
            tooltip: tr('世界书 / Lorebook'),
            icon: const Icon(Icons.menu_book_outlined, size: 20),
            onPressed: () => _showLorebooks(),
          ),
          IconButton(
            tooltip: tr('导出 Tavern 角色卡'),
            icon: const Icon(Icons.file_upload_outlined, size: 20),
            onPressed: () => _exportTavernCard(),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        backgroundColor: Brand.primary,
        foregroundColor: Colors.black,
        tooltip: tr('新建角色卡'),
        onPressed: () => _editDialog(),
        child: const Icon(Icons.add),
      ),
      body: _personas.isEmpty
          ? Center(
              child: Text(tr('暂无角色卡，点右下角 + 新建'),
                  style: TextStyle(fontSize: 13, color: Colors.grey[600])))
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 88),
              itemCount: _personas.length,
              itemBuilder: (ctx, i) {
                final p = _personas[i];
                final active = _activeId == p['id'];
                return Card(
                  color: active
                      ? Brand.primary.withOpacity(0.10)
                      : AppC.card2,
                  margin: const EdgeInsets.only(bottom: 10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(
                        color: active
                            ? Brand.primary.withOpacity(0.5)
                            : const Color(0xFF262626),
                        width: 0.8),
                  ),
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 6),
                    leading: Container(
                      width: 44,
                      height: 44,
                      // v1.4.34 审计 R3：相册头像优先，无则占位图标（emoji 功能已删）
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        color: Color((p['color'] as int)).withOpacity(0.16),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: ((p['avatar'] ?? '') as String).isNotEmpty &&
                              widget.api.dataDirPath != null
                          ? Image.file(
                              File(
                                  '${widget.api.dataDirPath}/avatars/${p['avatar']}'),
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Center(
                                  child: Icon(Icons.image_outlined,
                                      size: 20, color: AppC.fgSoft)),
                            )
                          : Center(
                              child: Icon(Icons.person_outline,
                                  size: 20, color: AppC.fgSoft)),
                    ),
                    title: Row(
                      children: [
                        Flexible(
                          child: Text(p['name'] as String,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 14)),
                        ),
                        if (active) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 1.5),
                            decoration: BoxDecoration(
                              color: Brand.primary.withOpacity(0.14),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(tr('使用中'),
                                style: TextStyle(
                                    fontSize: 9.5, color: Brand.primary)),
                          ),
                        ],
                      ],
                    ),
                    subtitle: Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        p['desc'] as String,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            TextStyle(fontSize: 11, color: Colors.grey[600]),
                      ),
                    ),
                    onTap: () => setState(() => _activeId = p['id']),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: tr('编辑'),
                          icon: const Icon(Icons.edit_outlined,
                              size: 19, color: Colors.grey),
                          onPressed: () => _editDialog(p),
                        ),
                        IconButton(
                          tooltip: tr('删除'),
                          icon: Icon(Icons.delete_outline,
                              size: 19, color: AppC.err),
                          onPressed: () => _confirmDelete(p),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}
