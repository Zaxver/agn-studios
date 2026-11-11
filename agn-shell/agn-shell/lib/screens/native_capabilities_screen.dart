/// v1.4.29 原生能力矩阵页（前端子任务 4）。
///
/// 只做「诚实展示」：读取 capabilitySummary() 的 capabilities 列表，按 P1 / B
/// 两组分区渲染能力卡片、状态徽标、所需权限与 Rust 原语 op，并提供「重新探测」
/// 按钮调用 loadProbe。数据与探测均通过构造注入，不直接依赖 AgnApi / 网络 /
/// 平台通道，便于 widget 测试注入假数据。
///
/// G7：状态文本只用「原语已就绪 / 骨架已接线 / 需权限 / 需真机」，
/// 绝不出现「已完成 / 已实现 / ✅」；顶部红色 disclaimer 明确「需真机授权、
/// 不代表已实现」。
library;

import 'dart:convert';

import 'package:flutter/material.dart';

import '../l10n/native_strings.dart';

typedef NativeSummaryLoader = Future<Map<String, dynamic>> Function();

class NativeCapabilitiesScreen extends StatefulWidget {
  final NativeSummaryLoader loadSummary;
  final NativeSummaryLoader loadProbe;

  const NativeCapabilitiesScreen({
    super.key,
    required this.loadSummary,
    required this.loadProbe,
  });

  @override
  State<NativeCapabilitiesScreen> createState() =>
      _NativeCapabilitiesScreenState();
}

class _NativeCapabilitiesScreenState
    extends State<NativeCapabilitiesScreen> {
  Map<String, dynamic>? _summary;
  bool _loading = true;
  String? _loadError;

  bool _probing = false;
  Map<String, dynamic>? _probeResult;
  String? _probeError;

  @override
  void initState() {
    super.initState();
    _loadSummary();
  }

  Future<void> _loadSummary() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final s = await widget.loadSummary();
      if (!mounted) return;
      setState(() {
        _summary = s;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _probe() async {
    if (_probing) return;
    setState(() {
      _probing = true;
      _probeError = null;
    });
    try {
      final r = await widget.loadProbe();
      if (!mounted) return;
      setState(() {
        _probeResult = r;
        _probing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _probeError = e.toString();
        _probing = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(ns('原生能力矩阵')),
        actions: <Widget>[
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Center(
              child: _probing
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : TextButton(
                      key: const Key('native_probe_button'),
                      onPressed: _probe,
                      child: Text(ns('重新探测')),
                    ),
            ),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const CircularProgressIndicator(),
            const SizedBox(height: 12),
            Text(ns('正在加载能力矩阵…')),
          ],
        ),
      );
    }
    if (_loadError != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(Icons.error_outline, color: Colors.red, size: 40),
              const SizedBox(height: 12),
              Text(ns('能力数据加载失败'),
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Text(_loadError!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12, color: Colors.grey)),
              const SizedBox(height: 16),
              ElevatedButton(
                key: const Key('native_retry_button'),
                onPressed: _loadSummary,
                child: Text(ns('重试')),
              ),
            ],
          ),
        ),
      );
    }
    return _buildContent();
  }

  Widget _buildContent() {
    final caps = _capabilities();
    final p1 = caps.where((c) => _str(c['group']) == 'P1').toList();
    final b = caps.where((c) => _str(c['group']) != 'P1').toList();
    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildDisclaimer(),
          const SizedBox(height: 12),
          _buildProbeResult(),
          _buildGroup(ns('P1 组能力'), p1),
          const SizedBox(height: 12),
          _buildGroup(ns('B 类组能力'), b),
        ],
      ),
    );
  }

  Widget _buildDisclaimer() {
    final backend = _str(_summary?['disclaimer']);
    return Container(
      key: const Key('native_disclaimer'),
      padding: const EdgeInsets.all(14),
      decoration: const BoxDecoration(
        color: Color(0xFFD32F2F),
        borderRadius: BorderRadius.all(Radius.circular(10)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Icon(Icons.warning_amber_rounded,
              color: Colors.white, size: 28),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  ns('本页为能力骨架状态，系统级执行需真机授权，不代表已实现'),
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      height: 1.35),
                ),
                if (backend.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    '${ns('后端说明')}：$backend',
                    style: const TextStyle(
                        color: Color(0xFFFFEBEE), fontSize: 11, height: 1.3),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProbeResult() {
    if (_probing) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(
          children: <Widget>[
            const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 8),
            Text(ns('探测中…')),
          ],
        ),
      );
    }
    if (_probeError != null) {
      return Container(
        key: const Key('native_probe_error'),
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(10),
        decoration: const BoxDecoration(
          color: Color(0xFFFFF3E0),
          borderRadius: BorderRadius.all(Radius.circular(8)),
          border: Border.fromBorderSide(BorderSide(color: Colors.orange)),
        ),
        child: Text('${ns('探测失败')}: $_probeError',
            style: const TextStyle(fontSize: 12, color: Color(0xFFE65100))),
      );
    }
    if (_probeResult == null) {
      return const SizedBox.shrink();
    }
    return Container(
      key: const Key('native_probe_result'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(10),
      decoration: const BoxDecoration(
        color: Color(0xFFECEFF1),
        borderRadius: BorderRadius.all(Radius.circular(8)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(ns('探测结果'),
              style: const TextStyle(
                  fontWeight: FontWeight.bold, fontSize: 13)),
          const SizedBox(height: 4),
          Text(
            jsonEncode(_probeResult),
            style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
          ),
        ],
      ),
    );
  }

  Widget _buildGroup(String label, List<Map<String, dynamic>> items) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            const Icon(Icons.label_outline, size: 18, color: Colors.blueGrey),
            const SizedBox(width: 6),
            Expanded(
              child: Text('$label（${items.length}）',
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.bold)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(ns('暂无能力条目'),
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
          )
        else
          ...<Widget>[for (final c in items) _buildCard(c)],
      ],
    );
  }

  Widget _buildCard(Map<String, dynamic> c) {
    final status = _str(c['status']);
    final perms = _strList(c['requiredPermissions']);
    final ops = _strList(c['rustOps']);
    final notes = _str(c['notes']);
    final title = _str(c['title']);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Expanded(
                  child: Text(
                    title.isEmpty ? _str(c['id']) : title,
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(width: 8),
                _statusBadge(status),
              ],
            ),
            const SizedBox(height: 4),
            Text('${ns('能力 ID')}: ${_str(c['id'])}',
                style: const TextStyle(fontSize: 11, color: Colors.grey)),
            const SizedBox(height: 8),
            _infoRow(ns('所需权限'), perms),
            _infoRow(ns('Rust 原语 op'), ops),
            if (notes.isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Text('${ns('说明')}：$notes',
                  style:
                      const TextStyle(fontSize: 12, color: Colors.black54)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _infoRow(String label, List<String> values) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(label,
              style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: Colors.blueGrey)),
          const SizedBox(height: 4),
          if (values.isEmpty)
            Text(ns('无'),
                style: const TextStyle(fontSize: 11, color: Colors.grey))
          else
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                for (final v in values)
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 7, vertical: 3),
                    decoration: const BoxDecoration(
                      color: Color(0xFFECEFF1),
                      borderRadius: BorderRadius.all(Radius.circular(6)),
                    ),
                    child: Text(v, style: const TextStyle(fontSize: 11)),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _statusBadge(String status) {
    final style = _statusStyle(status);
    return Container(
      key: Key('native_status_$status'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: style.color,
        borderRadius: const BorderRadius.all(Radius.circular(10)),
      ),
      child: Text(
        style.label,
        style: const TextStyle(
            color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
      ),
    );
  }

  List<Map<String, dynamic>> _capabilities() {
    final raw = _summary?['capabilities'];
    if (raw is! List) return <Map<String, dynamic>>[];
    return <Map<String, dynamic>>[
      for (final e in raw)
        if (e is Map) Map<String, dynamic>.from(e),
    ];
  }
}

String _str(dynamic v) => v == null ? '' : v.toString();

List<String> _strList(dynamic v) =>
    v is List ? <String>[for (final e in v) _str(e)] : <String>[];

({String label, Color color}) _statusStyle(String status) {
  switch (status) {
    case 'primitive_ready':
      return (label: ns('原语已就绪'), color: const Color(0xFF00897B));
    case 'skeleton':
      return (label: ns('骨架已接线'), color: const Color(0xFFEF6C00));
    case 'needs_permission':
      return (label: ns('需权限'), color: const Color(0xFFC62828));
    // needs_device 与任何未知状态一律按「需真机」保守兜底，绝不冒充完成。
    default:
      return (label: ns('需真机'), color: const Color(0xFF546E7A));
  }
}
