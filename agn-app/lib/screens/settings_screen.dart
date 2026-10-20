/// AGN settings screen — editable config with save support.
import 'package:flutter/material.dart';
import '../services/agn_api.dart';
import 'key_status_screen.dart';

class SettingsScreen extends StatefulWidget {
  final AgnApi api;
  const SettingsScreen({super.key, required this.api});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Map<String, dynamic>? _config;
  Map<String, dynamic>? _gateway;
  List<dynamic>? _models;
  String? _error;
  bool _loading = true;
  bool _saving = false;

  // Controllers for editable fields
  late TextEditingController _modelController;
  late TextEditingController _contextLengthController;
  late TextEditingController _systemPromptController;
  String _selectedTheme = 'dark';
  String _selectedPermission = 'fullaccess';
  bool _autoCompress = true;
  bool _enterToSend = true;
  bool _showTokenStats = true;

  @override
  void initState() {
    super.initState();
    _modelController = TextEditingController();
    _contextLengthController = TextEditingController();
    _systemPromptController = TextEditingController();
    _load();
  }

  @override
  void dispose() {
    _modelController.dispose();
    _contextLengthController.dispose();
    _systemPromptController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final cfg = await widget.api.getConfig();
      final gw = await widget.api.getGateway();
      final models = await widget.api.getModels();
      if (mounted) {
        _config = cfg;
        _gateway = gw;
        _models = models;
        // Initialize controllers from config
        _modelController.text = cfg['agent']?['selected_model'] ?? '';
        _contextLengthController.text =
            (cfg['agent']?['global_context_length'] ?? 32768).toString();
        _systemPromptController.text =
            cfg['agent']?['system_prompt'] ?? '';
        _selectedTheme = cfg['general']?['theme'] ?? 'dark';
        _selectedPermission = cfg['general']?['permission'] ?? 'fullaccess';
        _autoCompress = cfg['agent']?['auto_compress']?['enabled'] ?? true;
        _enterToSend = cfg['general']?['enter_to_send'] ?? true;
        _showTokenStats = cfg['general']?['show_token_stats'] ?? true;
        setState(() {
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _save() async {
    if (_config == null) return;
    setState(() => _saving = true);
    try {
      final cfg = Map<String, dynamic>.from(_config!);
      cfg['general'] = {
        'theme': _selectedTheme,
        'permission': _selectedPermission,
        'enter_to_send': _enterToSend,
        'show_token_stats': _showTokenStats,
      };
      cfg['agent'] = {
        ...?cfg['agent'] as Map<String, dynamic>?,
        'selected_model': _modelController.text,
        'global_context_length': int.tryParse(_contextLengthController.text) ?? 32768,
        'system_prompt': _systemPromptController.text,
        'auto_compress': {
          ...?cfg['agent']?['auto_compress'] as Map<String, dynamic>?,
          'enabled': _autoCompress,
        },
      };
      await widget.api.updateConfig(cfg);
      _config = cfg;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('设置已保存'), duration: Duration(seconds: 2)),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存失败: $e'), backgroundColor: Colors.red),
        );
      }
    }
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('设置'),
        actions: [
          if (!_loading && _error == null)
            IconButton(
              icon: _saving
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.save),
              onPressed: _saving ? null : _save,
            ),
          if (!_loading && _error == null)
            IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.cloud_off, size: 48),
                      const SizedBox(height: 16),
                      Text('加载失败', style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 8),
                      Text(_error!, style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
                      const SizedBox(height: 16),
                      ElevatedButton(onPressed: _load, child: const Text('重试')),
                    ],
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    // === General Settings ===
                    _sectionTitle('通用'),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Theme selector
                            Row(
                              children: [
                                const Text('主题'),
                                const Spacer(),
                                DropdownButton<String>(
                                  value: _selectedTheme,
                                  items: const [
                                    DropdownMenuItem(value: 'dark', child: Text('深色')),
                                    DropdownMenuItem(value: 'light', child: Text('浅色')),
                                    DropdownMenuItem(value: 'oled', child: Text('OLED')),
                                  ],
                                  onChanged: (v) => setState(() => _selectedTheme = v ?? 'dark'),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            // Permission selector
                            Row(
                              children: [
                                const Text('权限'),
                                const Spacer(),
                                DropdownButton<String>(
                                  value: _selectedPermission,
                                  items: const [
                                    DropdownMenuItem(value: 'normal', child: Text('普通')),
                                    DropdownMenuItem(value: 'fullaccess', child: Text('完全访问')),
                                    DropdownMenuItem(value: 'workspace', child: Text('工作区')),
                                    DropdownMenuItem(value: 'chat', child: Text('聊天+完全')),
                                  ],
                                  onChanged: (v) => setState(() => _selectedPermission = v ?? 'fullaccess'),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            SwitchListTile(
                              title: const Text('回车发送'),
                              value: _enterToSend,
                              onChanged: (v) => setState(() => _enterToSend = v),
                              dense: true,
                            ),
                            SwitchListTile(
                              title: const Text('显示Token统计'),
                              value: _showTokenStats,
                              onChanged: (v) => setState(() => _showTokenStats = v),
                              dense: true,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // === Agent Settings ===
                    _sectionTitle('Agent'),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Model selector (dropdown from available models + free text)
                            if (_models != null && _models!.isNotEmpty)
                              Row(
                                children: [
                                  const Text('模型'),
                                  const Spacer(),
                                  Flexible(
                                    child: DropdownButton<String>(
                                      value: _modelController.text.isEmpty ? null : _modelController.text,
                                      hint: const Text('选择模型'),
                                      isExpanded: true,
                                      items: _models!.map<DropdownMenuItem<String>>((m) {
                                        return DropdownMenuItem<String>(
                                          value: m.id as String,
                                          child: Text('${m.id} (${m.provider})', overflow: TextOverflow.ellipsis),
                                        );
                                      }).toList(),
                                      onChanged: (v) => setState(() => _modelController.text = v ?? ''),
                                    ),
                                  ),
                                ],
                              )
                            else
                              TextField(
                                controller: _modelController,
                                decoration: const InputDecoration(labelText: '模型ID', hintText: '如 gpt-4o'),
                              ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _contextLengthController,
                              decoration: const InputDecoration(
                                labelText: '上下文长度',
                                hintText: '32768',
                                keyboardType: TextInputType.number,
                              ),
                              keyboardType: TextInputType.number,
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _systemPromptController,
                              decoration: const InputDecoration(
                                labelText: '系统提示词',
                                hintText: 'You are a helpful AI assistant...',
                                alignLabelWithHint: true,
                              ),
                              maxLines: 3,
                            ),
                            const SizedBox(height: 12),
                            SwitchListTile(
                              title: const Text('自动压缩上下文'),
                              value: _autoCompress,
                              onChanged: (v) => setState(() => _autoCompress = v),
                              dense: true,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // === Gateway ===
                    _sectionTitle('网关'),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Text('提供商'),
                                const Spacer(),
                                Text('${(_gateway?['providers'] as List?)?.length ?? 0} 个'),
                              ],
                            ),
                            const SizedBox(height: 8),
                            if (_gateway?['providers'] != null)
                              ...((_gateway!['providers'] as List).map<Widget>((p) {
                                return ListTile(
                                  dense: true,
                                  leading: const Icon(Icons.dns, size: 20),
                                  title: Text(p['name'] ?? 'Unknown'),
                                  subtitle: Text('${p['keys']?.length ?? 0} keys · ${p['models']?.length ?? 0} models'),
                                );
                              })),
                            const SizedBox(height: 8),
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                icon: const Icon(Icons.vpn_key, size: 18),
                                label: const Text('API Key 状态'),
                                onPressed: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(builder: (_) => KeyStatusScreen(api: widget.api)),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // === Server ===
                    _sectionTitle('服务端'),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('API端口: ${_config!['server']?['api_port'] ?? 11828}'),
                  Text('WebUI端口: ${_config!['server']?['webui_port'] ?? 11829}'),
                            Text('本地启动: ${_config!['server']?['start_local'] ?? true}'),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 32),
                  ],
                ),
    );
  }

  Widget _sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
    );
  }
}