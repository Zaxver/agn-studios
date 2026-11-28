// v1.4.27 WebUI 完整性静态校验：纯 Dart，不启服务、不写文件。
// 校验 miniWebUiV2 这个内嵌单页的结构、真实端点接线、XSS 防护、
// 停止 / 错误保留 / 重连 标识，以及 Dart 三引号字符串的 $ / 反斜杠转义。
import 'dart:io';

import 'package:agn_server/web_ui_v2.dart';
import 'package:test/test.dart';

int _count(String haystack, String needle) {
  var n = 0;
  var i = 0;
  while ((i = haystack.indexOf(needle, i)) >= 0) {
    n++;
    i += needle.length;
  }
  return n;
}

/// H1（第五十三批）模块化后：常量分散在 4 个模块文件，逐一返回。
List<String>? _findModuleSources() {
  final names = <String>[
    'lib/web_ui_head.dart',
    'lib/web_ui_style.dart',
    'lib/web_ui_body.dart',
    'lib/web_ui_js.dart',
  ];
  var dir = Directory.current;
  for (var i = 0; i < 6; i++) {
    final paths = <String>[
      for (final n in names) '${dir.path}/$n',
    ];
    if (paths.every((p) => File(p).existsSync())) {
      return paths;
    }
    // 相对路径直试（cwd 即包根时）
    if (names.every((n) => File(n).existsSync())) return names;
    dir = dir.parent;
  }
  return null;
}

void main() {
  final html = miniWebUiV2;

  test('1. miniWebUiV2 非空且体量完整', () {
    expect(html, isNotEmpty);
    expect(html.length, greaterThan(10000));
  });

  test('2. 含标准 HTML 文档结构（DOCTYPE / html / head / body）', () {
    expect(html.contains('<!DOCTYPE'), isTrue);
    expect(html.contains('<html'), isTrue);
    expect(html.contains('</html>'), isTrue);
    expect(html.contains('<meta charset="utf-8">'), isTrue);
    // v1.4.30：标题升级为「AGN WebUI · v1.4.30 · 简要版」（如实标注版本），
    // 版本号插入会打断「AGN WebUI · 简要版」这个连续子串。放宽为「产品名 +
    // 可选版本号 + 简要版」，既兼容历史标题也兼容带版本的新标题，
    // 结构断言（DOCTYPE / meta）保持原样，不因文案升级误报回归。
    expect(RegExp(r'AGN WebUI · (?:v[0-9._A-Z]+ · )?简要版').hasMatch(html), isTrue,
        reason: '审计 2026-11 bug #8/#9：模板内版本为 __AGN_VERSION__ 占位符'
            '（bootstrap 运行时替换为 agnSoftwareVersion），正则相应放宽');
  });

  test('3. 会话侧栏 id 与函数齐全（列表/切换/新建/改名/删除）', () {
    for (final k in [
      'convList',
      'loadConversations',
      'selectConversation',
      'newConversation',
      'renameConversation',
      'deleteConversation',
      'createConversation',
      '/api/conversations',
    ]) {
      expect(html.contains(k), isTrue, reason: '缺少会话相关标识: $k');
    }
    expect(html.contains('PATCH'), isTrue);
    expect(html.contains('DELETE'), isTrue);
  });

  test('4. XSS 防护：先 escapeHtml 再渲染 Markdown（含 &lt; 转义痕迹）', () {
    for (final k in [
      'escapeHtml',
      'mdToHtml',
      'inlineMd',
      '&amp;',
      '&lt;',
      '&gt;',
      'thinkBlock',
      'toolBlock',
      'errBlock',
      'renderHistoryMessage',
    ]) {
      expect(html.contains(k), isTrue, reason: '缺少渲染/转义标识: $k');
    }
    // escapeHtml 必须在 mdToHtml 之前调用（先转义再渲染，防注入）
    final escAt = html.indexOf('function escapeHtml');
    final mdAt = html.indexOf('var safe = escapeHtml');
    expect(escAt, greaterThanOrEqualTo(0));
    expect(mdAt, greaterThan(escAt));
  });

  test('5. 发送 / 停止 / 流式解析 相关函数与 DOM id', () {
    for (final k in [
      'sendMessage',
      'sendBtn',
      'stopGeneration',
      'stopBtn',
      'parseStreamEvent',
      'text_chunk',
      'reasoning',
      'tool_call',
      'tool_result',
      'case "done"',
      'case "error"',
      '"cancel"',
      'onStreamError',
    ]) {
      expect(html.contains(k), isTrue, reason: '缺少发送/停止/流式标识: $k');
    }
    expect(html.contains('Enter'), isTrue);
    expect(html.contains('shiftKey'), isTrue); // Shift+Enter 换行
  });

  test('6. 流式解析逐字对齐真实 /ws 事件字段（content/message/thinking/parts/usage）', () {
    for (final k in [
      'case "text_chunk"',
      'case "reasoning"',
      'case "done"',
      'case "error"',
      'case "tool_call"',
      'case "tool_result"',
      'v.content',
      'v.message',
      'v.parts',
      'v.thinking',
      'v.usage',
      'type:"chat"',
      'type:"cancel"',
      'bridge_result',
    ]) {
      expect(html.contains(k), isTrue, reason: '缺少 WS 事件字段: $k');
    }
  });

  test('7. 连接设置：后端地址 / Token / 测试 / localStorage 持久化', () {
    for (final k in [
      'connModal',
      'openConnSettings',
      'testConnection',
      'saveConnSettings',
      'cfgBase',
      'cfgToken',
      'connResult',
      'localStorage',
      'location.origin',
      'X-AGN-Token',
      'Authorization',
      '/api/health',
    ]) {
      expect(html.contains(k), isTrue, reason: '缺少连接设置标识: $k');
    }
    expect(html.contains('X-AGN-Token'), isTrue);
    expect(html.contains('?token='), isTrue); // WS 通过查询参数带令牌
  });

  test('8. 模型选择 + 附件（能力如实标注并禁用）', () {
    for (final k in [
      'modelSelect',
      'loadModels',
      'onModelChange',
      '/api/models',
      'fileInput',
      'handleFileSelect',
      'clearAttachments',
      '当前入口不支持附件',
      'disabled',
    ]) {
      expect(html.contains(k), isTrue, reason: '缺少模型/附件标识: $k');
    }
  });

  test('9. 设置面板各入口直连真实端点（工具权限/高级配置/统计任务/定时/快捷/收件箱/搜索/翻译）', () {
    for (final k in [
      'switchTab',
      '/api/tool-permissions',
      '/api/advanced/config',
      '/api/advanced/tool-stats',
      '/api/advanced/tasks',
      '/api/triggers',
      '/api/quick-phrases',
      '/api/inbox',
      '/api/inbox/read',
      '/api/messages/search?q=',
      '/api/translate',
      'versionTag', // 后端版本显示
    ]) {
      expect(html.contains(k), isTrue, reason: '缺少设置端点: $k');
    }
  });

  test('10. 「停止 / 错误保留 / 重连」标识齐全', () {
    for (final k in [
      '停止',
      '错误保留',
      '重连',
      'scheduleReconnect',
      '已生成内容',
      'setGenerating',
      'startWatchdog', // 断线/无 done 兜底
    ]) {
      expect(html.contains(k), isTrue, reason: '缺少健壮性标识: $k');
    }
  });

  test('11. 不含外部 CDN / 外链（全部同源相对路径）', () {
    // v4 R2（第九十五批）：github_mirror 默认值 https://gh-proxy.com/ 是
    // 配置数据文案（输入框默认值/占位），不是外链资源引用——排除后再断言
    // 其余内容零外链（守卫本意：不加载任何外部 script/style/API）。
    final htmlNoMirrorData = html.replaceAll('https://gh-proxy.com/', '');
    expect(htmlNoMirrorData.contains('http://'), isFalse);
    expect(htmlNoMirrorData.contains('https://'), isFalse);
    expect(htmlNoMirrorData.toLowerCase().contains('cdn'), isFalse);
    expect(htmlNoMirrorData.contains('unpkg'), isFalse);
    expect(htmlNoMirrorData.contains('jsdelivr'), isFalse);
    expect(htmlNoMirrorData.contains('googleapis'), isFalse);
    expect(htmlNoMirrorData.contains('<script src='), isFalse); // JS 全部内联
    expect(htmlNoMirrorData.contains('prefers-color-scheme'), isTrue); // 深/浅色自适应
  });

  test('12. 结构配对：<script / </script> 与 <style / </style> 成对', () {
    expect(_count(html, '<script'), equals(_count(html, '</script>')));
    expect(_count(html, '<style'), equals(_count(html, '</style>')));
    expect(_count(html, '<script'), equals(1));
    expect(_count(html, '</script>'), equals(1));
  });

  test('13. Dart 源中所有 \$ 均已转义（无裸插值陷阱），且无三引号提前闭合', () {
    // H1（第五十三批）：模块化后常量分散 4 文件，逐一守护同一不变量。
    final paths = _findModuleSources();
    expect(paths, isNotNull, reason: '需从包根目录运行 dart test');
    for (final path in paths!) {
      final src = File(path).readAsStringSync();
      final start = src.indexOf("'''");
      final end = src.lastIndexOf("'''");
      expect(start, greaterThanOrEqualTo(0), reason: '$path 应含三引号常量');
      expect(end, greaterThan(start), reason: '$path 三引号应成对');
      final body = src.substring(start + 3, end);
      var bare = 0;
      for (var i = 0; i < body.length; i++) {
        if (body.codeUnitAt(i) == 0x24) {
          // 美元符号：前一个字符必须是反斜杠（即源码里的 \$ 转义）
          if (i == 0 || body.codeUnitAt(i - 1) != 0x5C) bare++;
        }
      }
      expect(bare, 0, reason: '$path 三引号体内存在未转义的美元符号');
      expect(body.contains("'''"), isFalse, reason: '$path 字符串体不得提前闭合');
    }
  });

  test('14. 转义保真：运行时仍含字面美元符号与反斜杠-n（未被吞成真实换行）', () {
    expect(html.contains(r'^### (.+)$'), isTrue,
        reason: r'正则行尾锚点 \$ 应保留为字面美元符号');
    expect(html.contains(r'.split("\n")'), isTrue,
        reason: r'JS 里的 \n 应保持为反斜杠+n 两字符，而非真实换行');
    expect(html.contains(r'.replace(/\n/g,"<br>")'), isTrue);
    expect(html.contains("'''"), isFalse);
    expect(html.contains(r'$'), isTrue); // 运行时确有字面美元符号（已正确转义而来）
  });
}
