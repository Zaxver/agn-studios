// v5 S-6：年度报告页面（Operit AnnualReportActivity 源码级移植，AGN 适配）。
//
// Operit 用 WebView 加载 assets HTML 全屏播放；AGN 为 Flutter 端：
// 原生 Widget 分段卡片展示，数据契约 13 段一一对应，无数据的
// 可空段如实隐藏/占位（不伪造）。
// - 数据源：GET /api/annual-report?year=YYYY（fetchAnnualReport）；
// - 年份切换：顶部下拉（1970..当前年+1 内合法年份）；
// - 分段：window/install/tokens/messages/activity/hours/firstMessage/
//   longestChat/topCharacter/aiWork/tools/creations 段卡片；
// - 加载失败如实显示错误（不显示空报告冒充成功）。
library;

import 'package:flutter/material.dart';
import '../l10n/app_strings.dart';
import '../services/agn_api.dart';
import '../services/agn_theme.dart';

class AnnualReportScreen extends StatefulWidget {
  const AnnualReportScreen({super.key, required this.api});
  final AgnApi api;

  @override
  State<AnnualReportScreen> createState() => _AnnualReportScreenState();
}

class _AnnualReportScreenState extends State<AnnualReportScreen> {
  Map<String, dynamic>? _report;
  bool _loading = true;
  String? _error;
  int _year = DateTime.now().year;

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
      final r = await widget.api.fetchAnnualReport(year: _year);
      if (!mounted) return;
      setState(() {
        // null = 年份尚未开始（后端 400 → 如实提示）
        _report = r;
        _loading = false;
        if (r == null) {
          _error = '$_year 年尚未开始，还没有任何数据。';
        }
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
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: AppC.sheet2,
      appBar: AppBar(
        backgroundColor: AppC.sheet2,
        title: Text('${tr('年度报告')} · $_year',
            style: const TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: tr('刷新'),
            onPressed: _reload,
          ),
          PopupMenuButton<int>(
            icon: const Icon(Icons.calendar_month),
            tooltip: tr('选择年份'),
            onSelected: (y) {
              setState(() => _year = y);
              _reload();
            },
            itemBuilder: (_) => [
              for (var y = DateTime.now().year + 1; y >= 1970; y--)
                PopupMenuItem(value: y, child: Text('$y')),
            ],
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _errorPane(cs)
              : _reportBody(cs),
    );
  }

  Widget _errorPane(ColorScheme cs) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sentiment_dissatisfied,
                size: 48, color: cs.outline),
            const SizedBox(height: 12),
            Text(
              _error ?? '',
              textAlign: TextAlign.center,
              style: TextStyle(color: cs.outline),
            ),
            const SizedBox(height: 16),
            FilledButton(onPressed: _reload, child: Text(tr('重试'))),
          ],
        ),
      ),
    );
  }

  Widget _reportBody(ColorScheme cs) {
    final r = _report!;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        _sectionCard(cs, Icons.schedule, tr('报告窗口'), [
          _kvRow(cs, tr('起始'),
              _s((r['window'] as Map?)?['start'])),
          _kvRow(cs, tr('截止'),
              _s((r['window'] as Map?)?['end'])),
          _kvRow(cs, tr('时区'),
              _s((r['window'] as Map?)?['timeZone'])),
        ]),
        if ((r['install'] as Map?)?['firstInstallAt'] != null)
          _sectionCard(cs, Icons.download, tr('开始使用'), [
            _kvRow(cs, tr('首次使用'),
                _s((r['install'] as Map)['firstInstallAt'])),
          ]),
        _sectionCard(cs, Icons.token, tr('Token 用量'), _tokensRows(cs, r)),
        _sectionCard(cs, Icons.chat, tr('消息'), [
          _kvRow(cs, tr('我的消息'),
              _i((r['messages'] as Map)['user'])),
          _kvRow(cs, tr('AI 回复'),
              _i((r['messages'] as Map)['ai'])),
          _kvRow(cs, tr('新建会话'),
              _i((r['messages'] as Map)['chatsCreated'])),
          _kvRow(cs, tr('摘要消息'),
              _i((r['messages'] as Map)['summaries'])),
          _kvRow(cs, tr('收藏消息'),
              _i((r['messages'] as Map)['favorites'])),
        ]),
        _sectionCard(cs, Icons.calendar_today, tr('活跃情况'),
            _activityRows(cs, r)),
        _sectionCard(cs, Icons.access_time, tr('活跃时段'),
            _hoursRows(cs, r)),
        if (r['firstMessage'] != null)
          _sectionCard(cs, Icons.format_quote, tr('第一条消息'), [
            _kvRow(cs, tr('时间'),
                _s((r['firstMessage'] as Map)['at'])),
            _kvRow(cs, tr('会话'),
                _s((r['firstMessage'] as Map)['chatTitle'])),
            const SizedBox(height: 4),
            Text(
              _s((r['firstMessage'] as Map)['text']),
              style: TextStyle(
                  color: cs.onSurface, fontStyle: FontStyle.italic),
            ),
          ]),
        if (r['longestChat'] != null)
          _sectionCard(cs, Icons.forum, tr('最长的对话'), [
            _kvRow(cs, tr('标题'),
                _s((r['longestChat'] as Map)['title'])),
            _kvRow(cs, tr('消息数'),
                _i((r['longestChat'] as Map)['messages'])),
          ]),
        _sectionCard(cs, Icons.psychology, tr('AI 工作'), [
          _kvRow(cs, tr('思考总时长'),
              _duration((r['aiWork'] as Map)['durationMs'])),
          _kvRow(cs, tr('最长回复'),
              '${_i((r['aiWork'] as Map)['longestReplyTokens'])} tokens'),
        ]),
        _sectionCard(
            cs, Icons.construction, tr('工具使用'), _toolRows(cs, r)),
        _sectionCard(cs, Icons.auto_awesome, tr('创作'), [
          _kvRow(cs, tr('记忆'), _i((r['creations'] as Map)['memories'])),
          _kvRow(cs, tr('角色卡'),
              _i((r['creations'] as Map)['characterCards'])),
          _kvRow(cs, tr('工作流'),
              _i((r['creations'] as Map)['workflows'])),
        ]),
        const SizedBox(height: 24),
      ],
    );
  }

  List<Widget> _tokensRows(ColorScheme cs, Map r) {
    final t = r['tokens'] as Map;
    final rows = <Widget>[
      _kvRow(cs, tr('总用量'), '${_fmt(_i(t['total']))} tokens'),
      _kvRow(cs, tr('输入'), '${_fmt(_i(t['input']))} tokens'),
      _kvRow(cs, tr('输出'), '${_fmt(_i(t['output']))} tokens'),
      _kvRow(cs, tr('请求数'), _fmt(_i(t['requests']))),
    ];
    final topModels = (t['topModels'] as List?) ?? const [];
    if (topModels.isNotEmpty) {
      rows.add(const SizedBox(height: 6));
      rows.add(Text(tr('常用模型'),
          style: TextStyle(
              color: cs.outline, fontSize: 12, fontWeight: FontWeight.w600)));
      for (final m in topModels) {
        if (m is! Map) continue;
        rows.add(_kvRow(cs, _s(m['model']),
            '${_fmt(_i(m['tokens']))} tokens · ${_i(m['requests'])} ${tr('次')}'));
      }
    }
    return rows;
  }

  List<Widget> _activityRows(ColorScheme cs, Map r) {
    final a = r['activity'] as Map;
    final rows = <Widget>[
      _kvRow(cs, tr('活跃天数'), _i(a['activeDays'])),
    ];
    final streak = a['longestStreak'];
    if (streak is Map) {
      rows.add(_kvRow(cs, tr('最长连续'),
          '${_i(streak['days'])} ${tr('天')}（${_s(streak['start'])} → ${_s(streak['end'])}）'));
    }
    final busiest = a['busiestDay'];
    if (busiest is Map) {
      rows.add(_kvRow(cs, tr('最忙的一天'),
          '${_s(busiest['date'])} · ${_i(busiest['messages'])} ${tr('条')}'));
    }
    return rows;
  }

  List<Widget> _hoursRows(ColorScheme cs, Map r) {
    final h = r['hours'] as Map;
    final byHour = (h['byHour'] as List?) ?? const [];
    final night = _s(h['latestNight']);
    return <Widget>[
      if (night.isNotEmpty && night != 'null')
        _kvRow(cs, tr('最晚一次夜聊'), night),
      const SizedBox(height: 6),
      SizedBox(
        height: 80,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (var i = 0; i < 24; i++)
              Expanded(
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 1),
                  height: byHour.isEmpty
                      ? 4.0
                      : (8.0 + 64.0 * _i(byHour[i]) / _maxHour(byHour)),
                  color: (i >= 0 && i < 5)
                      ? cs.primary.withValues(alpha: 0.75)
                      : cs.primary.withValues(alpha: 0.35),
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 4),
      Text(
        '0  …  23',
        textAlign: TextAlign.center,
        style: TextStyle(color: cs.outline, fontSize: 11),
      ),
    ];
  }

  int _maxHour(List byHour) {
    var m = 0;
    for (final v in byHour) {
      if (v is num && v.toInt() > m) m = v.toInt();
    }
    return m == 0 ? 1 : m;
  }

  List<Widget> _toolRows(ColorScheme cs, Map r) {
    final t = r['tools'] as Map;
    final rows = <Widget>[
      _kvRow(cs, tr('总调用'), _i(t['total'])),
    ];
    final top = (t['top'] as List?) ?? const [];
    if (top.isNotEmpty) {
      rows.add(const SizedBox(height: 6));
      for (final w in top) {
        if (w is! Map) continue;
        rows.add(_kvRow(cs, _s(w['name']), '×${_i(w['count'])}'));
      }
    }
    return rows;
  }

  Widget _sectionCard(ColorScheme cs, IconData icon, String title,
      List<Widget> children) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      color: cs.surfaceContainerHighest.withValues(alpha: 0.4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(icon, size: 18, color: cs.primary),
              const SizedBox(width: 8),
              Text(title,
                  style: TextStyle(
                      color: cs.onSurface,
                      fontSize: 14,
                      fontWeight: FontWeight.w600)),
            ]),
            const SizedBox(height: 10),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _kvRow(ColorScheme cs, String k, Object? v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(k,
                style: TextStyle(color: cs.outline, fontSize: 13)),
          ),
          Expanded(
            child: Text(
              v?.toString() ?? '—',
              style: TextStyle(color: cs.onSurface, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  String _s(Object? v) => v?.toString() ?? '';
  int _i(Object? v) => (v is num) ? v.toInt() : 0;
  String _fmt(int n) {
    if (n >= 1000000) {
      return '${(n / 1000000).toStringAsFixed(1)}M';
    }
    if (n >= 1000) {
      return '${(n / 1000).toStringAsFixed(1)}k';
    }
    return '$n';
  }

  String _duration(Object? ms) {
    final v = (ms is num) ? ms.toInt() : 0;
    if (v <= 0) return '0s';
    final s = v ~/ 1000;
    if (s < 60) return '${s}s';
    final m = s ~/ 60;
    if (m < 60) return '${m}m${s % 60}s';
    final h = m ~/ 60;
    return '${h}h${m % 60}m';
  }
}