// v1.4.34 · 审计 C4（第四十八批）：代码/文本查看器（高亮 + 编辑）。
//
// 从工作区点击文本文件进入：只读高亮预览（code_highlight tokenize →
// TextSpan 着色），右上角「编辑」切换 TextField 修改并保存（fileWrite）。
// 不引第三方编辑器/高亮包（构建叫停期零新依赖）。
library;
import 'package:flutter/material.dart';
import '../l10n/app_strings.dart';
import '../services/agn_api.dart';
import '../services/agn_theme.dart';
import '../services/brand.dart';
import '../services/code_highlight.dart';
import '../widgets/top_toast.dart';

class CodeViewerScreen extends StatefulWidget {
  const CodeViewerScreen({
    super.key,
    required this.api,
    required this.path,
    required this.name,
  });
  final AgnApi api;
  final String path; // 工作区相对路径
  final String name;
  @override
  State<CodeViewerScreen> createState() => _CodeViewerScreenState();
}

class _CodeViewerScreenState extends State<CodeViewerScreen> {
  String? _content;
  String? _error;
  bool _editing = false;
  late TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController();
    _load();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final c = await widget.api.fileRead(widget.path);
      if (!mounted) return;
      setState(() {
        _content = c ?? '';
        _ctrl.text = _content!;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Future<void> _save() async {
    try {
      final ok = await widget.api.fileWrite(widget.path, _ctrl.text);
      if (!mounted) return;
      if (ok) {
        setState(() {
          _content = _ctrl.text;
          _editing = false;
        });
        TopToast.show(context, tr('已保存'));
      } else {
        TopToast.show(context, tr('保存失败'));
      }
    } catch (e) {
      TopToast.show(context, '$e');
    }
  }

  String get _ext {
    final i = widget.name.lastIndexOf('.');
    if (i <= 0 || i == widget.name.length - 1) return 'txt';
    return widget.name.substring(i + 1).toLowerCase();
  }

  static const Map<String, Color> _kindColor = <String, Color>{
    'comment': Color(0xFF6A9955),
    'string': Color(0xFFCE9178),
    'number': Color(0xFFB5CEA8),
    'keyword': Color(0xFF569CD6),
    'builtin': Color(0xFFDCDCAA),
    'type': Color(0xFF4EC9B0),
    'plain': Color(0xFFD4D4D4),
  };

  Widget _highlighted() {
    final lines = (_content ?? '').split('\n');
    final spans = <Widget>[];
    for (var li = 0; li < lines.length; li++) {
      final toks = tokenizeLine(lines[li], _ext);
      final children = <InlineSpan>[];
      for (final t in toks) {
        children.add(TextSpan(
          text: t.text,
          style: TextStyle(
            color: _kindColor[t.kind] ?? const Color(0xFFD4D4D4),
            fontFamily: 'monospace',
            fontSize: 12,
            height: 1.5,
          ),
        ));
      }
      spans.add(Padding(
        padding: const EdgeInsets.only(left: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 34,
              child: Text('${li + 1}',
                  style: TextStyle(
                    color: AppC.fg3,
                    fontSize: 10,
                    fontFamily: 'monospace',
                  )),
            ),
            Expanded(
              child: Text.rich(
                TextSpan(children: children.isEmpty ? [TextSpan(text: '')] : children),
              ),
            ),
          ],
        ),
      ));
    }
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: spans,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF1E1E1E),
      appBar: AppBar(
        backgroundColor: const Color(0xFF252526),
        title: Text(widget.name,
            style: const TextStyle(
                fontSize: 14, fontFamily: 'monospace', color: Colors.white)),
        actions: [
          if (_editing)
            TextButton(
              onPressed: _save,
              child:
                  Text(tr('保存'), style: TextStyle(color: Brand.primary)),
            )
          else
            IconButton(
              tooltip: tr('编辑'),
              icon: const Icon(Icons.edit_outlined,
                  size: 18, color: Colors.white70),
              onPressed: () => setState(() => _editing = true),
            ),
        ],
      ),
      body: _error != null
          ? Center(
              child: Text(_error!,
                  style: const TextStyle(color: Colors.redAccent, fontSize: 13)))
          : _content == null
              ? const Center(child: CircularProgressIndicator())
              : _editing
                  ? Padding(
                      padding: const EdgeInsets.all(8),
                      child: TextField(
                        controller: _ctrl,
                        maxLines: null,
                        expands: true,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                          color: Color(0xFFD4D4D4),
                        ),
                        decoration: const InputDecoration(
                          border: InputBorder.none,
                        ),
                      ),
                    )
                  : _highlighted(),
    );
  }
}