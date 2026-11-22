// v1.4.27 新增：单工具试跑面板。
// 只做本地组装与展示：工具名下拉 + 参数 JSON 文本框 + 运行按钮 + 结果区。
// 真实执行通过 onRun 回调交给调用方接后端，本页绝不自己发 HTTP、绝不伪造结果。
// JSON 非法明确报错；执行失败显示错误与重试，不吞错。
library;

import 'dart:convert';

import 'package:flutter/material.dart';

import '../l10n/app_strings.dart' show AgnStrings;
import '../l10n/app_strings_extra.dart' show toolsTr;

/// 与后端 agent_tools.dart advancedToolSchemas() 的工具名保持一致。
const List<String> kTesterToolNames = <String>[
  'deep_research',
  'cite_text',
  'memory_candidates',
  'consolidate_memories',
  'chunk_document',
  'render_chart',
  // v1.4.34 审计 L9（batch37）：图表卡片工具（后端 chart_tool.dart）。
  'chart_display',
  'calendar_info',
  'ask_user_card',
  'share_provider_config',
  'project_template',
  'git_status_hint',
  'mode_injection',
  'time_info',
];

class ToolTesterScreen extends StatefulWidget {
  const ToolTesterScreen({super.key, required this.onRun});

  /// 由调用方接真实后端；返回给模型/页面的文本结果。
  final Future<String> Function(String tool, Map<String, dynamic> args) onRun;

  @override
  State<ToolTesterScreen> createState() => _ToolTesterScreenState();
}

class _ToolTesterScreenState extends State<ToolTesterScreen> {
  late final TextEditingController _argsController;
  String _tool = kTesterToolNames.first;
  bool _running = false;
  String? _result;
  String? _error;

  @override
  void initState() {
    super.initState();
    _argsController = TextEditingController(text: '{}');
  }

  @override
  void dispose() {
    _argsController.dispose();
    super.dispose();
  }

  String tr(String key) => toolsTr(key, AgnStrings.locale);

  Future<void> _run() async {
    final raw = _argsController.text.trim();
    Map<String, dynamic> args;
    try {
      final dynamic decoded = jsonDecode(raw.isEmpty ? '{}' : raw);
      if (decoded is! Map) {
        setState(() {
          _error = tr('tools_invalid_json');
          _result = null;
        });
        return;
      }
      args = Map<String, dynamic>.from(decoded);
    } catch (e) {
      setState(() {
        _error = '${tr('tools_invalid_json')}: $e';
        _result = null;
      });
      return;
    }
    setState(() {
      _running = true;
      _error = null;
      _result = null;
    });
    try {
      final out = await widget.onRun(_tool, args);
      if (!mounted) return;
      setState(() {
        _running = false;
        _result = out;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _error = '${tr('tools_error')}: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(tr('tools_title'))),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(tr('tools_local_note'),
                  style: TextStyle(fontSize: 12, color: Colors.grey[700])),
              const SizedBox(height: 16),
              Text(tr('tools_select_tool'),
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.bold)),
              DropdownButton<String>(
                value: _tool,
                isExpanded: true,
                items: <DropdownMenuItem<String>>[
                  for (final t in kTesterToolNames)
                    DropdownMenuItem<String>(value: t, child: Text(t)),
                ],
                onChanged: _running
                    ? null
                    : (String? v) {
                        if (v != null) setState(() => _tool = v);
                      },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _argsController,
                maxLines: 6,
                enabled: !_running,
                decoration: InputDecoration(
                  labelText: '${tr('tools_args_json')} · ${tr('tools_args_hint')}',
                  border: const OutlineInputBorder(),
                ),
                style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: <Widget>[
                  ElevatedButton.icon(
                    onPressed: _running ? null : _run,
                    icon: const Icon(Icons.play_arrow),
                    label: Text(tr('tools_run')),
                  ),
                  OutlinedButton(
                    onPressed: _running
                        ? null
                        : () => setState(() {
                              _result = null;
                              _error = null;
                              _argsController.text = '{}';
                            }),
                    child: Text(tr('tools_clear')),
                  ),
                  if (_error != null)
                    TextButton.icon(
                      onPressed: _running ? null : _run,
                      icon: const Icon(Icons.refresh),
                      label: Text(tr('tools_retry')),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Text(tr('tools_result'),
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                constraints: const BoxConstraints(minHeight: 96),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.grey),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: _resultArea(),
              ),
              const SizedBox(height: 12),
              Text(tr('tools_disclaimer'),
                  style: TextStyle(fontSize: 11, color: Colors.grey[600])),
            ],
          ),
        ),
      ),
    );
  }

  Widget _resultArea() {
    if (_running) {
      return Row(
        children: <Widget>[
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 8),
          Text(tr('tools_running')),
        ],
      );
    }
    if (_error != null) {
      return SelectableText(_error!,
          style: TextStyle(fontSize: 12, color: Colors.red[700]));
    }
    if (_result == null) {
      return Text(tr('tools_empty_result'),
          style: TextStyle(fontSize: 12, color: Colors.grey[600]));
    }
    return SelectableText(_result!,
        style: const TextStyle(fontSize: 12, fontFamily: 'monospace'));
  }
}
