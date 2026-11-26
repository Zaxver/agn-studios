// v1.4.33 · P0-5：浏览器 Agent 动作执行器（页面动作 → 服务端校验 → WebView 真执行）。
//
// 断点（Latest-check.md §3.5）：BrowserAgentScreen 已有真 WebView，但
//   a) 页面动作完全不调用 /api/browser/*（v1.4.31 的数据层白拿）；
//   b) Agent 工具链里没有 browser_* 工具，模型够不到这个页面。
//
// 本文件把「校验 + 执行」抽成可注入的纯 Dart 服务：
//   1) 每个动作先 POST /api/browser/url 或 /api/browser/action 做服务端
//      规范化/白名单校验，校验不过绝不执行；
//   2) 校验通过才调用 WebViewController 真打开/真点击/真滚动/真抽取；
//   3) 抽取结果再 POST /api/browser/metadata 做静态元数据解析；
//   4) WebView 截图平台能力不确定 → 如实返回不可用，绝不伪造图片。
//
// WebView 与 HTTP 均通过接口注入，因而可在离线环境完整单测。
library;
import 'dart:convert';
import 'browser_screenshot.dart' show BrowserCapture, executeBrowserScreenshot;

typedef BrowserApiPost = Future<Map<String, dynamic>> Function(
    String path, Map<String, dynamic> body);

abstract class BrowserWebViewOps {
  Future<void> loadUrl(String url);
  Future<Object?> runJsReturning(String js);
  Future<void> runJs(String js);
}

class BrowserActionExecutor {
  BrowserActionExecutor(
      {required this.apiPost, required this.webView, this.screenshot});

  final BrowserApiPost apiPost;
  final BrowserWebViewOps webView;

  /// v1.4.34 审计 B9：可选截图能力注入（BrowserAgentScreen 注册
  /// RepaintBoundary 后传入）。未注入时 browser_screenshot 如实失败。
  final BrowserCapture? screenshot;

  /// 记录所有服务端校验调用，供测试/诊断断言「页面动作真的过了 /api/browser/*」。
  final List<String> apiCalls = <String>[];

  /// B66：wait_for 超时秒数归一化——默认 10，夹取 1..60（纯函数）。
  static int clampWaitTimeout(dynamic v) {
    if (v is num) return v.toInt().clamp(1, 60);
    return 10;
  }

  Future<Map<String, dynamic>> _post(
      String path, Map<String, dynamic> body) async {
    apiCalls.add(path);
    return apiPost(path, body);
  }

  static Map<String, dynamic> _ok(String output) =>
      <String, dynamic>{'output': output, 'success': true};

  static Map<String, dynamic> _fail(String output) =>
      <String, dynamic>{'output': output, 'success': false};

  Future<Map<String, dynamic>> execute(
      String tool, Map<String, dynamic> args) async {
    try {
      switch (tool) {
        case 'browser_navigate':
          return await _navigate(args);
        case 'browser_click':
          return await _click(args);
        case 'browser_scroll':
          return await _scroll(args);
        case 'browser_extract':
          return await _extract(args);
        case 'browser_screenshot':
          // v1.4.34 审计 B9：WebView 截图真实现（RepaintBoundary + dart:ui）。
          // 未注入截图能力（老 WebView 页面/离线测试）时如实失败，不伪造图片。
          {
            final cap = screenshot;
            if (cap == null) {
              return _fail('当前 WebView 页面未接入截图通道；'
                  '请在「设置 → 浏览器 Agent」页面重试。此工具未执行，不伪造结果。');
            }
            final shot = await executeBrowserScreenshot(capture: cap);
            if (shot['success'] == true) {
              return <String, dynamic>{
                'output': shot['output'],
                'success': true,
                if (shot['bytes'] is List<int>) 'bytes': shot['bytes'],
              };
            }
            return _fail(shot['output'].toString());
          }
        // v1.4.34 审计 B10：浏览器深度工具七件套。
        case 'browser_evaluate':
          return await _evaluate(args);
        case 'browser_type':
          return await _type(args);
        case 'browser_hover':
          return await _hover(args);
        case 'browser_drag':
          return await _drag(args);
        case 'browser_console':
          return await _console(args);
        case 'browser_network':
          return await _network(args);
        case 'browser_dialog':
          return await _dialog(args);
        // v3 审计报告不完整#2（第六十六批）：对标 Operit WebSession 补 8 工具。
        case 'browser_fill_form':
          return await _fillForm(args);
        case 'browser_select_option':
          return await _selectOption(args);
        case 'browser_file_upload':
          return await _fileUpload(args);
        case 'browser_run_code':
          return await _runCode(args);
        case 'browser_wait_for':
          return await _waitFor(args);
        case 'browser_resize':
          return await _resize(args);
        case 'browser_network_requests':
          return await _networkRequests(args);
        case 'browser_tabs':
          return await _tabs(args);
        default:
          return _fail('浏览器工具 $tool 未实现（不执行任何动作）');
      }
    } catch (e) {
      return _fail('浏览器动作执行异常：$e');
    }
  }

  /// B10：执行任意 JS 并返回结果（截断 4000 字符）。
  Future<Map<String, dynamic>> _evaluate(Map<String, dynamic> args) async {
    final js = (args['js'] ?? '').toString();
    if (js.trim().isEmpty) {
      return _fail('js 参数为空（不执行任何代码）');
    }
    final v = await _post(
        '/api/browser/action', <String, dynamic>{'type': 'evaluate', 'target': js});
    if (v['ok'] != true) {
      return _fail('evaluate 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    final r = await webView.runJsReturning(js);
    var out = r.toString();
    if (out.length > 4000) out = '${out.substring(0, 4000)}…';
    return _ok('[evaluate] $out');
  }

  /// B10：向输入框填文本（原生 setter 兼容 React/Vue 受控组件 + 事件触发）。
  Future<Map<String, dynamic>> _type(Map<String, dynamic> args) async {
    final selector = (args['selector'] ?? '').toString();
    final text = (args['text'] ?? '').toString();
    final clear = args['clear'] != false;
    final v = await _post('/api/browser/action', <String, dynamic>{
      'type': 'type',
      'target': selector,
    });
    if (v['ok'] != true) {
      return _fail('type 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    // 原生 value setter 绕过 React 的 value 拦截，保证受控组件感知变更。
    // clear=false 时在原值后追加（JS 端 el.value + 新文本）。
    final valueJs =
        clear ? jsonEncode(text) : 'el.value + ${jsonEncode(text)}';
    final js = '(() => {'
        'const el = document.querySelector(${jsonEncode(selector)});'
        'if (!el) return "not_found";'
        'const proto = el instanceof HTMLTextAreaElement'
        ' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;'
        'const setter = Object.getOwnPropertyDescriptor(proto, "value").set;'
        'setter.call(el, $valueJs);'
        'el.dispatchEvent(new Event("input", {bubbles: true}));'
        'el.dispatchEvent(new Event("change", {bubbles: true}));'
        'return "typed:" + el.value; })()';
    final r = await webView.runJsReturning(js);
    final s = r.toString();
    if (s.contains('not_found')) {
      return _fail('WebView 中未找到输入元素 $selector（未输入）');
    }
    return _ok('已向 $selector 输入文本，当前值：$s');
  }

  /// B10：hover 悬停（mouseover/mouseenter/mousemove 事件序列）。
  Future<Map<String, dynamic>> _hover(Map<String, dynamic> args) async {
    final selector = (args['selector'] ?? '').toString();
    final v = await _post('/api/browser/action', <String, dynamic>{
      'type': 'hover',
      'target': selector,
    });
    if (v['ok'] != true) {
      return _fail('hover 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    final js = '(() => {'
        'const el = document.querySelector(${jsonEncode(selector)});'
        'if (!el) return "not_found";'
        'const r = el.getBoundingClientRect();'
        'const o = {bubbles: true, cancelable: true,'
        ' clientX: r.x + r.width / 2, clientY: r.y + r.height / 2};'
        'el.dispatchEvent(new MouseEvent("mouseover", o));'
        'el.dispatchEvent(new MouseEvent("mouseenter", {...o, bubbles: false}));'
        'el.dispatchEvent(new MouseEvent("mousemove", o));'
        'return "hovered"; })()';
    final r = await webView.runJsReturning(js);
    if (!r.toString().contains('hovered')) {
      return _fail('WebView 中未找到元素 $selector（未悬停）');
    }
    return _ok('已在 $selector 上触发 hover（mouseover/mouseenter/mousemove）');
  }

  /// B10：拖拽（按中心坐标模拟 pointer/mouse 完整 down→move→up 序列）。
  Future<Map<String, dynamic>> _drag(Map<String, dynamic> args) async {
    final from = (args['from_selector'] ?? '').toString();
    final to = (args['to_selector'] ?? '').toString();
    final v = await _post(
        '/api/browser/action', <String, dynamic>{'type': 'drag', 'target': from});
    if (v['ok'] != true) {
      return _fail('drag 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    final js = '(() => {'
        'const a = document.querySelector(${jsonEncode(from)});'
        'const b = document.querySelector(${jsonEncode(to)});'
        'if (!a || !b) return a ? "to_not_found" : "from_not_found";'
        'const ra = a.getBoundingClientRect(), rb = b.getBoundingClientRect();'
        'const x1 = ra.x + ra.width / 2, y1 = ra.y + ra.height / 2;'
        'const x2 = rb.x + rb.width / 2, y2 = rb.y + rb.height / 2;'
        'const mk = (type, x, y) => new PointerEvent(type, {bubbles: true,'
        ' cancelable: true, isPrimary: true, pointerId: 1, pointerType: "mouse",'
        ' clientX: x, clientY: y});'
        'a.dispatchEvent(mk("pointerdown", x1, y1));'
        'a.dispatchEvent(new MouseEvent("mousedown",'
        ' {bubbles: true, cancelable: true, clientX: x1, clientY: y1}));'
        'const steps = 5;'
        'for (let i = 1; i <= steps; i++) {'
        ' const x = x1 + (x2 - x1) * i / steps, y = y1 + (y2 - y1) * i / steps;'
        ' a.dispatchEvent(mk("pointermove", x, y));'
        ' document.elementFromPoint(x, y)'
        '  ?.dispatchEvent(new MouseEvent("mousemove",'
        '   {bubbles: true, cancelable: true, clientX: x, clientY: y}));}'
        'b.dispatchEvent(mk("pointerup", x2, y2));'
        'b.dispatchEvent(new MouseEvent("mouseup",'
        ' {bubbles: true, cancelable: true, clientX: x2, clientY: y2}));'
        'return "dragged"; })()';
    final r = await webView.runJsReturning(js);
    final s = r.toString();
    if (s.contains('from_not_found')) {
      return _fail('WebView 中未找到起点元素 $from（未拖拽）');
    }
    if (s.contains('to_not_found')) {
      return _fail('WebView 中未找到终点元素 $to（未拖拽）');
    }
    return _ok('已把 $from 拖拽到 $to（pointer down→move×5→up 完整序列）');
  }

  /// B10：读取 console 捕获（首次自动注入拦截器，最多 200 条）。
  Future<Map<String, dynamic>> _console(Map<String, dynamic> args) async {
    final clear = args['clear'] != false;
    final v = await _post(
        '/api/browser/action', <String, dynamic>{'type': 'console'});
    if (v['ok'] != true) {
      return _fail('console 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    const inject = '(() => {'
        'if (window.__agnConsoleHooked) return "hooked";'
        'const log = [];'
        'for (const m of ["log", "warn", "error", "info"]) {'
        ' const orig = console[m].bind(console);'
        ' console[m] = (...a) => {'
        '  if (log.length < 200) log.push(m + "|" + a.join(" ").substring(0, 300));'
        '  orig(...a);};}'
        'window.__agnConsoleLog = log;'
        'window.__agnConsoleHooked = true;'
        'return "hooked"; })()';
    await webView.runJsReturning(inject);
    final r = (await webView.runJsReturning(clear
            ? 'JSON.stringify((window.__agnConsoleLog || []).splice(0))'
            : 'JSON.stringify(window.__agnConsoleLog || [])'))
        .toString();
    return _ok('[console 捕获] 条数上限 200，clear=$clear\n$r');
  }

  /// B10：读取网络请求捕获（首次自动注入 fetch/XHR 拦截器，最多 100 条）。
  Future<Map<String, dynamic>> _network(Map<String, dynamic> args) async {
    final clear = args['clear'] != false;
    final v = await _post(
        '/api/browser/action', <String, dynamic>{'type': 'network'});
    if (v['ok'] != true) {
      return _fail('network 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    const inject = '(() => {'
        'if (window.__agnNetHooked) return "hooked";'
        'const log = [];'
        'const of = window.fetch;'
        'if (of) window.fetch = async (...a) => {'
        ' try { const r = await of(...a);'
        '  if (log.length < 100)'
        '   log.push("fetch|" + (a[0] && a[0].toString() || "") + "|" + r.status);'
        '  return r; }'
        ' catch (e) { if (log.length < 100)'
        '  log.push("fetch|" + a[0] + "|ERR"); throw e; }};'
        'const oo = XMLHttpRequest.prototype.open;'
        'XMLHttpRequest.prototype.open = function (m, u) {'
        ' if ((window.__agnNetLog || []).length < 100)'
        '  (window.__agnNetLog = window.__agnNetLog || [])'
        '   .push("xhr|" + m + "|" + u);'
        ' return oo.apply(this, arguments);};'
        'window.__agnNetLog = log;'
        'window.__agnNetHooked = true;'
        'return "hooked"; })()';
    await webView.runJsReturning(inject);
    final r = (await webView.runJsReturning(clear
            ? 'JSON.stringify((window.__agnNetLog || []).splice(0))'
            : 'JSON.stringify(window.__agnNetLog || [])'))
        .toString();
    return _ok('[network 捕获] 条数上限 100，clear=$clear\\n$r');
  }

  /// B10：设置 JS 对话框（alert/confirm/prompt）自动处理策略。
  ///
  /// WebView 原生 onJavaScriptDialog 在页面创建时绑定，本工具把策略
  /// 写入 window.__agnDialogStrategy 供页面级 JS confirm/prompt 重定向；
  /// WebView 层处理需 B11（Userscript bootstrap）扩展，此处如实标注。
  Future<Map<String, dynamic>> _dialog(Map<String, dynamic> args) async {
    final strategy = (args['strategy'] ?? 'accept').toString().toLowerCase();
    final promptText = (args['prompt_text'] ?? '').toString();
    if (!const <String>['none', 'accept', 'dismiss'].contains(strategy)) {
      return _fail('strategy 仅支持 none / accept / dismiss（当前：$strategy）');
    }
    final v = await _post('/api/browser/action', <String, dynamic>{
      'type': 'dialog',
      'target': strategy,
    });
    if (v['ok'] != true) {
      return _fail('dialog 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    final js = '(() => {'
        'window.__agnDialogStrategy = ${jsonEncode(strategy)};'
        'window.__agnDialogPromptText = ${jsonEncode(promptText)};'
        'return window.__agnDialogStrategy; })()';
    await webView.runJsReturning(js);
    return _ok('对话框自动处理策略已设为 $strategy'
        '${promptText.isEmpty ? '' : '，prompt 回填文本已设'}。'
        '（注：覆盖页面级 confirm/prompt 重定向；WebView 原生对话框'
        '需在浏览器 Agent 页面设置中配置，后续 B11 扩展）');
  }

  /// B66：一次性填多个输入框（每项 setValue + input/change 事件）。
  ///
  /// fields 为 JSON 数组字符串 [{"selector":"...","value":"..."},...]；
  /// 语义化成 JSON 后注入页面（由页面 JS 逐项执行），逐项回传结果。
  Future<Map<String, dynamic>> _fillForm(Map<String, dynamic> args) async {
    final fieldsRaw = (args['fields'] ?? '').toString();
    if (fieldsRaw.trim().isEmpty) {
      return _fail('fields 参数为空（不执行任何填写）');
    }
    dynamic fields;
    try {
      fields = jsonDecode(fieldsRaw);
    } catch (e) {
      return _fail('fields 不是合法 JSON 数组：$e（不执行任何填写）');
    }
    if (fields is! List || fields.isEmpty) {
      return _fail('fields 必须是非空 JSON 数组（不执行任何填写）');
    }
    for (final f in fields) {
      if (f is! Map || f['selector'] == null) {
        return _fail('fields 每项必须是含 selector 的对象（不执行任何填写）');
      }
    }
    final v = await _post(
        '/api/browser/action', <String, dynamic>{'type': 'fill_form'});
    if (v['ok'] != true) {
      return _fail('fill_form 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    // 页面侧逐项执行：原生 value setter（兼容 React/Vue 受控组件）
    // + input/change 事件；selector 未命中如实回传 not_found。
    final js = '(() => {'
        'const fs = ${jsonEncode(fields)};'
        'const out = [];'
        'for (const f of fs) {'
        ' const el = document.querySelector(f.selector);'
        ' if (!el) { out.push(f.selector + "|not_found"); continue; }'
        ' const proto = el instanceof HTMLTextAreaElement'
        ' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;'
        ' const setter = Object.getOwnPropertyDescriptor(proto, "value").set;'
        ' setter.call(el, f.value == null ? "" : String(f.value));'
        ' el.dispatchEvent(new Event("input", {bubbles: true}));'
        ' el.dispatchEvent(new Event("change", {bubbles: true}));'
        ' out.push(f.selector + "|" + el.value); }'
        'return JSON.stringify(out); })()';
    final r = (await webView.runJsReturning(js)).toString();
    return _ok('[fill_form] 已处理 ${fields.length} 个字段，逐项结果：\n$r');
  }

  /// B66：选中下拉框选项（值匹配优先，label=true 时按文本匹配）。
  Future<Map<String, dynamic>> _selectOption(
      Map<String, dynamic> args) async {
    final selector = (args['selector'] ?? '').toString();
    final value = (args['value'] ?? '').toString();
    final byLabel = args['label'] == true;
    if (selector.trim().isEmpty || value.isEmpty) {
      return _fail('selector / value 参数缺失（不执行任何选择）');
    }
    final v = await _post('/api/browser/action', <String, dynamic>{
      'type': 'select_option',
      'target': selector,
    });
    if (v['ok'] != true) {
      return _fail('select_option 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    final js = '(() => {'
        'const el = document.querySelector(${jsonEncode(selector)});'
        'if (!el) return "not_found";'
        'const target = ${jsonEncode(value)};'
        'let opt = [...el.options].find(o => o.value === target);'
        'if (!opt) opt = [...el.options].find(o => o.text === target);'
        'if (!opt) return "option_not_found";'
        'const proto = el instanceof HTMLSelectElement'
        ' ? HTMLSelectElement.prototype : Object.prototype;'
        'const setter = proto === Object.prototype'
        ' ? null : Object.getOwnPropertyDescriptor(proto, "value")?.set;'
        'if (setter) setter.call(el, opt.value); else el.value = opt.value;'
        'el.dispatchEvent(new Event("input", {bubbles: true}));'
        'el.dispatchEvent(new Event("change", {bubbles: true}));'
        'return "selected:" + el.value; })()';
    final r = (await webView.runJsReturning(js)).toString();
    final s = r.toString();
    if (s.contains('not_found')) {
      return _fail('未找到 select 元素或选项 '
          '${byLabel ? '(按文本匹配)' : '(按 value 匹配)'}（未选择）');
    }
    return _ok('已选中 $selector 的选项：$s');
  }

  /// B66：文件上传——WebView 无法程序化触发系统文件选择器（安全限制），
  /// 如实返回 needs_manual，绝不伪造上传成功。
  Future<Map<String, dynamic>> _fileUpload(Map<String, dynamic> args) async {
    final selector = (args['selector'] ?? '').toString();
    if (selector.trim().isEmpty) {
      return _fail('selector 参数缺失（不执行任何动作）');
    }
    final v = await _post('/api/browser/action', <String, dynamic>{
      'type': 'file_upload',
      'target': selector,
    });
    if (v['ok'] != true) {
      return _fail('file_upload 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    // 如实探测：确认元素存在且为 file 控件，再给用户精确指引。
    final js = '(() => {'
        'const el = document.querySelector(${jsonEncode(selector)});'
        'if (!el) return "not_found";'
        'if (!el.type || el.type.toLowerCase() !== "file")'
        ' return "not_file_input";'
        'return "file_input_ready"; })()';
    final r = (await webView.runJsReturning(js)).toString();
    if (r == 'not_found') {
      return _fail('未找到元素 $selector（不上传）');
    }
    if (r == 'not_file_input') {
      return _fail('$selector 不是 input[type=file]（不上传）');
    }
    return _fail('needs_manual：WebView 不能程序化触发系统文件选择器'
        '（安全限制，无法绕过）。请用户在浏览器 Agent 页面手动点击 '
        '$selector 完成文件选择，本工具不伪造上传成功。');
  }

  /// B66：执行用户 JS 语句块并返回末值（与 evaluate 等价的自由入口）。
  Future<Map<String, dynamic>> _runCode(Map<String, dynamic> args) async {
    final code = (args['code'] ?? '').toString();
    if (code.trim().isEmpty) {
      return _fail('code 参数为空（不执行任何代码）');
    }
    final v = await _post(
        '/api/browser/action', <String, dynamic>{'type': 'run_code'});
    if (v['ok'] != true) {
      return _fail('run_code 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    // 语句块 → IIFE：最后一个表达式的值作为返回值。
    final js = '(() => { $code })()';
    final r = await webView.runJsReturning(js);
    var out = r.toString();
    if (out.length > 4000) out = '${out.substring(0, 4000)}…';
    return _ok('[run_code] $out');
  }

  /// B66：轮询等待页面条件满足（JS 表达式真值即满足；默认 10s，上限 60s）。
  Future<Map<String, dynamic>> _waitFor(Map<String, dynamic> args) async {
    final condition = (args['condition'] ?? '').toString();
    if (condition.trim().isEmpty) {
      return _fail('condition 参数为空（不执行任何轮询）');
    }
    final timeoutSec = clampWaitTimeout(args['timeout']);
    final v = await _post('/api/browser/action', <String, dynamic>{
      'type': 'wait_for',
      'target': condition,
    });
    if (v['ok'] != true) {
      return _fail('wait_for 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    // 真值判定一律用 !!(...) 兜底（表达式可能丢括号）。
    final check = '(() => { try { return !!($condition); }'
        ' catch (e) { return "__ERR__" + e; } })()';
    final deadline = DateTime.now().add(Duration(seconds: timeoutSec));
    int polls = 0;
    while (DateTime.now().isBefore(deadline)) {
      polls++;
      final r = await webView.runJsReturning(check);
      final s = r.toString();
      if (!s.startsWith('__ERR__')) {
        if (s == 'true') {
          return _ok('[wait_for] 条件满足（第 $polls 次轮询，condition=$condition）');
        }
        // WebView 可能返回 'true'/1 等：仅 'true' 字符串为真。
      } else {
        return _fail('condition 表达式执行异常：${s.substring(8)}（停止轮询）');
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    return _fail('[wait_for] 超时 ${timeoutSec}s 后条件仍不满足'
        '（共轮询 $polls 次，condition=$condition）');
  }

  /// B66：读取/调整 WebView 视口尺寸（逻辑像素）。
  ///
  /// 布局由页面 Scaffold 决定，本工具把目标尺寸写入 window.__agnViewport
  /// （页面 CSS 可读），不传 w/h 时只读当前值。
  Future<Map<String, dynamic>> _resize(Map<String, dynamic> args) async {
    final w = args['width'];
    final h = args['height'];
    if ((w != null && w is! num) || (h != null && h is! num)) {
      return _fail('width / height 必须是数字（不执行任何动作）');
    }
    final v = await _post(
        '/api/browser/action', <String, dynamic>{'type': 'resize'});
    if (v['ok'] != true) {
      return _fail('resize 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    final setPart = (w != null || h != null)
        ? 'window.__agnViewport = {'
            'w: ${w ?? 'window.__agnViewport ? window.__agnViewport.w : window.innerWidth'},'
            'h: ${h ?? 'window.__agnViewport ? window.__agnViewport.h : window.innerHeight'}};'
        : '';
    final js = '(() => { $setPart'
        'return JSON.stringify({'
        'viewport: window.__agnViewport || null,'
        'inner: {w: window.innerWidth, h: window.innerHeight},'
        'screen: {w: window.screen.width, h: window.screen.height}}); })()';
    final r = (await webView.runJsReturning(js)).toString();
    return _ok('[resize] width/height=${w ?? '未设'}×${h ?? '未设'}，'
        '当前视口与屏幕：$r');
  }

  /// B66：读取 Performance API resource 条目（不注入拦截器，最多 50 条）。
  Future<Map<String, dynamic>> _networkRequests(
      Map<String, dynamic> args) async {
    final v = await _post(
        '/api/browser/action', <String, dynamic>{'type': 'network_requests'});
    if (v['ok'] != true) {
      return _fail('network_requests 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    const js = '(() => {'
        'if (!window.performance || !performance.getEntriesByType)'
        ' return "unavailable";'
        'const rs = performance.getEntriesByType("resource").slice(-50);'
        'return JSON.stringify(rs.map(e => ({'
        ' url: (e.name || "").substring(0, 200),'
        ' type: e.initiatorType || "",'
        ' bytes: e.transferSize || 0,'
        ' duration: Math.round(e.duration || 0)}))); })()';
    final r = (await webView.runJsReturning(js)).toString();
    if (r == 'unavailable') {
      return _fail('页面不支持 performance.getEntriesByType（无法读取）');
    }
    return _ok('[network_requests] Performance API 最近 50 条：\n$r');
  }

  /// B66：标签列表管理（页面栈）。
  ///
  /// action=list / switch / new / close。栈维护在进程内内存
  /// （executor 实例），BrowserAgentScreen 顺序导航自动入栈，
  /// 单 WebView 同一时刻只有 active tab 处于渲染。
  final List<Map<String, String>> _tabStack = <Map<String, String>>[
    <String, String>{'url': 'about:blank', 'title': ''}
  ];
  int _activeTab = 0;

  Future<Map<String, dynamic>> _tabs(Map<String, dynamic> args) async {
    final action = (args['action'] ?? 'list').toString().toLowerCase();
    if (!const <String>['list', 'switch', 'new', 'close'].contains(action)) {
      return _fail('action 仅支持 list / switch / new / close（当前：$action）');
    }
    final v = await _post('/api/browser/action', <String, dynamic>{
      'type': 'tabs',
      'target': action,
    });
    if (v['ok'] != true) {
      return _fail('tabs 动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    switch (action) {
      case 'list':
        final lines = <String>[
          for (var i = 0; i < _tabStack.length; i++)
            '${i == _activeTab ? '*' : ' '} [$i] '
            '${_tabStack[i]['title']!.isEmpty ? _tabStack[i]['url']! : _tabStack[i]['title']!}',
        ];
        return _ok('[tabs] ${_tabStack.length} 个标签（* 为当前）：\n'
            '${lines.join('\n')}');
      case 'switch':
        final idx = _asIndex(args['tab_index']);
        if (idx == null || idx < 0 || idx >= _tabStack.length) {
          return _fail('tab_index 无效（当前 ${_tabStack.length} 个标签，'
              '有效范围 0..${_tabStack.length - 1}）');
        }
        _activeTab = idx;
        await webView.loadUrl(_tabStack[idx]['url']!);
        return _ok('[tabs] 已切换到标签 [$idx] '
            '${_tabStack[idx]['url']}（单 WebView 重载当前页）');
      case 'new':
        final raw = (args['url'] ?? '').toString();
        if (raw.trim().isEmpty) {
          return _fail('action=new 需要 url（未打开新标签）');
        }
        // 新标签与 navigate 同链路：URL 先过服务端校验。
        final chk = await _post('/api/browser/url', <String, dynamic>{'url': raw});
        if (chk['ok'] != true) {
          return _fail('URL 校验未通过：${chk['error'] ?? '未知原因'}（未打开）');
        }
        final url = (chk['url'] ?? raw).toString();
        _tabStack.add(<String, String>{'url': url, 'title': ''});
        _activeTab = _tabStack.length - 1;
        await webView.loadUrl(url);
        return _ok('[tabs] 已打开新标签 [${_tabStack.length - 1}] $url 并激活');
      case 'close':
        if (_tabStack.length <= 1) {
          return _fail('只剩最后一个标签，不能关闭（保底标签）');
        }
        final idx = _asIndex(args['tab_index']);
        var target = idx ?? _activeTab;
        if (target < 0 || target >= _tabStack.length) {
          return _fail('tab_index 无效（有效范围 0..${_tabStack.length - 1}）');
        }
        final removed = _tabStack.removeAt(target);
        if (_activeTab >= _tabStack.length) {
          _activeTab = _tabStack.length - 1;
        }
        await webView.loadUrl(_tabStack[_activeTab]['url']!);
        return _ok('[tabs] 已关闭标签 [$target] ${removed['url']}，'
            '当前激活 [$_activeTab]');
    }
    return _fail('tabs 未知 action：$action（不执行任何动作）');
  }

  int? _asIndex(dynamic v) => v is num ? v.toInt() : null;

  Future<Map<String, dynamic>> _navigate(Map<String, dynamic> args) async {
    final raw = (args['url'] ?? '').toString();
    final v = await _post('/api/browser/url', <String, dynamic>{'url': raw});
    if (v['ok'] != true) {
      return _fail('URL 校验未通过：${v['error'] ?? '未知原因'}（未打开页面）');
    }
    final url = (v['url'] ?? raw).toString();
    await webView.loadUrl(url);
    // B66：顺序导航自动入栈（标签列表与页面导航保持一致）。
    if (_tabStack.length == 1 && _tabStack[0]['url'] == 'about:blank') {
      _tabStack[0] = <String, String>{'url': url, 'title': ''};
    } else {
      _tabStack[_activeTab] = <String, String>{'url': url, 'title': ''};
    }
    return _ok('已在 WebView 打开 $url（服务端 URL 规范化通过，host=${v['host'] ?? ''}）');
  }

  Future<Map<String, dynamic>> _click(Map<String, dynamic> args) async {
    final selector = (args['selector'] ?? '').toString();
    final v = await _post('/api/browser/action', <String, dynamic>{
      'type': 'click',
      'target': selector,
    });
    if (v['ok'] != true) {
      return _fail('点击动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    // jsonEncode 防选择器里的引号/括号破坏 JS 字面量。
    final js = '(() => { const el = document.querySelector(${jsonEncode(selector)}); '
        'if (!el) return "not_found"; el.click(); return "clicked"; })()';
    final r = await webView.runJsReturning(js);
    final clicked = r.toString().contains('clicked');
    return clicked
        ? _ok('已在 WebView 点击元素 $selector')
        : _fail('WebView 中未找到元素 $selector（未点击）');
  }

  Future<Map<String, dynamic>> _scroll(Map<String, dynamic> args) async {
    final dir = (args['direction'] ?? 'down').toString().toLowerCase();
    final amount = (args['amount'] is num)
        ? (args['amount'] as num).toInt().abs()
        : 600;
    final v = await _post('/api/browser/action', <String, dynamic>{
      'type': 'scroll',
      'target': dir,
    });
    if (v['ok'] != true) {
      return _fail('滚屏动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    final delta = dir == 'up' ? -amount : amount;
    await webView.runJs('window.scrollBy(0, $delta)');
    return _ok('已${dir == 'up' ? '向上' : '向下'}滚动 $amount px');
  }

  Future<Map<String, dynamic>> _extract(Map<String, dynamic> args) async {
    final kind = (args['kind'] ?? 'text').toString().toLowerCase();
    final v = await _post('/api/browser/action', <String, dynamic>{
      'type': 'extract',
      'target': kind,
    });
    if (v['ok'] != true) {
      return _fail('抽取动作校验未通过：${v['error'] ?? '未知原因'}');
    }
    late final String js;
    switch (kind) {
      case 'title':
        js = 'document.title';
        break;
      case 'links':
        js = 'JSON.stringify(Array.from(document.querySelectorAll("a"))'
            '.map(a => a.href).slice(0, 200))';
        break;
      default:
        js = 'document.body ? document.body.innerText.substring(0, 5000) : ""';
    }
    final content = (await webView.runJsReturning(js)).toString();
    // 用真实 DOM outerHTML 走服务端静态元数据端点（如实标注非渲染结果）。
    final html = (await webView.runJsReturning(
            'document.documentElement ? '
            'document.documentElement.outerHTML.substring(0, 200000) : ""'))
        .toString();
    final meta = await _post(
        '/api/browser/metadata', <String, dynamic>{'html': html});
    final title = meta['title']?.toString() ?? '';
    final desc = meta['description']?.toString() ?? '';
    final links = meta['links'] is List
        ? (meta['links'] as List).take(20).toList()
        : <dynamic>[];
    final linkCount = meta['link_count'] ?? links.length;
    return _ok(<String>[
      '[浏览器抽取] kind=$kind · WebView 真渲染结果',
      if (title.isNotEmpty) '页面标题: $title',
      if (desc.isNotEmpty) '描述: $desc',
      '链接数: $linkCount',
      if (links.isNotEmpty) '链接样例: ${links.join(', ')}',
      '--- 内容 ---',
      content,
    ].join('\n'));
  }
}
