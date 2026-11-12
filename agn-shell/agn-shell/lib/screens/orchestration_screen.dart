/// v1.4.30「会话编排与创作」页 —— 并行对话 / 多角色群聊 / 角色卡 / 代码 Diff。
///
/// 四段全部**真实调用后端 REST**（AgnApi 的 v30 方法），失败如实显示，
/// 绝不本地伪造结果（G7）。文案走独立词条 os()，不接全局 tr()，
/// 避免触发主字典 i18n 断言（历史多次因此返工）。
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../l10n/orchestration_strings.dart' show os;
import '../services/agn_api.dart' show AgnApi;

class OrchestrationScreen extends StatefulWidget {
  final AgnApi api;
  const OrchestrationScreen({super.key, required this.api});

  @override
  State<OrchestrationScreen> createState() => _OrchestrationScreenState();
}

class _OrchestrationScreenState extends State<OrchestrationScreen> {
  // —— 并行任务 ——
  Map<String, dynamic> _parallel = <String, dynamic>{};
  String _parallelErr = '';
  bool _parallelBusy = false;
  final _maxCtrl = TextEditingController(text: '3');

  // —— 群聊 ——
  final _roomIdCtrl = TextEditingController();
  final _membersCtrl = TextEditingController();
  final _lastTextCtrl = TextEditingController();
  final _msgMemberCtrl = TextEditingController();
  final _msgContentCtrl = TextEditingController();
  String _policy = 'roundRobin';
  Map<String, dynamic> _rooms = <String, dynamic>{};
  String _groupResult = '';
  String _groupErr = '';

  // —— 角色卡 ——
  final _ideaCtrl = TextEditingController();
  final _draftCtrl = TextEditingController();
  String _cardResult = '';
  String _cardErr = '';

  // —— 代码 Diff ——
  final _aCtrl = TextEditingController();
  final _bCtrl = TextEditingController();
  final _ctxCtrl = TextEditingController(text: '3');
  String _diffResult = '';
  String _diffErr = '';

  @override
  void initState() {
    super.initState();
    _loadParallel();
    _loadRooms();
  }

  @override
  void dispose() {
    for (final c in <TextEditingController>[
      _maxCtrl,
      _roomIdCtrl,
      _membersCtrl,
      _lastTextCtrl,
      _msgMemberCtrl,
      _msgContentCtrl,
      _ideaCtrl,
      _draftCtrl,
      _aCtrl,
      _bCtrl,
      _ctxCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  String _pretty(Object? v) {
    try {
      return const JsonEncoder.withIndent('  ').convert(v);
    } catch (_) {
      return v.toString();
    }
  }

  Future<T?> _guard<T>(Future<T> Function() run, void Function(String) onErr,
      {void Function()? busy}) async {
    busy?.call();
    try {
      return await run();
    } catch (e) {
      onErr(e.toString());
      return null;
    } finally {
      if (mounted) setState(() {});
    }
  }

  // ==================== 并行任务 ====================

  Future<void> _loadParallel() async {
    setState(() => _parallelBusy = true);
    final r = await _guard<Map<String, dynamic>>(
      () => widget.api.parallelSummaryV30(),
      (e) => _parallelErr = e,
    );
    if (r != null) {
      _parallel = r;
      _parallelErr = '';
      _maxCtrl.text = (r['max_concurrent'] ?? 3).toString();
    }
    _parallelBusy = false;
    if (mounted) setState(() {});
  }

  Future<void> _setMax() async {
    final n = int.tryParse(_maxCtrl.text.trim());
    if (n == null) {
      setState(() => _parallelErr = os('并发上限') + ' 需为 1..8 整数');
      return;
    }
    final r = await _guard<Map<String, dynamic>>(
      () => widget.api.setParallelConfigV30(n),
      (e) => _parallelErr = e,
    );
    if (r != null) {
      setState(() => _parallelErr =
          r['ok'] == true ? os('上限已更新') : (r['note'] ?? os('请求失败')).toString());
      await _loadParallel();
    }
  }

  Future<void> _cancelTask(String id) async {
    final r = await _guard<Map<String, dynamic>>(
      () => widget.api.parallelCancelV30(id),
      (e) => _parallelErr = e,
    );
    if (r != null) {
      setState(() => _parallelErr = r['ok'] == true
          ? os('已置为取消中')
          : (r['error'] ?? os('请求失败')).toString());
      await _loadParallel();
    }
  }

  Widget _parallelTab() {
    final tasks = (_parallel['tasks'] is List)
        ? (_parallel['tasks'] as List).whereType<Map>().toList()
        : <Map>[];
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        _banner(os('纯软件能力') + ' · ' + os('系统级真执行 / OAuth / SSH / 浏览器 Agent / JS 引擎仍需真机或后续期')),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: Text(
                '${os('任务总数')}: ${_parallel['total'] ?? 0}   ${os('活跃任务')}: ${_parallel['active'] ?? 0}   ${os('并发上限')}: ${_parallel['max_concurrent'] ?? 3}',
                style: const TextStyle(fontSize: 12)),
          ),
          IconButton(
              key: const Key('orchestration_parallel_refresh'),
              onPressed: _parallelBusy ? null : _loadParallel,
              icon: const Icon(Icons.refresh, size: 20)),
        ]),
        if (_parallelBusy) const LinearProgressIndicator(minHeight: 2),
        const SizedBox(height: 8),
        Row(children: [
          SizedBox(
            width: 72,
            child: TextField(
              key: const Key('orchestration_max_concurrent'),
              controller: _maxCtrl,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                  isDense: true,
                  labelText: os('并发上限'),
                  border: const OutlineInputBorder()),
            ),
          ),
          const SizedBox(width: 8),
          ElevatedButton(
              key: const Key('orchestration_set_max'),
              onPressed: _setMax,
              child: Text(os('调整'))),
        ]),
        if (_parallelErr.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_parallelErr,
                style: TextStyle(fontSize: 12, color: Colors.red[400])),
          ),
        const SizedBox(height: 12),
        if (tasks.isEmpty)
          Padding(
            padding: const EdgeInsets.all(20),
            child: Center(
                child: Text(os('暂无并行任务'),
                    style: const TextStyle(fontSize: 12, color: Colors.grey))),
          )
        else
          ...tasks.map((t) {
            final m = Map<String, dynamic>.from(t);
            final state = (m['state'] ?? '').toString();
            final id = (m['conv_id'] ?? '').toString();
            return Card(
              child: ListTile(
                dense: true,
                title: Text(id.isEmpty ? '(无会话 id)' : id,
                    style: const TextStyle(fontSize: 12)),
                subtitle: Text(
                    '${os(_stateLabel(state))} · ${m['model'] ?? ''} · ${m['age_ms'] ?? 0} ms',
                    style: const TextStyle(fontSize: 11)),
                trailing: state == 'running' || state == 'queued'
                    ? IconButton(
                        key: Key('orchestration_cancel_$id'),
                        icon: const Icon(Icons.stop_circle_outlined, size: 18),
                        onPressed: () => _cancelTask(id))
                    : null,
              ),
            );
          }),
      ],
    );
  }

  String _stateLabel(String s) {
    switch (s) {
      case 'running':
        return '运行中';
      case 'cancelling':
        return '取消中';
      case 'done':
        return '已完成';
      case 'failed':
        return '失败';
      case 'queued':
        return '排队中';
      default:
        return s;
    }
  }

  // ==================== 群聊 ====================

  Future<void> _loadRooms() async {
    final r = await _guard<Map<String, dynamic>>(
      () => widget.api.groupRoomsV30(),
      (e) => _groupErr = e,
    );
    if (r != null) _rooms = r;
    if (mounted) setState(() {});
  }

  List<Map<String, dynamic>> _parseMembers() {
    final out = <Map<String, dynamic>>[];
    for (final line in _membersCtrl.text.split('\n')) {
      final s = line.trim();
      if (s.isEmpty) continue;
      final parts = s.split('|');
      final id = parts[0].trim();
      final name = parts.length > 1 ? parts[1].trim() : id;
      if (id.isEmpty) continue;
      out.add(<String, dynamic>{'id': id, 'name': name, 'persona': ''});
    }
    return out;
  }

  Future<void> _createRoom() async {
    final id = _roomIdCtrl.text.trim();
    final members = _parseMembers();
    if (id.isEmpty || members.isEmpty) {
      setState(() => _groupErr = os('房间 ID') + ' / ' + os('成员（每行 一个，格式 id|名称）') + ' 必填');
      return;
    }
    final r = await _guard<Map<String, dynamic>>(
      () => widget.api.groupCreateV30(id, members, policy: _policy),
      (e) => _groupErr = e,
    );
    if (r != null) {
      _groupErr = '';
      _groupResult = _pretty(r);
      await _loadRooms();
    }
    if (mounted) setState(() {});
  }

  Future<void> _nextTurn() async {
    final id = _roomIdCtrl.text.trim();
    if (id.isEmpty) {
      setState(() => _groupErr = os('房间 ID') + ' 必填');
      return;
    }
    final r = await _guard<Map<String, dynamic>>(
      () => widget.api.groupTurnV30(id, lastText: _lastTextCtrl.text),
      (e) => _groupErr = e,
    );
    if (r != null) {
      _groupErr = '';
      _groupResult = _pretty(r);
    }
    if (mounted) setState(() {});
  }

  Future<void> _mentions() async {
    final r = await _guard<Map<String, dynamic>>(
      () => widget.api.groupMentionsV30(_lastTextCtrl.text),
      (e) => _groupErr = e,
    );
    if (r != null) {
      _groupErr = '';
      _groupResult = _pretty(r);
    }
    if (mounted) setState(() {});
  }

  Future<void> _pushMessage() async {
    final id = _roomIdCtrl.text.trim();
    if (id.isEmpty) {
      setState(() => _groupErr = os('房间 ID') + ' 必填');
      return;
    }
    final r = await _guard<Map<String, dynamic>>(
      () => widget.api.groupMessageV30(id, <String, dynamic>{
        'member_id': _msgMemberCtrl.text.trim(),
        'content': _msgContentCtrl.text,
        'role': 'assistant',
      }),
      (e) => _groupErr = e,
    );
    if (r != null) {
      _groupErr = '';
      _groupResult = _pretty(r);
      await _loadRooms();
    }
    if (mounted) setState(() {});
  }

  Widget _groupTab() {
    final list = (_rooms['rooms'] is List)
        ? (_rooms['rooms'] as List).whereType<Map>().toList()
        : <Map>[];
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        _field(_roomIdCtrl, os('房间 ID'), key: const Key('orchestration_room_id')),
        const SizedBox(height: 8),
        _field(_membersCtrl, os('成员（每行 一个，格式 id|名称）'),
            key: const Key('orchestration_members'), maxLines: 3),
        const SizedBox(height: 8),
        Row(children: [
          Text(os('调度策略') + '：', style: const TextStyle(fontSize: 12)),
          DropdownButton<String>(
            key: const Key('orchestration_policy'),
            value: _policy,
            items: <DropdownMenuItem<String>>[
              DropdownMenuItem(value: 'roundRobin', child: Text(os('轮转'))),
              DropdownMenuItem(value: 'mentionFirst', child: Text(os('@ 优先'))),
              DropdownMenuItem(value: 'random', child: Text(os('随机'))),
            ],
            onChanged: (v) => setState(() => _policy = v ?? 'roundRobin'),
          ),
          const SizedBox(width: 12),
          ElevatedButton(
              key: const Key('orchestration_create_room'),
              onPressed: _createRoom,
              child: Text(os('创建房间'))),
        ]),
        const SizedBox(height: 8),
        _field(_lastTextCtrl, os('最后一条消息（可含 @成员）'),
            key: const Key('orchestration_last_text')),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          ElevatedButton(
              key: const Key('orchestration_next_turn'),
              onPressed: _nextTurn,
              child: Text(os('选下一位'))),
          OutlinedButton(
              onPressed: _mentions, child: Text(os('解析提及'))),
          OutlinedButton(
              onPressed: _loadRooms, child: Text(os('房间列表'))),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          SizedBox(
              width: 110,
              child: _field(_msgMemberCtrl, os('成员 ID'),
                  key: const Key('orchestration_msg_member'))),
          const SizedBox(width: 8),
          Expanded(
              child: _field(_msgContentCtrl, os('内容'),
                  key: const Key('orchestration_msg_content'))),
          IconButton(
              key: const Key('orchestration_push_message'),
              onPressed: _pushMessage,
              icon: const Icon(Icons.send, size: 18)),
        ]),
        if (_groupErr.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_groupErr,
                style: TextStyle(fontSize: 12, color: Colors.red[400])),
          ),
        const SizedBox(height: 10),
        _resultCard(_groupResult, os('独立历史')),
        const SizedBox(height: 10),
        if (list.isEmpty)
          Text(os('暂无房间'),
              style: const TextStyle(fontSize: 12, color: Colors.grey))
        else
          ...list.map((r) {
            final m = Map<String, dynamic>.from(r);
            return Card(
              child: ListTile(
                dense: true,
                title: Text('${m['id'] ?? ''}',
                    style: const TextStyle(fontSize: 12)),
                subtitle: Text(
                    '${os('调度策略')}: ${m['policy'] ?? ''} · ${(m['history'] is List) ? (m['history'] as List).length : 0} 条',
                    style: const TextStyle(fontSize: 11)),
              ),
            );
          }),
      ],
    );
  }

  // ==================== 角色卡 ====================

  Future<void> _cardPrompt() async {
    final r = await _guard<Map<String, dynamic>>(
      () => widget.api.cardPromptV30(_ideaCtrl.text),
      (e) => _cardErr = e,
    );
    if (r != null) {
      _cardErr = '';
      _cardResult = _pretty(r);
    }
    if (mounted) setState(() {});
  }

  Future<void> _cardParse() async {
    final r = await _guard<Map<String, dynamic>>(
      () => widget.api.cardParseV30(_draftCtrl.text),
      (e) => _cardErr = e,
    );
    if (r != null) {
      _cardErr = '';
      _cardResult = _pretty(r);
    }
    if (mounted) setState(() {});
  }

  Widget _cardTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _banner(os('本版只交付结构化层，AI 真生成需上游 Key，绝不伪造卡片内容')),
          const SizedBox(height: 10),
          _field(_ideaCtrl, os('角色设定（一句话）'),
              key: const Key('orchestration_card_idea')),
          const SizedBox(height: 8),
          ElevatedButton(
              key: const Key('orchestration_card_prompt'),
              onPressed: _cardPrompt,
              child: Text(os('生成结构化 Prompt'))),
          const SizedBox(height: 12),
          _field(_draftCtrl, os('模型输出 / JSON 草稿'),
              key: const Key('orchestration_card_draft'), maxLines: 6),
          const SizedBox(height: 8),
          ElevatedButton(
              key: const Key('orchestration_card_parse'),
              onPressed: _cardParse,
              child: Text(os('解析并校验'))),
          if (_cardErr.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(_cardErr,
                  style: TextStyle(fontSize: 12, color: Colors.red[400])),
            ),
          const SizedBox(height: 10),
          _resultCard(_cardResult, os('校验结果')),
        ],
      );

  // ==================== 代码 Diff ====================

  Future<void> _diff(String op) async {
    final payload = <String, dynamic>{
      'a': _aCtrl.text,
      'b': _bCtrl.text,
      'context': int.tryParse(_ctxCtrl.text.trim()) ?? 3,
    };
    final r = await _guard<Map<String, dynamic>>(
      () => widget.api.codeDiffV30(op, payload),
      (e) => _diffErr = '${os('请求失败')}: $e',
    );
    if (r != null) {
      _diffResult = _pretty(r);
      _diffErr = r['ok'] == true
          ? ''
          : '${os('Rust 引擎')}: ${r['engine'] ?? 'dart-fallback'} · '
              '${(r['result'] is Map ? (r['result'] as Map)['error'] : null) ?? os('请求失败')}';
    }
    if (mounted) setState(() {});
  }

  Widget _diffTab() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          _banner(os('Rust 引擎') + ' · agn_native_dispatch（.so 缺失时如实降级，不伪造结果）'),
          const SizedBox(height: 10),
          _field(_aCtrl, os('旧文本 A'),
              key: const Key('orchestration_diff_a'), maxLines: 5),
          const SizedBox(height: 8),
          _field(_bCtrl, os('新文本 B'),
              key: const Key('orchestration_diff_b'), maxLines: 5),
          const SizedBox(height: 8),
          Row(children: [
            SizedBox(
                width: 110,
                child: _field(_ctxCtrl, os('上下文行数'),
                    key: const Key('orchestration_diff_context'))),
            const SizedBox(width: 12),
            ElevatedButton(
                key: const Key('orchestration_diff_run'),
                onPressed: () => _diff('code.diff.lines'),
                child: Text(os('计算 Diff'))),
            const SizedBox(width: 8),
            OutlinedButton(
                onPressed: () => _diff('code.diff.stat'),
                child: Text(os('统计'))),
          ]),
          if (_diffErr.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(_diffErr,
                  style: TextStyle(fontSize: 12, color: Colors.red[400])),
            ),
          const SizedBox(height: 10),
          _resultCard(_diffResult, os('变更序列')),
        ],
      );

  // ==================== 通用组件 ====================

  Widget _field(TextEditingController c, String label,
          {Key? key, int maxLines = 1}) =>
      TextField(
        key: key,
        controller: c,
        maxLines: maxLines,
        style: const TextStyle(fontSize: 12),
        decoration: InputDecoration(
          isDense: true,
          labelText: label,
          labelStyle: const TextStyle(fontSize: 11),
          border: const OutlineInputBorder(),
        ),
      );

  Widget _banner(String text) => Container(
        key: const Key('orchestration_disclaimer'),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Colors.orange.withOpacity(0.10),
          border: Border.all(color: Colors.orange.withOpacity(0.5)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(text,
            style: TextStyle(fontSize: 11, color: Colors.orange[300])),
      );

  Widget _resultCard(String text, String title) => Card(
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Text(title, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                const Spacer(),
                if (text.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.copy_all_outlined, size: 16),
                    onPressed: () {
                      // 复制结果到剪贴板（真实可用）
                      Clipboard.setData(ClipboardData(text: text));
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                          SnackBar(content: Text(os('已复制'))));
                    },
                  ),
              ]),
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: SingleChildScrollView(
                  child: SelectableText(
                    text.isEmpty ? '—' : text,
                    style: const TextStyle(fontSize: 10.5, fontFamily: 'monospace'),
                  ),
                ),
              ),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 4,
        child: Scaffold(
          appBar: AppBar(
            title: Text(os('会话编排与创作'),
                style: const TextStyle(fontSize: 15)),
            bottom: TabBar(
              isScrollable: true,
              tabs: <Widget>[
                Tab(key: const Key('orchestration_tab_parallel'), text: os('并行任务')),
                Tab(key: const Key('orchestration_tab_group'), text: os('多角色群聊')),
                Tab(key: const Key('orchestration_tab_card'), text: os('角色卡')),
                Tab(key: const Key('orchestration_tab_diff'), text: os('代码 Diff')),
              ],
            ),
          ),
          body: TabBarView(children: <Widget>[
            _parallelTab(),
            _groupTab(),
            _cardTab(),
            _diffTab(),
          ]),
        ),
      );
}
