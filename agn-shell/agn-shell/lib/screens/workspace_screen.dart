/// 工作区页 — v1.4.0 绑定/解绑/文件管理器。
///
/// - 未绑定任何工作区 → 显示「新建工作区 / 导入现有」选择页：
///   新建 = 选择保存位置（app 内部 /data/data 或外部自选路径，可新建文件夹）
///   导入现有 = 直接选择一个已有文件夹绑定
/// - 已绑定 → 文件管理器（.. 返回上级，不可越过工作区根）；
///   右上角解绑按钮（弹窗确认）。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import '../widgets/top_toast.dart';
import '../services/agn_api.dart';
import '../services/brand.dart';
import '../services/agn_theme.dart';
import '../services/code_highlight.dart';
import '../l10n/app_strings.dart';
import 'code_viewer_screen.dart';

class _FsItem {
  final String name;
  final bool isDir;
  final int size;
  final String modified;
  _FsItem(this.name, this.isDir, this.size, this.modified);
}

class WorkspaceScreen extends StatefulWidget {
  final AgnApi api;
  const WorkspaceScreen({super.key, required this.api});

  @override
  State<WorkspaceScreen> createState() => _WorkspaceScreenState();
}

class _WorkspaceScreenState extends State<WorkspaceScreen> {
  String _cwd = '.'; // 相对工作区根（'.' = 根）
  bool _loading = false;
  String _boundPath = ''; // 空 = 未绑定内部专属目录
  String _boundName = '';
  /// v1.4.2：多工作区——全部绑定记录 [{name, path}]；激活项 = bind_path/bound_name
  List<Map<String, dynamic>> _binds = [];

  @override
  void initState() {
    super.initState();
    // 注意不能 `?? const {}`：const map 强转 Map<String,dynamic> 在运行时抛
    // _TypeError（_ConstMap<dynamic,dynamic>），测试环境曾炸整页
    final ws = Map<String, dynamic>.from(
        (widget.api.configSnapshot['workspace'] ?? <String, dynamic>{}) as Map);
    _boundPath = (ws['bind_path'] ?? '') as String;
    _boundName = (ws['bound_name'] ?? '') as String;
    // v1.4.2：读绑定列表；旧配置无 binds 时把现有绑定作为第一项（向后兼容）
    final rawBinds = ws['binds'];
    _binds = rawBinds is List
        ? [for (final b in rawBinds) if (b is Map) Map<String, dynamic>.from(b)]
        : <Map<String, dynamic>>[];
    if (_binds.isEmpty && _isBound) {
      _binds = [
        {'name': _boundName, 'path': _boundPath}
      ];
    }

    if (_isBound) _loadRemote();
  }

  /// 是否已绑定（bound_name 非空即已绑定）
  bool get _isBound => _boundName.isNotEmpty;

  Future<void> _persistBinding() async {
    await widget.api.patchConfig({
      'workspace': {
        'bind_path': _boundPath,
        'bound_name': _boundName,
        // v1.4.2：多工作区绑定列表
        'binds': [for (final b in _binds) Map<String, dynamic>.from(b)],
      }
    });
  }

  // ================= 绑定选择页（未绑定时） =================
  Widget _buildBindChoice() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.folder_off_outlined,
                size: 52, color: Colors.grey[600]),
            const SizedBox(height: 14),
            Text(tr('尚未绑定工作区'),
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(tr('绑定后 AI 才能使用文件工具与工作区终端'),
                style: TextStyle(fontSize: 12, color: Colors.grey[500])),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                    backgroundColor: Brand.primary,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 13)),
                onPressed: _createNewWorkspace,
                icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                label: Text(tr('新建工作区'),
                    style: TextStyle(fontSize: 14)),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                    side: BorderSide(color: Brand.primary.withOpacity(0.5)),
                    padding: const EdgeInsets.symmetric(vertical: 13)),
                onPressed: _importExisting,
                icon: const Icon(Icons.folder_open, size: 18),
                label: Text(tr('导入现有文件夹'),
                    style: TextStyle(fontSize: 14)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 新建：选内部（app /data/data 下 workspace-local）或外部（SAF 选目录）
  Future<void> _createNewWorkspace() async {
    final scope = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('新建工作区'), style: TextStyle(fontSize: 15)),
        content: Text(
            tr('选择保存位置：\n\n· App 内部：随应用卸载删除，私密性好\n· 外部存储：自选路径（可新建文件夹）'),
            style: TextStyle(fontSize: 12.5, height: 1.6)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('取消'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'internal'),
              child: Text(tr('App 内部'),
                  style: TextStyle(color: Brand.primary))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'external'),
              child: Text(tr('外部存储'),
                  style: TextStyle(color: Brand.primary))),
        ],
      ),
    );
    if (scope == null || !mounted) return;
    if (scope == 'internal') {
      // v1.4.2：弹窗让用户输入工作区名字（旧实现自动用时间戳命名，用户不知情）
      final name = await _askWorkspaceName();
      if (name == null || !mounted) return;
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${widget.api.dataDirPath ?? docs.path}/$name');
      dir.createSync(recursive: true);
      setState(() {
        _boundPath = dir.path;
        _boundName = name;
        _binds = [
          for (final b in _binds)
            if (b['path'] != dir.path) b,
          {'name': name, 'path': dir.path},
        ];
      });
      await _persistBinding();
      if (!mounted) return;
      TopToast.show(context, trParams('已创建并绑定工作区：{p0}', {'p0': name}));
      _loadRemote();
      return;
    }
    // 外部：SAF 目录选择（可新建文件夹）
    final path = await FilePicker.getDirectoryPath(
      dialogTitle: tr('选择或新建工作区文件夹'),
    );
    if (path == null || !mounted) return;
    final segs = path.split('/');
    final nm = segs.last;
    setState(() {
      _boundPath = path;
      _boundName = nm;
      _binds = [
        for (final b in _binds)
          if (b['path'] != path) b,
        {'name': nm, 'path': path},
      ];
    });
    await _persistBinding();
    if (!mounted) return;
    TopToast.show(context, trParams('已绑定外部工作区：{p0}', {'p0': path}));
    _loadRemote();
  }

  /// v1.4.2：输入工作区名字（校验：非空 / 无路径非法字符 / 不与现有重名）
  Future<String?> _askWorkspaceName() async {
    final ctrl = TextEditingController();
    String? err;
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: AppC.card,
          title: Text(tr('工作区名字'), style: TextStyle(fontSize: 15)),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              maxLength: 40,
              style: TextStyle(fontSize: 13, color: AppC.fg),
              decoration: InputDecoration(
                hintText: tr('例如：项目A、笔记、代码'),
                hintStyle: TextStyle(fontSize: 12, color: AppC.fg3),
                errorText: err,
              ),
              onChanged: (_) => setD(() => err = null),
            ),
            const SizedBox(height: 4),
            Text(tr('将创建在 App 数据目录下，随应用卸载删除'),
                style: TextStyle(fontSize: 11, color: AppC.fg3)),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('取消'))),
            TextButton(
                onPressed: () {
                  final n = ctrl.text.trim();
                  if (n.isEmpty) {
                    setD(() => err = tr('名字不能为空'));
                    return;
                  }
                  if (RegExp(r'[\\/:*?"<>|]').hasMatch(n)) {
                    setD(() => err = tr('包含非法字符（/ \\ : * ? " < > |）'));
                    return;
                  }
                  if (_binds.any((b) => b['name'] == n)) {
                    setD(() => err = tr('已有同名工作区'));
                    return;
                  }
                  Navigator.pop(ctx, n);
                },
                child: Text(tr('创建'),
                    style: TextStyle(color: Brand.primary))),
          ],
        ),
      ),
    );
  }

  /// 导入现有文件夹
  Future<void> _importExisting() async {
    final path = await FilePicker.getDirectoryPath(
      dialogTitle: tr('选择要绑定的文件夹'),
    );
    if (path == null || !mounted) return;
    final segs = path.split('/');
    final nm = segs.last;
    setState(() {
      _boundPath = path;
      _boundName = nm;
      _binds = [
        for (final b in _binds)
          if (b['path'] != path) b,
        {'name': nm, 'path': path},
      ];
    });
    await _persistBinding();
    if (!mounted) return;
    TopToast.show(context, trParams('已绑定：{p0}', {'p0': path}));
    _loadRemote();
  }

  /// 解绑当前工作区（弹窗确认）；多工作区下其余绑定保留，自动切到下一个
  Future<void> _unbind() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('解绑工作区？'), style: TextStyle(fontSize: 15)),
        content: Text(tr('解绑后 AI 将无法访问该目录的文件（文件本身不会被删除）。'),
            style: TextStyle(fontSize: 12.5)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('解绑'),
                  style: TextStyle(color: AppC.err))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    // v1.4.2：从绑定列表移除当前项，切到下一个（无则回绑定选择页）
    final rest = [
      for (final b in _binds)
        if (b['path'] != _boundPath) b,
    ];
    setState(() {
      _binds = rest;
      _cwd = '.';
      _items.clear();
      if (rest.isNotEmpty) {
        _boundPath = (rest.first['path'] ?? '') as String;
        _boundName = (rest.first['name'] ?? '') as String;
      } else {
        _boundPath = '';
        _boundName = '';
      }
    });
    await _persistBinding();
    if (!mounted) return;
    TopToast.show(context, _isBound ? trParams('已切换到工作区：{p0}', {'p0': _boundName}) : tr('已解绑工作区'));
    if (_isBound) _loadRemote();
    setState(() {});
  }

  /// v1.4.2：切换/管理工作区面板（底部弹层：列表 + 新建 + 导入 + 长按删除）
  Future<void> _showWorkspaceSwitcher() async {
    await showModalBottomSheet(
      context: context,
      backgroundColor: AppC.sheet,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(trParams('工作区（{p0}）', {'p0': _binds.length}),
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final b in _binds)
                      ListTile(
                        dense: true,
                        leading: Icon(Icons.folder_outlined,
                            size: 18,
                            color: b['path'] == _boundPath
                                ? Brand.primary
                                : Colors.grey[600]),
                        title: Text((b['name'] ?? '') as String,
                            style: TextStyle(
                                fontSize: 13,
                                color: b['path'] == _boundPath
                                    ? Brand.primary
                                    : AppC.fg2,
                                fontWeight: b['path'] == _boundPath
                                    ? FontWeight.w600
                                    : FontWeight.normal)),
                        subtitle: Text((b['path'] ?? '') as String,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 10, color: Colors.grey[600])),
                        trailing: b['path'] == _boundPath
                            ? Icon(Icons.check_circle,
                                size: 16, color: Brand.primary)
                            : null,
                        onTap: () {
                          Navigator.pop(ctx);
                          _switchWorkspace(b);
                        },
                        onLongPress: () {
                          // 长按删除绑定（文件保留）；删当前项则自动切换
                          setSheet(() {
                            _binds = [
                              for (final x in _binds)
                                if (x['path'] != b['path']) x,
                            ];
                            if (b['path'] == _boundPath) {
                              if (_binds.isNotEmpty) {
                                _boundPath =
                                    (_binds.first['path'] ?? '') as String;
                                _boundName =
                                    (_binds.first['name'] ?? '') as String;
                              } else {
                                _boundPath = '';
                                _boundName = '';
                              }
                              _cwd = '.';
                              _items.clear();
                            }
                          });
                          _persistBinding();
                          TopToast.show(ctx,
                              trParams('已移除「{p0}」（文件保留）', {'p0': b['name']}));
                        },
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _createNewWorkspace();
                    },
                    icon: const Icon(Icons.create_new_folder_outlined,
                        size: 16),
                    label: Text(tr('新建'),
                        style: TextStyle(fontSize: 12)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _importExisting();
                    },
                    icon: const Icon(Icons.folder_open, size: 16),
                    label: Text(tr('导入文件夹'),
                        style: TextStyle(fontSize: 12)),
                  ),
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  /// v1.4.2：切换激活工作区
  Future<void> _switchWorkspace(Map<String, dynamic> b) async {
    if (b['path'] == _boundPath) return;
    setState(() {
      _boundPath = (b['path'] ?? '') as String;
      _boundName = (b['name'] ?? '') as String;
      _cwd = '.';
      _items.clear();
    });
    await _persistBinding();
    if (!mounted) return;
    TopToast.show(context, trParams('已切换到工作区：{p0}', {'p0': _boundName}));
    _loadRemote();
    setState(() {});
  }

  // ================= 文件管理器（已绑定时） =================
  Future<void> _loadRemote() async {
    if (!widget.api.useRemote) return;
    setState(() => _loading = true);
    final list = await widget.api.workspaceList(_cwd);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (list != null) {
        _items
          ..clear()
          ..addAll([
            for (final e in list)
              _FsItem(e['name'] as String, e['isDir'] as bool,
                  (e['size'] as num?)?.toInt() ?? 0,
                  e['modified'] as String? ?? ''),
          ]);
      }
    });
  }

  final List<_FsItem> _items = [];
  int _sortMode = 0;

  List<_FsItem> get _sorted {
    final list = List.of(_items);
    switch (_sortMode) {
      case 1:
        list.sort((a, b) => b.size.compareTo(a.size));
      case 2:
        list.sort((a, b) => b.modified.compareTo(a.modified));
      default:
        list.sort((a, b) {
          if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
          return a.name.compareTo(b.name);
        });
    }
    return list;
  }

  String _pathOf(String name) => _cwd == '.' ? name : '$_cwd/$name';

  void _toast(String msg) => TopToast.show(context, msg);

  @override
  Widget build(BuildContext context) {
    if (!_isBound) {
      return Scaffold(
        appBar: AppBar(
          elevation: 0,
          title: Text(tr('工作区'), style: TextStyle(fontSize: 16)),
        ),
        body: _buildBindChoice(),
      );
    }
    return Scaffold(
      appBar: AppBar(
        elevation: 0,
        centerTitle: false,
        title: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_boundName.isEmpty ? tr('工作区') : _boundName,
                style: const TextStyle(fontSize: 16)),
            Text(
              _cwd == '.' ? '${_boundName.isEmpty ? "workspace" : _boundName}/' : '$_cwd/',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 10, color: Colors.grey),
            ),
          ],
        ),
        actions: [
          // v1.4.2：多工作区切换/管理（新建/导入/切换/长按删除）
          IconButton(
            tooltip: tr('切换工作区'),
            icon: Badge(
              isLabelVisible: _binds.length > 1,
              label: Text('${_binds.length}',
                  style: const TextStyle(fontSize: 9)),
              child: const Icon(Icons.swap_horizontal_circle_outlined,
                  size: 20),
            ),
            onPressed: _showWorkspaceSwitcher,
          ),
          // 返回上级（不可越过工作区根）
          if (_cwd != '.')
            IconButton(
              tooltip: tr('返回上级（不越过工作区根）'),
              icon: const Icon(Icons.arrow_upward, size: 20),
              onPressed: () {
                final parts = _cwd.split('/');
                parts.removeLast();
                setState(() => _cwd = parts.isEmpty ? '.' : parts.join('/'));
                _loadRemote();
              },
            ),
          PopupMenuButton<String>(
            color: AppC.card,
            tooltip: tr('排序方式'),
            icon: const Icon(Icons.sort, size: 20),
            onSelected: (v) => setState(() {
              _sortMode = v == 'size' ? 1 : (v == 'time' ? 2 : 0);
            }),
            itemBuilder: (_) => [
              PopupMenuItem(value: 'name', child: Text(tr('按名称'))),
              PopupMenuItem(value: 'size', child: Text(tr('按大小'))),
              PopupMenuItem(value: 'time', child: Text(tr('按修改时间'))),
            ],
          ),
          // v1.4.0：解绑按钮（弹窗确认）
          IconButton(
            tooltip: tr('解绑工作区'),
            icon: const Icon(Icons.link_off, size: 20),
            onPressed: _unbind,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : RefreshIndicator(
              color: Brand.primary,
              backgroundColor: AppC.card,
              onRefresh: _loadRemote,
              child: _sorted.isEmpty
                  ? ListView(children: [
                      Padding(
                        padding: const EdgeInsets.all(40),
                        child: Column(children: [
                          Icon(Icons.folder_open,
                              size: 44, color: Colors.grey[700]),
                          const SizedBox(height: 10),
                          Text(tr('空工作区（下拉刷新）'),
                              style: TextStyle(
                                  fontSize: 12, color: Colors.grey[600])),
                        ]),
                      ),
                    ])
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      itemCount: _sorted.length,
                      itemBuilder: (ctx, i) {
                        final it = _sorted[i];
                        return ListTile(
                          dense: false,
                          leading: Icon(
                            it.isDir
                                ? Icons.folder
                                : Icons.insert_drive_file_outlined,
                            color: it.isDir
                                ? Brand.primaryDeep
                                : Colors.grey[500],
                            size: 22,
                          ),
                          title: Text(it.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13)),
                          subtitle: Text(
                              '${_fmtSize(it.size)}${it.size > 0 ? ' · ' : ''}${it.modified}',
                              style: TextStyle(
                                  fontSize: 10,
                                  color: Colors.grey[600])),
                          trailing: it.isDir
                              ? const Icon(Icons.chevron_right,
                                  size: 16, color: Colors.grey)
                              : null,
                          onTap: () {
                            if (it.isDir) {
                              setState(() => _cwd = _pathOf(it.name));
                              _loadRemote();
                            } else {
                              _openFile(it);
                            }
                          },
                          onLongPress: () => _showItemMenu(it),
                        );
                      },
                    ),
            ),
      floatingActionButton: _buildFab(),
    );
  }

  String _fmtSize(int size) {
    if (size <= 0) return '';
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '${(size / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  Future<void> _openFile(_FsItem it) async {
    // v1.4.34 审计 C4（第四十八批）：文本/代码文件 → 全屏高亮查看器；
    // 二进制/未知类型 → 保持原 AlertDialog 只读兜底。
    if (isPreviewableText(it.name)) {
      Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => CodeViewerScreen(
            api: widget.api,
            path: _pathOf(it.name),
            name: it.name,
          ),
        ),
      );
      return;
    }
    String? content;
    try {
      content = await widget.api.fileRead(_pathOf(it.name));
    } catch (e) {
      _toast(trParams('「{p0}」读取失败：{p1}', {'p0': it.name, 'p1': e}));
      return;
    }
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(it.name,
            style:
                const TextStyle(fontSize: 14, fontFamily: 'monospace')),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Text(content ?? '',
                style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: AppC.fgSoft,
                    fontFamily: 'monospace')),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('关闭'),
                  style: TextStyle(color: Brand.primary))),
        ],
),
    );
  }

  Widget _buildFab() {
    bool open = false;
    return StatefulBuilder(
      builder: (ctx, setFab) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (open) ...[
            _fabAction(Icons.insert_drive_file_outlined, tr('新建文件'),
                () async {
              setFab(() => open = false);
              final name = await _promptName(tr('新建文件'), tr('文件名'), 'untitled.txt');
              if (name == null) return;
              final ok = await widget.api.fileWrite(_pathOf(name), '');
              _toast(ok ? trParams('已创建 {p0}', {'p0': name}) : tr('创建失败'));
              await _loadRemote();
            }),
            const SizedBox(height: 8),
            _fabAction(Icons.create_new_folder_outlined, tr('新建文件夹'),
                () async {
              setFab(() => open = false);
              final name = await _promptName(tr('新建文件夹'), tr('文件夹名'), tr('新建文件夹'));
              if (name == null) return;
              final ok = await widget.api.fileMkdir(_pathOf(name));
              _toast(ok ? trParams('已创建 {p0}', {'p0': name}) : tr('创建失败（可能已存在）'));
              await _loadRemote();
            }),
            const SizedBox(height: 8),
          ],
          FloatingActionButton(
            backgroundColor: Brand.primary,
            foregroundColor: Colors.white,
            onPressed: () => setFab(() => open = !open),
            child: AnimatedRotation(
              turns: open ? 0.125 : 0,
              duration: const Duration(milliseconds: 180),
              child: const Icon(Icons.add),
            ),
          ),
        ],
      ),
    );
  }

  Widget _fabAction(IconData icon, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: const Color(0xFF242424),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(label,
                style: TextStyle(
                    fontSize: 12, color: AppC.fg)),
          ),
          const SizedBox(width: 8),
          Container(
            width: 40,
            height: 40,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              color: Color(0xFF242424),
            ),
            child: Icon(icon, size: 18, color: Colors.grey[300]),
          ),
        ],
      ),
    );
  }

  Future<String?> _promptName(
      String title, String label, String hint) async {
    final ctrl = TextEditingController(text: '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(title, style: const TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(fontSize: 12, color: Colors.grey[600]),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('确定'), style: TextStyle(color: Brand.primary)),
          ),
        ],
      ),
    );
    final name = ctrl.text.trim();
    ctrl.dispose();
    if (ok != true || name.isEmpty) return null;
    if (name.contains('/') || name.contains('..')) {
      _toast(tr('名称不能包含路径分隔符'));
      return null;
    }
    return name;
  }

  void _showItemMenu(_FsItem it) {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppC.sheet2,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: Text(tr('重命名')),
              onTap: () {
                Navigator.pop(ctx);
                _renameItem(it);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete, color: Colors.red),
              title: Text(tr('删除')),
              onTap: () async {
                Navigator.pop(ctx);
                try {
                  final ok = await widget.api.fileDelete(_pathOf(it.name));
                  _toast(ok ? trParams('已删除「{p0}」', {'p0': it.name}) : tr('删除失败'));
                  await _loadRemote();
                } catch (e) {
                  _toast('$e');
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _renameItem(_FsItem it) async {
    final name = await _promptName(trParams('重命名「{p0}」', {'p0': it.name}), tr('新名称'), it.name);
    if (name == null || name == it.name) return;
    final ok = await widget.api.fileRename(_pathOf(it.name), _pathOf(name));
    _toast(ok ? trParams('已重命名为 {p0}', {'p0': name}) : tr('重命名失败（目标可能已存在）'));
    await _loadRemote();
  }
}
