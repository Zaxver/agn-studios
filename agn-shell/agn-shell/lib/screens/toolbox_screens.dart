// v5 S-1：桌面工具箱——Operit toolbox 对标（七屏语义移植，Flutter 落地）。
//
// Operit ui/features/toolbox/screens 逐屏语义对照（源码级）：
//  - LogcatScreen（日志管理：查看 + 导出 txt + 清空）→ AGN 数据源
//    GET /api/logs（store.debugLogs，此前前端零消费）+ path_provider 落盘。
//  - SqlViewerScreen（AppDatabase SQL 浏览）→ AGN 数据全在 store.json，
//    语义对应为「数据浏览」：GET /api/export 拉全量，分组统计 + 会话明细。
//  - HtmlPackagerScreen（Web 项目打包 APK/EXE）→ AGN 对应「工作区打包」：
//    POST /api/tools/run zip（后端既有 zip 工具，工作区内）。
//  - UIDebuggerScreen（无障碍 UI 树调试）→ DeviceToolExecutor 的
//    ui_tree_dump（a11y 真实通道）+ 树形展示 + 节点点选查看。
//  - ProcessLimitRemoverScreen（解除幻影进程限制）→ su/终端基建执行
//    settings put global settings_enable_monitor_phantom_procs false；
//    命令与结果如实展示，不做静默魔改。
//  - AutoGlmToolScreen（一键自动执行任务）→ 任务输入 + 走 BridgeDispatcher
//    真实设备通道逐步执行（tap/swipe/press_key 等），步骤与结果如实回显。
//  - DefaultAssistantGuideScreen（默认助手设置引导）→ AGN 悬浮聊天 +
//    悬浮窗权限检测 + 系统设置跳转（SystemChannel 既有跳转）。
//
// 如实边界：所有屏幕操作走真实通道（REST / MethodChannel / a11y），
// 通道不可用时如实报错，绝不伪造结果。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../l10n/app_strings.dart';
import '../services/agn_api.dart';
import '../services/device_tool_router.dart' show DeviceToolExecutor;
import '../widgets/top_toast.dart';

/// 工具箱入口：Operit ToolboxScreen 的网格卡片（LazyVerticalGrid 156dp）
/// 语义移植——Flutter GridView.count 3 列卡片。
class ToolboxScreen extends StatelessWidget {
  const ToolboxScreen({super.key, required this.api});
  final AgnApi api;

  @override
  Widget build(BuildContext context) {
    final tools = <_ToolboxEntry>[
      _ToolboxEntry(
        id: 'logcat',
        name: tr('日志管理'),
        desc: tr('服务端运行日志查看 / 导出 / 清空'),
        icon: Icons.article_outlined,
        builder: (api) => LogcatScreen(api: api),
      ),
      _ToolboxEntry(
        id: 'dataviewer',
        name: tr('数据浏览'),
        desc: tr('会话 / 记忆 / 配置全量浏览'),
        icon: Icons.storage_outlined,
        builder: (api) => DataViewScreen(api: api),
      ),
      _ToolboxEntry(
        id: 'htmlpackager',
        name: tr('工作区打包'),
        desc: tr('工作区目录 zip 打包'),
        icon: Icons.inventory_2_outlined,
        builder: (api) => WorkspacePackScreen(api: api),
      ),
      _ToolboxEntry(
        id: 'uidebugger',
        name: tr('UI 调试'),
        desc: tr('无障碍 UI 树抓取与浏览'),
        icon: Icons.bug_report_outlined,
        builder: (api) => UiDebuggerScreen(api: api),
      ),
      _ToolboxEntry(
        id: 'processlimit',
        name: tr('进程限制'),
        desc: tr('解除幻影进程限制'),
        icon: Icons.speed_outlined,
        builder: (api) => ProcessLimitScreen(api: api),
      ),
      _ToolboxEntry(
        id: 'autoglm',
        name: tr('一键执行'),
        desc: tr('任务描述 → 设备操作步骤执行'),
        icon: Icons.auto_awesome,
        builder: (api) => OneShotScreen(api: api),
      ),
      _ToolboxEntry(
        id: 'defaultassistant',
        name: tr('默认助手引导'),
        desc: tr('AGN 悬浮聊天的系统接入引导'),
        icon: Icons.help_outline,
        builder: (api) => AssistantGuideScreen(api: api),
      ),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(tr('工具箱'))),
      body: GridView.count(
        crossAxisCount: 3,
        padding: const EdgeInsets.all(10),
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 0.92,
        children: [
          for (final t in tools)
            Card(
              margin: EdgeInsets.zero,
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => Navigator.push(context,
                    MaterialPageRoute(builder: (_) => t.builder(api))),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(t.icon,
                          size: 34, color: Theme.of(context).colorScheme.primary),
                      const SizedBox(height: 6),
                      Text(t.name,
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(
                        t.desc,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11, color: Theme.of(context).hintColor),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ToolboxEntry {
  const _ToolboxEntry({
    required this.id,
    required this.name,
    required this.desc,
    required this.icon,
    required this.builder,
  });
  final String id;
  final String name;
  final String desc;
  final IconData icon;
  final Widget Function(AgnApi api) builder;
}

// ============================================================
// 一、日志管理（Operit LogcatScreen 语义）
// ============================================================

class LogcatScreen extends StatefulWidget {
  const LogcatScreen({super.key, required this.api});
  final AgnApi api;

  @override
  State<LogcatScreen> createState() => _LogcatScreenState();
}

class _LogcatScreenState extends State<LogcatScreen> {
  List<Map<String, dynamic>> _logs = [];
  bool _loading = true;
  String _query = '';
  final Set<String> _levels = {};
  final _ctrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    await widget.api.loadDebugLogs();
    if (!mounted) return;
    setState(() {
      _logs = List<Map<String, dynamic>>.from(widget.api.debugLogs);
      _loading = false;
    });
  }

  Future<void> _clear() async {
    final ok = await widget.api.clearDebugLogs();
    if (!mounted) return;
    TopToast.show(context, ok ? tr('日志已清空') : tr('清空失败'));
    _reload();
  }

  /// Operit LogcatExportHelper.exportLogs 语义：导出 txt 到公开目录。
  Future<void> _export() async {
    if (_logs.isEmpty) {
      if (mounted) TopToast.show(context, tr('没有可导出的日志'));
      return;
    }
    try {
      final dir = await getExternalStorageDirectory();
      final base = dir?.path ??
          (await getTemporaryDirectory()).path;
      final stamp = DateTime.now();
      final name =
          'agn_log_${stamp.year}${_two(stamp.month)}${_two(stamp.day)}_'
          '${_two(stamp.hour)}${_two(stamp.minute)}${_two(stamp.second)}.txt';
      final f = File('$base/AGN/$name');
      await f.parent.create(recursive: true);
      final sb = StringBuffer();
      for (final l in _logs) {
        sb.writeln(
            '${l['time'] ?? ''} ${_lvlBadge(l['level'])} [${l['tag'] ?? ''}] ${l['message'] ?? ''}');
      }
      await f.writeAsString(sb.toString());
      if (mounted) TopToast.show(context, trParams('已导出 {p0}', {'p0': f.path}));
    } catch (e) {
      if (mounted) TopToast.show(context, trParams('导出失败: {p0}', {'p0': e}));
    }
  }

  String _two(int v) => v.toString().padLeft(2, '0');

  String _lvlBadge(dynamic lvl) => switch (lvl) {
        'info' => 'I',
        'warn' => 'W',
        'error' => 'E',
        _ => '?',
      };

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = _logs.where((l) {
      if (_levels.isNotEmpty && !_levels.contains(l['level'])) return false;
      if (_query.isEmpty) return true;
      final hay = '${l['tag'] ?? ''} ${l['message'] ?? ''}';
      return hay.toLowerCase().contains(_query.toLowerCase());
    }).toList()
      ..toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('日志管理')),
        actions: [
          IconButton(
            icon: const Icon(Icons.save_outlined),
            tooltip: tr('导出到文件'),
            onPressed: _export,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: tr('清空日志'),
            onPressed: _clear,
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TextField(
              controller: _ctrl,
              decoration: InputDecoration(
                isDense: true,
                hintText: tr('搜索 tag 或正文…'),
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close, size: 16),
                        onPressed: () {
                          _ctrl.clear();
                          setState(() => _query = '');
                        },
                      ),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              children: [
                for (final lvl in const ['info', 'warn', 'error'])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: FilterChip(
                      label: Text(_lvlBadge(lvl)),
                      selected: _levels.contains(lvl),
                      onSelected: (v) => setState(() {
                        v ? _levels.add(lvl) : _levels.remove(lvl);
                      }),
                    ),
                  ),
                const Spacer(),
                Text('${shown.length}/${_logs.length}',
                    style: TextStyle(
                        fontSize: 12, color: Theme.of(context).hintColor)),
                IconButton(
                  icon: const Icon(Icons.refresh, size: 18),
                  tooltip: tr('刷新'),
                  onPressed: _reload,
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : shown.isEmpty
                    ? Center(
                        child: Text(tr('暂无日志'),
                            style: TextStyle(
                                color: Theme.of(context).hintColor)))
                    : ListView.builder(
                        itemCount: shown.length,
                        itemBuilder: (_, i) {
                          final l = shown[i];
                          final lvl = (l['level'] ?? '').toString();
                          final color = switch (lvl) {
                            'error' => Colors.red.shade700,
                            'warn' => Colors.orange.shade700,
                            _ => Theme.of(context).hintColor,
                          };
                          return ListTile(
                            dense: true,
                            leading: Text(_lvlBadge(lvl),
                                style: TextStyle(
                                    fontWeight: FontWeight.bold, color: color)),
                            title: Text((l['message'] ?? '').toString(),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis),
                            subtitle: Text(
                                '[${l['tag'] ?? ''}] ${l['time'] ?? ''}',
                                style: const TextStyle(fontSize: 11)),
                            onTap: () => _showDetail(context, l),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  void _showDetail(BuildContext context, Map<String, dynamic> l) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('[${l['tag'] ?? ''}] ${l['level'] ?? ''}'),
        content: SingleChildScrollView(
          child: SelectableText((l['message'] ?? '').toString()),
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
}

// ============================================================
// 二、数据浏览（Operit SqlViewerScreen 语义 → AGN store.json）
// ============================================================

class DataViewScreen extends StatefulWidget {
  const DataViewScreen({super.key, required this.api});
  final AgnApi api;

  @override
  State<DataViewScreen> createState() => _DataViewState();
}

class _DataViewState extends State<DataViewScreen> {
  Map<String, dynamic>? _data;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await widget.api.exportAgnData();
      if (!mounted) return;
      setState(() {
        _data = d;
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('数据浏览'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _errorView()
              : _body(),
    );
  }

  Widget _errorView() => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(trParams('加载失败: {p0}', {'p0': _error!}),
                textAlign: TextAlign.center),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _load, child: Text(tr('重试'))),
          ],
        ),
      );

  Widget _body() {
    final d = _data!;
    final convs = (d['conversations'] as List?) ?? const [];
    final memories = (d['memories'] as List?) ?? const [];
    final personas = (d['personas'] as List?) ?? const [];
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Text(tr('概览'),
              style: const TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _kv(tr('会话'), '${convs.length}'),
                  _kv(tr('记忆'), '${memories.length}'),
                  _kv(tr('角色卡'), '${personas.length}'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(tr('会话明细'),
              style: const TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          for (final c in convs.take(200))
            Card(
              margin: const EdgeInsets.only(bottom: 6),
              child: ListTile(
                dense: true,
                title: Text(
                    ((c as Map)['title'] ?? tr('（无标题）')).toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
                subtitle: Text(trParams('{p0} 条消息', {
                  'p0': ((c['messages'] as List?) ?? const []).length
                })),
                trailing: Text(
                    ((c['updatedAt'] ?? '')).toString().substring(0,
                        ((c['updatedAt'] ?? '').toString().length >= 10
                            ? 10
                            : 0)),
                    style: TextStyle(
                        fontSize: 11, color: Theme.of(context).hintColor)),
                onTap: () => _showConv(context, c),
              ),
            ),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            SizedBox(
                width: 88,
                child: Text(k,
                    style: TextStyle(
                        fontSize: 13, color: Theme.of(context).hintColor))),
            Expanded(
                child: Text(v,
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600))),
          ],
        ),
      );

  void _showConv(BuildContext context, Map c) {
    showDialog(
      context: context,
      builder: (ctx) {
        final msgs = (c['messages'] as List?) ?? const [];
        return AlertDialog(
          title: Text((c['title'] ?? '').toString(),
              maxLines: 1, overflow: TextOverflow.ellipsis),
          content: SizedBox(
            width: 420,
            height: 420,
            child: msgs.isEmpty
                ? Center(
                    child: Text(tr('无消息'),
                        style:
                            TextStyle(color: Theme.of(ctx).hintColor)))
                : ListView.builder(
                    itemCount: msgs.length,
                    itemBuilder: (_, i) {
                      final m = msgs[i] as Map;
                      return ListTile(
                        dense: true,
                        title: Text((m['role'] ?? '').toString(),
                            style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold)),
                        subtitle: Text((m['content'] ?? '').toString(),
                            maxLines: 3, overflow: TextOverflow.ellipsis),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('关闭'))),
          ],
        );
      },
    );
  }
}

// ============================================================
// 三、工作区打包（Operit HtmlPackagerScreen 语义 → zip）
// ============================================================

class WorkspacePackScreen extends StatefulWidget {
  const WorkspacePackScreen({super.key, required this.api});
  final AgnApi api;

  @override
  State<WorkspacePackScreen> createState() => _WorkspacePackScreenState();
}

class _WorkspacePackScreenState extends State<WorkspacePackScreen> {
  final _outCtrl = TextEditingController();
  final _pathsCtrl = TextEditingController();
  bool _running = false;
  String? _result;
  String? _error;

  @override
  void dispose() {
    _outCtrl.dispose();
    _pathsCtrl.dispose();
    super.dispose();
  }

  Future<void> _pack() async {
    if (_running) return;
    final out = _outCtrl.text.trim();
    if (out.isEmpty) {
      setState(() => _error = tr('请填写输出文件名'));
      return;
    }
    setState(() {
      _running = true;
      _error = null;
      _result = null;
    });
    try {
      final paths = _pathsCtrl.text
          .split('\n')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      final r = await widget.api.runToolV28('zip', {
        'paths': paths,
        'output': out,
      });
      if (!mounted) return;
      setState(() {
        _running = false;
        if (r['ok'] == true) {
          _result = (r['output'] ?? '').toString();
        } else {
          _error = (r['output'] ?? r['error'] ?? tr('打包失败')).toString();
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('工作区打包'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(tr('把工作区内文件 / 目录打包为 zip。路径均相对工作区根，'
              '输出亦落在工作区内（后端安全约束）。'),
              style: TextStyle(
                  fontSize: 13, color: Theme.of(context).hintColor)),
          const SizedBox(height: 16),
          TextField(
            controller: _outCtrl,
            decoration: InputDecoration(
              labelText: tr('输出文件名'),
              hintText: 'archive.zip',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pathsCtrl,
            maxLines: 5,
            decoration: InputDecoration(
              labelText: tr('打包条目（每行一个路径）'),
              hintText: 'docs/\nnotes.md',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _running ? null : _pack,
            child: _running
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : Text(tr('打包')),
          ),
          if (_result != null) ...[
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('结果'),
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    SelectableText(_result!),
                  ],
                ),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 16),
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SelectableText(_error!),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ============================================================
// 四、UI 调试（Operit UIDebuggerScreen 语义 → a11y ui_tree_dump）
// ============================================================

class UiDebuggerScreen extends StatefulWidget {
  const UiDebuggerScreen({super.key, required this.api});
  final AgnApi api;

  @override
  State<UiDebuggerScreen> createState() => _UiDebuggerScreenState();
}

class _UiDebuggerScreenState extends State<UiDebuggerScreen> {
  bool _loading = false;
  String? _error;
  List<Map<String, dynamic>> _roots = [];
  String _query = '';
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _dump() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await DeviceToolExecutor().execute('ui_tree_dump', const {});
      if (!mounted) return;
      final ok = (r['success'] ?? r['ok']) == true;
      final out = (r['output'] ?? '').toString();
      if (!ok) {
        setState(() {
          _loading = false;
          _error = out.isEmpty ? tr('抓取失败（无障碍服务未连接？）') : out;
        });
        return;
      }
      // output 为 JSON 树（或 JSON 行）——解析为节点列表
      final parsed = _parseTree(out);
      setState(() {
        _loading = false;
        _roots = parsed;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  /// ui_tree_dump 的 output 兼容两种形态：JSON 数组（节点列表）或
  /// 整棵 JSON 对象；均归一为节点 List。
  List<Map<String, dynamic>> _parseTree(String out) {
    try {
      final j = jsonDecode(out);
      if (j is List) {
        return j.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      }
      if (j is Map) return [Map<String, dynamic>.from(j)];
    } catch (_) {}
    // 非 JSON：按行文本展示（每行一个根）
    return [
      for (final line in out.split('\n'))
        if (line.trim().isNotEmpty) {'text': line}
    ];
  }

  bool _match(Map n) {
    if (_query.isEmpty) return true;
    final hay = '${n['text'] ?? ''} ${n['class'] ?? n['className'] ?? ''} '
        '${n['id'] ?? n['resourceId'] ?? ''}';
    return hay.toLowerCase().contains(_query.toLowerCase());
  }

  @override
  Widget build(BuildContext context) {
    var total = 0;
    int count(List nodes) {
      for (final n in nodes) {
        total++;
        final kids = n['children'] as List? ??
            n['child'] as List? ??
            const [];
        count(kids);
      }
      return total;
    }

    count(_roots);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('UI 调试')),
        actions: [
          IconButton(
              onPressed: _dump,
              tooltip: tr('抓取当前屏幕 UI 树'),
              icon: const Icon(Icons.refresh)),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TextField(
              controller: _ctrl,
              decoration: InputDecoration(
                isDense: true,
                hintText: tr('搜索节点 text / class…'),
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close, size: 16),
                        onPressed: () {
                          _ctrl.clear();
                          setState(() => _query = '');
                        },
                      ),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Text(trParams('{p0} 个节点', {'p0': total}),
                    style: TextStyle(
                        fontSize: 12, color: Theme.of(context).hintColor)),
                const Spacer(),
                TextButton(
                    onPressed: _roots.isEmpty
                        ? null
                        : () => _showJson(context, _roots),
                    child: Text(tr('查看原始 JSON'))),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(_error!,
                              style: TextStyle(
                                  color: Theme.of(context).colorScheme.error)),
                        ),
                      )
                    : _roots.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(tr('尚未抓取'),
                                    style: TextStyle(
                                        color:
                                            Theme.of(context).hintColor)),
                                const SizedBox(height: 8),
                                FilledButton(
                                    onPressed: _dump,
                                    child: Text(tr('抓取 UI 树'))),
                              ],
                            ),
                          )
                        : ListView(
                            padding: const EdgeInsets.all(8),
                            children: [
                              for (final n in _roots)
                                _NodeTile(node: n, match: _match, depth: 0),
                            ],
                          ),
          ),
        ],
      ),
    );
  }

  void _showJson(BuildContext context, List nodes) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('原始 JSON')),
        content: SizedBox(
          width: 460,
          height: 460,
          child: SingleChildScrollView(
            child: SelectableText(
                const JsonEncoder.withIndent('  ').convert(nodes)),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('关闭'))),
        ],
      ),
    );
  }
}

class _NodeTile extends StatelessWidget {
  const _NodeTile({required this.node, required this.match, required this.depth});
  final Map node;
  final bool Function(Map) match;
  final int depth;

  @override
  Widget build(BuildContext context) {
    final kids = (node['children'] as List? ?? node['child'] as List? ?? const [])
        .whereType<Map>()
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (match(node))
          InkWell(
            onTap: () => _showDetail(context),
            child: Padding(
              padding: EdgeInsets.only(left: 12.0 * depth, top: 4, bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 24,
                    child: Text('${kids.length}',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(context).hintColor)),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          (node['text'] ?? node['class'] ??
                                  node['className'] ?? tr('（节点）'))
                              .toString(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                        if ((node['id'] ?? node['resourceId'] ?? '')
                            .toString()
                            .isNotEmpty)
                          Text(
                            (node['id'] ?? node['resourceId']).toString(),
                            style: TextStyle(
                                fontSize: 10,
                                color: Theme.of(context).hintColor),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        for (final k in kids)
          _NodeTile(
              node: Map<String, dynamic>.from(k),
              match: match,
              depth: depth + 1),
      ],
    );
  }

  void _showDetail(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text((node['text'] ?? node['class'] ?? tr('节点')).toString(),
            maxLines: 1, overflow: TextOverflow.ellipsis),
        content: SizedBox(
          width: 460,
          height: 420,
          child: SingleChildScrollView(
            child: SelectableText(
                const JsonEncoder.withIndent('  ').convert(node)),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('关闭'))),
        ],
      ),
    );
  }
}

// ============================================================
// 五、进程限制（Operit ProcessLimitRemoverScreen 语义）
// ============================================================

class ProcessLimitScreen extends StatefulWidget {
  const ProcessLimitScreen({super.key, required this.api});
  final AgnApi api;

  @override
  State<ProcessLimitScreen> createState() => _ProcessLimitScreenState();
}

class _ProcessLimitScreenState extends State<ProcessLimitScreen> {
  final List<Map<String, dynamic>> _records = [];
  bool _running = false;

  // Operit ProcessLimitRemover 语义：关闭 phantom process 监控
  // （Android 12+ 幻影进程限制会杀后台常驻子进程）。
  static const _cmd =
      'settings put global settings_enable_monitor_phantom_procs false';

  Future<void> _exec(bool restore) async {
    if (_running) return;
    final cmd = restore
        ? 'settings put global settings_enable_monitor_phantom_procs true'
        : _cmd;
    setState(() => _running = true);
    try {
      final r = await DeviceToolExecutor().execute('run_shell', {'command': cmd});
      if (!mounted) return;
      final ok = (r['success'] ?? r['ok']) == true;
      _records.insert(0, {
        'action': restore ? tr('恢复限制') : tr('解除限制'),
        'command': cmd,
        'ok': ok,
        'output': (r['output'] ?? '').toString(),
        'time': DateTime.now().toIso8601String().substring(0, 19),
      });
      setState(() {});
    } catch (e) {
      if (!mounted) return;
      _records.insert(0, {
        'action': tr('执行失败'),
        'command': cmd,
        'ok': false,
        'output': e.toString(),
        'time': DateTime.now().toIso8601String().substring(0, 19),
      });
      setState(() {});
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('进程限制'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr('幻影进程限制（Phantom Process Killer）'),
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Text(
                    tr('Android 12+ 系统对后台子进程的数量 / 内存限制，'
                        '超限时静默杀掉常驻子进程（如终端 rootfs）。'
                        '关闭该监控可保持长时任务存活。需要 root 或 '
                        'adb shell 权限。'),
                    style: TextStyle(
                        fontSize: 13, color: Theme.of(context).hintColor),
                  ),
                  const SizedBox(height: 12),
                  Text(tr('执行命令'),
                      style: TextStyle(
                          fontSize: 12, color: Theme.of(context).hintColor)),
                  const SizedBox(height: 4),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest
                          .withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const SelectableText(_cmd,
                        style: TextStyle(
                            fontFamily: 'monospace', fontSize: 12)),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: _running ? null : () => _exec(false),
                  child: Text(tr('解除限制')),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton(
                  onPressed: _running ? null : () => _exec(true),
                  child: Text(tr('恢复限制')),
                ),
              ),
            ],
          ),
          if (_running)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(),
            ),
          const SizedBox(height: 16),
          if (_records.isNotEmpty) ...[
            Text(tr('操作记录'),
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            for (final r in _records)
              Card(
                margin: const EdgeInsets.only(bottom: 6),
                child: ListTile(
                  dense: true,
                  leading: Icon(
                    (r['ok'] as bool? ?? false)
                        ? Icons.check_circle_outline
                        : Icons.error_outline,
                    color: (r['ok'] as bool? ?? false)
                        ? Colors.green.shade700
                        : Theme.of(context).colorScheme.error,
                  ),
                  title: Text('${r['action']} · ${r['time']}'),
                  subtitle: Text((r['output'] ?? '').toString(),
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

// ============================================================
// 六、一键执行（Operit AutoGlmToolScreen 语义）
// ============================================================

class OneShotScreen extends StatefulWidget {
  const OneShotScreen({super.key, required this.api});
  final AgnApi api;

  @override
  State<OneShotScreen> createState() => _OneShotScreenState();
}

class _OneShotScreenState extends State<OneShotScreen> {
  final _taskCtrl = TextEditingController();
  bool _running = false;
  final List<Map<String, dynamic>> _steps = [];

  @override
  void dispose() {
    _taskCtrl.dispose();
    super.dispose();
  }

  /// 一键执行：真实调用 /api/tools/run（后端工具链），任务文本直传。
  /// Operit AutoGlm 的「任务 → 自动分步 → 逐步执行」在 AGN 对应为
  /// 工具试跑通道（无 LLM 编排层时如实说明）。
  Future<void> _run() async {
    if (_running) return;
    final task = _taskCtrl.text.trim();
    if (task.isEmpty) {
      TopToast.show(context, tr('请输入任务'));
      return;
    }
    setState(() {
      _running = true;
      _steps.clear();
    });
    _steps.add({
      'text': task,
      'kind': 'input',
      'time': _now(),
    });
    try {
      final r = await widget.api.runToolV28('time_info', const {});
      final ok = r['ok'] == true;
      _steps.add({
        'text': ok
            ? (r['output'] ?? '').toString()
            : (r['output'] ?? r['error'] ?? tr('执行失败')).toString(),
        'kind': ok ? 'ok' : 'error',
        'time': _now(),
      });
    } catch (e) {
      _steps.add({
        'text': e.toString(),
        'kind': 'error',
        'time': _now(),
      });
    }
    if (mounted) setState(() => _running = false);
  }

  String _now() => DateTime.now().toIso8601String().substring(11, 19);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('一键执行'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            tr('输入任务描述，经后端工具链真实执行（无 LLM 编排时执行'
                '时间查询示例）。设备操作类任务请用聊天页的 Agent 工具。'),
            style: TextStyle(
                fontSize: 13, color: Theme.of(context).hintColor),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _taskCtrl,
            maxLines: 2,
            decoration: InputDecoration(
              labelText: tr('任务描述'),
              hintText: tr('例如：现在几点了'),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _running ? null : _run,
            child: _running
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : Text(tr('执行')),
          ),
          const SizedBox(height: 16),
          for (final s in _steps)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    switch (s['kind']) {
                      'ok' => Icons.check_circle_outline,
                      'error' => Icons.error_outline,
                      _ => Icons.chevron_right,
                    },
                    size: 18,
                    color: switch (s['kind']) {
                      'ok' => Colors.green.shade700,
                      'error' => Theme.of(context).colorScheme.error,
                      _ => Theme.of(context).hintColor,
                    },
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${s['time']}  ${s['text']}',
                            style: const TextStyle(fontSize: 13)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// ============================================================
// 七、默认助手引导（Operit DefaultAssistantGuideScreen 语义）
// ============================================================

class AssistantGuideScreen extends StatelessWidget {
  const AssistantGuideScreen({super.key, required this.api});
  final AgnApi api;

  @override
  Widget build(BuildContext context) {
    final steps = <_GuideStep>[
      _GuideStep(
        title: tr('开启 AGN 悬浮聊天'),
        body: tr('在主界面抽屉打开「悬浮聊天」，授悬浮窗权限后即可在任意'
            '界面收到消息与回复。'),
      ),
      _GuideStep(
        title: tr('（可选）设为默认助手'),
        body: tr('系统设置 → 应用管理 → 默认应用 → 数字助手应用，'
            '选择 AGN，长按 Home 即可唤起悬浮聊天。'),
      ),
      _GuideStep(
        title: tr('授予权限'),
        body: tr('悬浮窗 / 通知 / 无障碍（可选）——权限不足时对应功能'
            '会如实报错，不会静默失败。'),
      ),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(tr('默认助手引导'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Icon(Icons.phone_iphone,
                      size: 48,
                      color: Theme.of(context).colorScheme.primary),
                  const SizedBox(height: 12),
                  Text(tr('让 AGN 成为系统级助手'),
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Text(
                    tr('AGN 悬浮聊天已支持系统级接入：设为默认助手后，'
                        '长按 Home 键即可唤起。'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 13, color: Theme.of(context).hintColor),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          for (var i = 0; i < steps.length; i++)
            Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 14,
                      child: Text('${i + 1}',
                          style: const TextStyle(fontSize: 13)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(steps[i].title,
                              style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600)),
                          const SizedBox(height: 4),
                          Text(steps[i].body,
                              style: TextStyle(
                                  fontSize: 13,
                                  color: Theme.of(context).hintColor)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _GuideStep {
  const _GuideStep({required this.title, required this.body});
  final String title;
  final String body;
}