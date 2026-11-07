/// 终端页 — 参考成熟实现的终端（Terminal）界面：多 Tab 终端仿真器。
///
/// - 上方可开多个 Tab（每个 Tab 独立回滚区与命令历史）
/// - 输出区**点击任意位置**拉起输入框（滑动不拉起）
/// - **双指捏合缩放**终端字体大小
/// - 输入框下方一栏常用键位（Tab / Ctrl+C / Ctrl+L / ↑ / ↓ / | / ~ / -）
/// v1.2.0：全部命令由 agn-server 沙箱 bash 真实执行，未连接后端直接报错。
library;

import 'package:flutter/material.dart';
import '../services/agn_api.dart';
import '../services/brand.dart';
import '../services/agn_theme.dart';
import '../l10n/app_strings.dart';

class _TermLine {
  final String text;
  final Color color;
  _TermLine(this.text, {this.color = const Color(0xFFCCCCCC)});
}

/// 单个终端会话（一个 Tab）
class _TermSession {
  String title;
  final List<_TermLine> lines = [];
  final List<String> history = [];
  int histIdx = -1;
  bool busy = false;

  _TermSession(this.title);
}

class TerminalScreen extends StatefulWidget {
  final AgnApi api;
  const TerminalScreen({super.key, required this.api});

  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends State<TerminalScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabCtrl;
  final List<_TermSession> _sessions = [];
  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  double _fontSize = 11.5; // initState 时从配置 terminal.font_size 读取
  int _scrollback = 2000; // initState 时从配置 terminal.scrollback 读取
  String _cwd = '~/workspace'; // 终端设置里的默认工作目录（真实传给服务端）
  static const _minFont = 8.0;
  static const _maxFont = 22.0;

  static Color _promptColor = AppC.ok;
  static const _prompt = 'agn@studios:~/workspace\$';

  _TermSession get _cur => _sessions[_tabCtrl.index];

  @override
  void initState() {
    super.initState();
    // 终端设置真实生效：字号/回滚行数来自 config.terminal
    widget.api.getConfig().then((c) {
      if (!mounted) return;
      final t =
          Map<String, dynamic>.from((c['terminal'] ?? const {}) as Map);
      final fs = (t['font_size'] ?? 11.5) as num;
      final sb = (t['scrollback'] ?? 2000) as int;
      setState(() {
        _fontSize = fs.toDouble().clamp(_minFont, _maxFont);
        _scrollback = sb.clamp(100, 50000);
        _cwd = (t['cwd'] ?? '~/workspace') as String;
      });
    });
    _sessions.add(_TermSession('Tab 1'));
    _tabCtrl = TabController(length: _sessions.length, vsync: this);
    _banner(_sessions.first);
    // v1.4.8：AI 在后台执行的命令回显到终端页（暂存回放 + 实时订阅）
    for (final e in TerminalLogBus.drain()) {
      _aiLog(e['cmd'] ?? '', e['output'] ?? '');
    }
    TerminalLogBus.events.addListener(_onAiLog);
  }

  /// AI 执行的命令 + 输出（颜色区分，不进命令历史）
  void _aiLog(String cmd, String output) {
    final s = _cur;
    setState(() {
      s.lines.add(_TermLine('[AI] $_prompt $cmd',
          color: const Color(0xFFB9A8F9)));
      for (final line in output.split('\n')) {
        s.lines.add(_TermLine(line, color: const Color(0xFF9CA3AF)));
      }
      if (s.lines.length > _scrollback) {
        s.lines.removeRange(0, s.lines.length - _scrollback);
      }
    });
    _scrollToBottom();
  }

  void _onAiLog() {
    for (final e in TerminalLogBus.drain()) {
      _aiLog(e['cmd'] ?? '', e['output'] ?? '');
    }
  }

  void _banner(_TermSession s) {
    final remote = widget.api.useRemote;
    s.lines.add(_TermLine(
        remote
            ? trParams('AGN Studios Terminal — 已连接 agn-server（命令真实执行，工作目录 = {p0}）', {'p0': _cwd})
            : tr('AGN Studios Terminal — 后端未连接：命令无法执行，请到「设置 → 后端」检查'),
        color: remote ? AppC.ok : AppC.err));
    s.lines.add(_TermLine(tr('输入 clear 清屏；命令历史用 ↑ / ↓ 切换\n')));
  }

  @override
  void dispose() {
    TerminalLogBus.events.removeListener(_onAiLog);
    _tabCtrl.dispose();
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
      }
    });
  }

  void _print(String text, {Color color = const Color(0xFFCCCCCC)}) {
    setState(() {
      _cur.lines.add(_TermLine(text, color: color));
      // 回滚缓冲真实生效：超出配置行数时丢弃最旧的行
      if (_cur.lines.length > _scrollback) {
        _cur.lines.removeRange(0, _cur.lines.length - _scrollback);
      }
    });
    _scrollToBottom();
  }

  Future<void> _run(String cmd) async {
    final s = _cur;
    final c = cmd.trim();
    if (c.isEmpty || s.busy) return; // busy 防重入（输入框不再禁用，见下）
    s.history.insert(0, c);
    s.histIdx = -1;
    setState(() {
      s.lines.add(_TermLine('$_prompt $c', color: _promptColor));
      if (s.lines.length > _scrollback) {
        s.lines.removeRange(0, s.lines.length - _scrollback);
      }
    });
    _inputCtrl.clear();
    _scrollToBottom();

    if (c == 'clear') {
      setState(() => s.lines.clear());
      return;
    }

    setState(() => s.busy = true);

    // v1.2.0：全部命令由 agn-server 沙箱 bash 真实执行；
    // 未连接后端 → 明确报错（不再有本地模拟命令）
    try {
      final out = await widget.api.execCommand(c, cwd: _cwd);
      if (out == '\u0000CLEAR') {
        setState(() {
          s.lines.clear();
          s.busy = false;
        });
        return;
      }
      _print(out ?? '');
    } catch (e) {
      _print('$e', color: AppC.err);
    }
    setState(() => s.busy = false);
    _print('');
    // v1.4.8：发送完命令**不收起键盘**（验收反馈）——旧实现 busy 时
    // TextField enabled=false 导致焦点丢失键盘收起；现在输入框恒可用，
    // 执行完主动要回焦点。
    if (mounted) _inputFocus.requestFocus();
  }

  void _historyPrev() {
    final s = _cur;
    if (s.history.isEmpty) return;
    s.histIdx = (s.histIdx + 1).clamp(0, s.history.length - 1);
    _inputCtrl.text = s.history[s.histIdx];
  }

  void _historyNext() {
    final s = _cur;
    if (s.histIdx <= 0) {
      s.histIdx = -1;
      _inputCtrl.clear();
      return;
    }
    s.histIdx--;
    _inputCtrl.text = s.history[s.histIdx];
  }

  // —— 多 Tab ——
  void _addTab() {
    setState(() {
      final s = _TermSession('Tab ${_sessions.length + 1}');
      _sessions.add(s);
      _banner(s);
      _tabCtrl.dispose();
      _tabCtrl = TabController(length: _sessions.length, vsync: this);
      _tabCtrl.index = _sessions.length - 1;
    });
  }

  void _closeTab(int index) {
    if (_sessions.length <= 1) return;
    setState(() {
      _sessions.removeAt(index);
      _tabCtrl.dispose();
      _tabCtrl = TabController(length: _sessions.length, vsync: this);
      _tabCtrl.index = index.clamp(0, _sessions.length - 1);
    });
  }

  /// 长按 Tab：自定义窗口名称
  Future<void> _renameTab(int index) async {
    final ctrl = TextEditingController(text: _sessions[index].title);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppC.card,
        title: Text(tr('重命名终端窗口'), style: TextStyle(fontSize: 15)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(labelText: tr('窗口名称')),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('取消'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(tr('确定'), style: TextStyle(color: Brand.primary)),
          ),
        ],
      ),
    );
    if (name != null && name.isNotEmpty && mounted) {
      setState(() => _sessions[index].title = name);
    }
  }

  // —— 双指缩放字体 ——
  double? _scaleStart;
  void _onScaleStart(ScaleStartDetails d) {
    _scaleStart = d.pointerCount >= 2 ? _fontSize : null;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (_scaleStart == null || d.pointerCount < 2) return;
    setState(() {
      _fontSize = (_scaleStart! * d.scale).clamp(_minFont, _maxFont);
    });
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: _sessions.length,
      child: Scaffold(
        backgroundColor: const Color(0xFF0A0A0A),
        appBar: AppBar(
          backgroundColor: const Color(0xFF0A0A0A),
          elevation: 0,
          actions: [
            // 新建终端按钮（移到清屏左边）
            IconButton(
              tooltip: tr('新建终端'),
              icon: Icon(Icons.add, size: 20, color: Brand.primary),
              onPressed: _addTab,
            ),
            IconButton(
              tooltip: tr('清屏'),
              icon: const Icon(Icons.cleaning_services_outlined, size: 18),
              onPressed: () => setState(() => _cur.lines.clear()),
            ),
            const SizedBox(width: 4),
          ],
          title: TabBar(
            controller: _tabCtrl,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            indicatorColor: Brand.primary,
            labelColor: Colors.white,
            unselectedLabelColor: Colors.grey[600],
            labelStyle: const TextStyle(fontSize: 12),
            dividerColor: Colors.transparent,
            tabs: [
              for (var i = 0; i < _sessions.length; i++)
                Tab(
                  child: GestureDetector(
                    // 长按 Tab 自定义窗口名称
                    onLongPress: () => _renameTab(i),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_sessions[i].title),
                        if (_sessions.length > 1)
                          GestureDetector(
                            onTap: () => _closeTab(i),
                            child: const Padding(
                              padding: EdgeInsets.only(left: 6),
                              child: Icon(Icons.close, size: 16),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          bottom: null,
        ),
        body: Column(
          children: [
            // —— 回滚区（点击任意位置拉起输入框；双指缩放）——
            Expanded(
              child: GestureDetector(
                // onTap 只在非滑动手势时触发 → 滑动不拉起
                onTap: () => FocusScope.of(context).requestFocus(_inputFocus),
                onScaleStart: _onScaleStart,
                onScaleUpdate: _onScaleUpdate,
                child: Container(
                  color: Colors.transparent, // 让整片区域可点击
                  child: _TermScroll(
                    session: _cur,
                    scrollCtrl: _scrollCtrl,
                    fontSize: _fontSize,
                  ),
                ),
              ),
            ),
            Divider(color: AppC.border, height: 0.5),
            // —— 命令行输入（无左侧提示符）——
            Container(
              color: const Color(0xFF101010),
              padding: EdgeInsets.fromLTRB(
                  12, 6, 6, 0 + MediaQuery.of(context).padding.bottom),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _inputCtrl,
                      focusNode: _inputFocus,
                      // v1.4.8：busy 时不再禁用输入框（禁用会丢焦点收键盘）；
                      // 防重入由 _run 内部判断。键盘全程保持。
                      autofocus: false,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppC.fg,
                        fontFamily: 'monospace',
                      ),
                      cursorColor: _promptColor,
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: tr('输入命令…'),
                        hintStyle: TextStyle(
                            color: Color(0xFF555555), fontSize: 12.5),
                        border: InputBorder.none,
                      ),
                      textInputAction: TextInputAction.send,
                      onSubmitted: _run,
                    ),
                  ),
                  IconButton(
                    tooltip: tr('上一条命令'),
                    icon: const Icon(Icons.arrow_upward, size: 15),
                    color: _cur.busy ? Colors.grey[800] : AppC.fg3,
                    onPressed: _cur.busy ? null : _historyPrev,
                  ),
                  IconButton(
                    tooltip: tr('下一条命令'),
                    icon: const Icon(Icons.arrow_downward, size: 15),
                    color: _cur.busy ? Colors.grey[800] : AppC.fg3,
                    onPressed: _cur.busy ? null : _historyNext,
                  ),
                  IconButton(
                    icon: const Icon(Icons.send, size: 16),
                    color: _cur.busy ? Colors.grey[700] : Brand.primary,
                    onPressed: _cur.busy ? null : () => _run(_inputCtrl.text),
                  ),
                ],
              ),
            ),
            // —— 常用键位栏 ——
            Container(
              height: 40,
              color: const Color(0xFF101010),
              padding: EdgeInsets.only(
                  bottom: MediaQuery.of(context).padding.bottom),
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                children: [
                  _key('Tab', insert: '  '),
                  _key('Ctrl+C', ctrlC: true),
                  _key('Ctrl+L', ctrlL: true),
                  _key('Ctrl+U', ctrlU: true),
                  _key('|', insert: ' | '),
                  _key('~', insert: '~/'),
                  _key('/', insert: '/'),
                  _key('-', insert: '-'),
                  _key('↑', prev: true),
                  _key('↓', next: true),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  final FocusNode _inputFocus = FocusNode();

  Widget _key(String label,
      {String? insert,
      bool? ctrlC,
      bool? ctrlL,
      bool? ctrlU,
      bool? prev,
      bool? next}) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: GestureDetector(
        onTap: () {
          if (ctrlC == true) {
            // Ctrl+C：中断当前行 —— 回显 ^C，清空输入
            final c = _inputCtrl.text.trim();
            setState(() => _cur.lines.add(_TermLine(
                c.isEmpty ? '^C' : '$_prompt $c^C',
                color: const Color(0xFF888888))));
            _inputCtrl.clear();
            _scrollToBottom();
          } else if (ctrlL == true) {
            // Ctrl+L：清屏
            setState(() => _cur.lines.clear());
          } else if (ctrlU == true) {
            // Ctrl+U：删除整行输入
            _inputCtrl.clear();
          } else if (prev == true) {
            _historyPrev();
          } else if (next == true) {
            _historyNext();
          } else if (insert != null) {
            final sel = _inputCtrl.selection;
            final pos = sel.baseOffset.clamp(0, _inputCtrl.text.length);
            _inputCtrl.text = _inputCtrl.text
                .replaceRange(pos, pos, insert);
            _inputCtrl.selection = TextSelection.collapsed(
                offset: pos + insert.length);
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: AppC.sheet2,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: const Color(0xFF2A2A2A), width: 0.6),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 11,
                  color: AppC.fg2,
                  fontFamily: 'monospace')),
        ),
      ),
    );
  }
}

/// 回滚区（独立 widget，避免每次 setState 重建滚动位置）
class _TermScroll extends StatelessWidget {
  final _TermSession session;
  final ScrollController scrollCtrl;
  final double fontSize;

  const _TermScroll({
    required this.session,
    required this.scrollCtrl,
    required this.fontSize,
  });

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      controller: scrollCtrl,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      itemCount: session.lines.length,
      itemBuilder: (ctx, i) => SelectableText(
        session.lines[i].text,
        style: TextStyle(
          fontSize: fontSize,
          height: 1.45,
          color: session.lines[i].color,
          fontFamily: 'monospace',
        ),
      ),
    );
  }
}
