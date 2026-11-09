/// MCP 配置页 —— server 管理 + 按工具启用（v1.4.24）。
///
/// - 并发拉取 /api/mcp/servers、/api/mcp/tools、/api/mcp/config；
/// - server：Card 列表 + 删除确认 + 添加表单（stdio / sse）；
/// - 工具：逐个 Switch 启用/禁用，写回 disabled_tools，失败回滚；
/// - 永久显示 Android stdio 平台限制提示。
library;

import 'package:flutter/material.dart';

import '../l10n/app_strings.dart' show AgnStrings;
import '../l10n/app_strings_extra.dart' show mcpStrings;
import '../services/agn_api.dart';
import '../services/agn_theme.dart';

class McpScreen extends StatefulWidget {
  const McpScreen({super.key});

  @override
  State<McpScreen> createState() => _McpScreenState();
}

class _McpScreenState extends State<McpScreen> {
  final AgnApi _api = AgnApi.instance;

  bool _loading = true;
  String? _error;
  List<dynamic> _servers = <dynamic>[];
  List<dynamic> _tools = <dynamic>[];
  Set<String> _disabled = <String>{};

  /// 本页文案解析：mcp_* 语义键 → 当前语言文案（回退 en → zh → key）。
  /// 全局 tr() 以中文原串为 key、zh 直接回显 key，无法承载 mcp_* 语义键，
  /// 故本页用 mcpStrings（app_strings_extra.dart，5 语全覆盖）按 locale 解析。
  String tr(String key) {
    final loc = AgnStrings.locale;
    return mcpStrings[loc]?[key] ??
        mcpStrings['en']?[key] ??
        mcpStrings['zh']?[key] ??
        key;
  }

  TextStyle get _fieldStyle => TextStyle(fontSize: 13, color: AgC.textPrimary);

  InputDecoration _dec(String label) => InputDecoration(
        labelText: label,
        labelStyle: TextStyle(fontSize: 12, color: AgC.textSecondary),
        isDense: true,
      );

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
      final r = await Future.wait<dynamic>([
        _api.mcpServers(),
        _api.mcpTools(),
        _api.mcpGetConfig(),
      ]);
      final servers = (r[0] as List<dynamic>?) ?? <dynamic>[];
      final tools = (r[1] as List<dynamic>?) ?? <dynamic>[];
      final cfg = (r[2] as Map<String, dynamic>?) ?? <String, dynamic>{};
      if (!mounted) return;
      setState(() {
        _servers = servers;
        _tools = tools;
        _disabled = ((cfg['disabled_tools'] as List?) ?? const <dynamic>[])
            .map((e) => e.toString())
            .toSet();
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
      backgroundColor: AgC.bg,
      appBar: AppBar(
        backgroundColor: AgC.bg,
        elevation: 0,
        iconTheme: IconThemeData(color: AgC.textPrimary),
        title: Text(tr('mcp_title'),
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: AgC.textPrimary)),
        actions: [
          IconButton(
            tooltip: tr('mcp_retry'),
            icon: Icon(Icons.refresh, color: AgC.textPrimary),
            onPressed: _loading
                ? null
                : () {
                    _load();
                  },
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(tr('mcp_load_error'),
                  style: TextStyle(fontSize: 14, color: AgC.errText)),
              const SizedBox(height: 8),
              Text(_error!,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: AgC.textSecondary)),
              const SizedBox(height: 16),
              ElevatedButton(
                  onPressed: () {
                    _load();
                  },
                  child: Text(tr('mcp_retry'))),
            ],
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: _platformNote(),
        ),
        _sectionHeader(
          tr('mcp_servers'),
          trailing: TextButton.icon(
            onPressed: () {
              _showAddDialog();
            },
            icon: const Icon(Icons.add, size: 16),
            label: Text(tr('mcp_add'), style: const TextStyle(fontSize: 12)),
          ),
        ),
        if (_servers.isEmpty) _empty(),
        ..._servers.map(_serverCard),
        _sectionHeader('${tr('mcp_tools')} · ${tr('mcp_enable')}'),
        if (_tools.isEmpty) _empty(),
        ..._tools.map(_toolTile),
      ],
    );
  }

  Widget _sectionHeader(String title, {Widget? trailing}) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 12, 6),
        child: Row(
          children: [
            Expanded(
              child: Text(title,
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AgC.textPrimary)),
            ),
            if (trailing != null) trailing,
          ],
        ),
      );

  Widget _empty() => Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Text(tr('mcp_empty'),
              style: TextStyle(fontSize: 12, color: AgC.textSecondary)),
        ),
      );

  /// Android 平台限制说明：info 图标 + 小字号 + 警告色，永久显示。
  Widget _platformNote() => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.info_outline, size: 16, color: Colors.orange),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                tr('mcp_stdio_note'),
                style: const TextStyle(
                    fontSize: 11, color: Colors.orange, height: 1.4),
              ),
            ),
          ],
        ),
      );

  Widget _serverCard(dynamic item) {
    final s = Map<String, dynamic>.from(item as Map);
    final name = (s['name'] ?? '').toString();
    final transport = (s['transport'] ?? 'stdio').toString();
    final command = (s['command'] ?? '').toString();
    final rawArgs = s['args'];
    final argsText = rawArgs is List
        ? rawArgs.map((e) => e.toString()).join(' ')
        : (rawArgs ?? '').toString();
    final url = (s['url'] ?? '').toString();
    final lines = <String>['${tr('mcp_transport')}: $transport'];
    if (transport == 'stdio') {
      final cmd =
          <String>[command, argsText].where((e) => e.isNotEmpty).join(' ');
      if (cmd.isNotEmpty) lines.add('${tr('mcp_command')}: $cmd');
    } else if (url.isNotEmpty) {
      lines.add('${tr('mcp_url')}: $url');
    }
    return Card(
      color: AgC.card,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AgC.textPrimary)),
                  const SizedBox(height: 4),
                  Text(lines.join('\n'),
                      style: TextStyle(
                          fontSize: 11, color: AgC.textSecondary)),
                ],
              ),
            ),
            IconButton(
              tooltip: tr('mcp_delete'),
              icon: Icon(Icons.delete_outline, color: AgC.errText),
              onPressed: () {
                _confirmDelete(name);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolTile(dynamic item) {
    final t = Map<String, dynamic>.from(item as Map);
    final fn = t['function'];
    final f = fn is Map ? Map<String, dynamic>.from(fn) : <String, dynamic>{};
    final name = (f['name'] ?? t['name'] ?? '').toString();
    final desc = (f['description'] ?? t['description'] ?? '').toString();
    return SwitchListTile(
      title: Text(name.isEmpty ? tr('mcp_empty') : name,
          style: TextStyle(fontSize: 13, color: AgC.textPrimary)),
      subtitle: desc.isEmpty
          ? null
          : Text(desc,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: AgC.textSecondary)),
      value: !_disabled.contains(name),
      onChanged: (v) {
        _toggleTool(name, v);
      },
    );
  }

  Future<void> _toggleTool(String name, bool enable) async {
    final before = Set<String>.from(_disabled);
    setState(() {
      if (enable) {
        _disabled.remove(name);
      } else {
        _disabled.add(name);
      }
    });
    try {
      await _api.mcpSetConfig({'disabled_tools': _disabled.toList()});
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _disabled = before;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(tr('mcp_failed'))));
    }
  }

  Future<void> _confirmDelete(String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AgC.card,
        title: Text(tr('mcp_confirm_delete'),
            style: TextStyle(fontSize: 15, color: AgC.textPrimary)),
        content: Text(name,
            style: TextStyle(fontSize: 13, color: AgC.textSecondary)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('mcp_cancel'))),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('mcp_delete'))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _api.mcpRemoveServer(name);
      if (!mounted) return;
      await _load();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(tr('mcp_failed'))));
    }
  }

  Future<void> _showAddDialog() async {
    final formKey = GlobalKey<FormState>();
    final nameCtrl = TextEditingController();
    final commandCtrl = TextEditingController();
    final argsCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    final headersCtrl = TextEditingController();
    var transport = 'sse';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dlgCtx, setDlg) => AlertDialog(
          backgroundColor: AgC.card,
          title: Text(tr('mcp_add'),
              style: TextStyle(fontSize: 15, color: AgC.textPrimary)),
          content: SingleChildScrollView(
            child: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFormField(
                    controller: nameCtrl,
                    style: _fieldStyle,
                    decoration: _dec(tr('mcp_name')),
                    validator: (v) => (v == null || v.trim().isEmpty)
                        ? tr('mcp_required')
                        : null,
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Text(tr('mcp_transport'),
                          style: TextStyle(
                              fontSize: 12, color: AgC.textSecondary)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: DropdownButton<String>(
                          value: transport,
                          isExpanded: true,
                          style: _fieldStyle,
                          items: const [
                            DropdownMenuItem<String>(
                                value: 'stdio', child: Text('stdio')),
                            DropdownMenuItem<String>(
                                value: 'sse', child: Text('sse')),
                          ],
                          onChanged: (v) {
                            setDlg(() {
                              transport = v ?? 'sse';
                            });
                          },
                        ),
                      ),
                    ],
                  ),
                  _platformNote(),
                  if (transport == 'stdio') ...[
                    TextField(
                        controller: commandCtrl,
                        style: _fieldStyle,
                        decoration: _dec(tr('mcp_command'))),
                    const SizedBox(height: 8),
                    TextField(
                        controller: argsCtrl,
                        style: _fieldStyle,
                        decoration: _dec(tr('mcp_args'))),
                  ] else ...[
                    TextField(
                        controller: urlCtrl,
                        style: _fieldStyle,
                        decoration: _dec(tr('mcp_url'))),
                    const SizedBox(height: 8),
                    TextField(
                        controller: headersCtrl,
                        style: _fieldStyle,
                        maxLines: 3,
                        decoration: _dec(tr('mcp_headers'))),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dlgCtx, false),
                child: Text(tr('mcp_cancel'))),
            TextButton(
                onPressed: () {
                  if (formKey.currentState?.validate() ?? false) {
                    Navigator.pop(dlgCtx, true);
                  }
                },
                child: Text(tr('mcp_save'))),
          ],
        ),
      ),
    );

    final name = nameCtrl.text.trim();
    final command = commandCtrl.text.trim();
    final argsText = argsCtrl.text.trim();
    final url = urlCtrl.text.trim();
    final headersText = headersCtrl.text;
    nameCtrl.dispose();
    commandCtrl.dispose();
    argsCtrl.dispose();
    urlCtrl.dispose();
    headersCtrl.dispose();
    if (ok != true) return;

    final headers = <String, String>{};
    for (final line in headersText.split('\n')) {
      final i = line.indexOf(':');
      if (i > 0) {
        headers[line.substring(0, i).trim()] = line.substring(i + 1).trim();
      }
    }
    final args = argsText
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final body = <String, dynamic>{
      'name': name,
      'transport': transport,
      if (transport == 'stdio') ...{
        'command': command,
        'args': args,
      } else ...{
        'url': url,
        'headers': headers,
      },
    };
    try {
      await _api.mcpAddServer(body);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(tr('mcp_saved'))));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(tr('mcp_failed'))));
    }
  }
}
