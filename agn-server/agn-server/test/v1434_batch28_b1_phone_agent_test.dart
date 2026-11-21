// v1.4.34 · 审计 B1：视觉 GUI 自动化代理循环（第二十八批）。
//
// 验证（自包含，纯本地）：
//   T1) kPhoneAgentTools 白名单：只含观察+输入+反馈，无 delegate/终端/文件写；
//   T2) phoneAgentPrompt：含任务文本 + 循环协议 + DONE 汇报格式 + 轮数上限；
//   T3) phoneAgentTools 裁剪：白名单内保留 / 白名单外剔除（不放大权限）；
//   T4) parsePhoneAgentAction · 标准结构 tool_calls（name+arguments 字符串解析）；
//   T5) parsePhoneAgentAction · JSON 块（```json 围栏 / tool+args 字段 / thought）；
//   T6) parsePhoneAgentAction · JSON 块白名单外工具 → 回落纯文本思考；
//   T7) parsePhoneAgentAction · DONE: xxx → done+done_text；
//   T8) parsePhoneAgentAction · 纯文本 → thought 记录不行动；
//   T9) parsePhoneAgentAction · 坏 JSON 字符串 arguments → 空参数不抛异常；
//   T10) shouldContinuePhoneLoop：done/cancelled/上限 三终止 + 未到上限继续；
//   T11) phoneAgentStopReason：cancelled/done/max_rounds 如实标注；
//   T12) phoneAgentLogLine：成功/失败前缀 + 输出截断 80 字符 + thought 追加；
//   T13) _extractJsonBlock 边界：嵌套平衡 / 字符串含 } / 不平衡→null；
//   I1) runPhoneAgent 集成（mock 上游）：两轮 tap→DONE 完整循环 + trace 逐步；
//   I2) runPhoneAgent 上游失败 → ok:false + rounds_used 如实 + 不伪造；
//   I3) runPhoneAgent 轮数上限耗尽（无 DONE）→ stop_reason=max_rounds + 不伪造 ok。
library;
import 'dart:convert';
import 'package:agn_server/phone_agent.dart';
import 'package:test/test.dart';
import 'package:agn_server/llm.dart';
import 'package:agn_server/store.dart';
import 'dart:io';

void main() {
  group('T. 纯函数层', () {
    test('T1 白名单只含观察+输入+反馈', () {
      expect(kPhoneAgentTools.containsAll(
          ['screenshot', 'ui_tree_dump', 'tap', 'swipe', 'input_text',
           'ui_click_text', 'ui_scroll', 'press_key', 'show_toast']), isTrue);
      expect(kPhoneAgentTools.contains('delegate_agent'), isFalse,
          reason: '不隐式递归');
      expect(kPhoneAgentTools.contains('terminal'), isFalse, reason: '无终端');
      expect(kPhoneAgentTools.contains('write_file'), isFalse, reason: '无文件写');
      expect(kPhoneAgentTools.any((t) => t.startsWith('browser_')), isFalse,
          reason: '无浏览器（设备代理专用）');
    });
    test('T2 prompt 含任务+协议+DONE+上限', () {
      final p = phoneAgentPrompt('打开设置', maxRounds: 5);
      expect(p.contains('打开设置'), isTrue);
      expect(p.contains('DONE:'), isTrue);
      expect(p.contains('screenshot'), isTrue);
      expect(p.contains('ui_tree_dump'), isTrue);
      expect(p.contains('5'), isTrue);
    });
    test('T3 工具裁剪白名单化', () {
      final schemas = [
        {
          'type': 'function',
          'function': {'name': 'tap', 'parameters': {}},
        },
        {
          'type': 'function',
          'function': {'name': 'terminal', 'parameters': {}},
        },
        {
          'type': 'function',
          'function': {'name': 'screenshot', 'parameters': {}},
        },
        {'type': 'function', 'function': {'name': '', 'parameters': {}}},
        {'bad': true},
      ];
      final out = phoneAgentTools(schemas);
      expect(out.length, 2);
      expect(out.map((s) => s['function']['name']).toSet(), {'tap', 'screenshot'});
    });
    test('T4 解析·标准 tool_calls 结构', () {
      final a = parsePhoneAgentAction('ignored', toolCalls: [
        {
          'id': 'c1',
          'name': 'tap',
          'args': {'x': 100, 'y': 200},
        },
      ]);
      expect(a['tool_name'], 'tap');
      expect(a['tool_args'], {'x': 100, 'y': 200});
      expect(a['done'], isFalse);
    });
    test('T5 解析·JSON 块（围栏+tool+args+thought）', () {
      const text = '先看一下屏幕\n'
          '```json\n'
          '{"tool": "ui_click_text", "args": {"text": "设置"}, '
          '"thought": "找到设置按钮"}\n'
          '```';
      final a = parsePhoneAgentAction(text);
      expect(a['tool_name'], 'ui_click_text');
      expect(a['tool_args'], {'text': '设置'});
      expect(a['thought'], '找到设置按钮');
      expect(a['done'], isFalse);
    });
    test('T6 解析·白名单外工具回落思考', () {
      const text = '{"tool": "terminal", "args": {"command": "rm -rf"}}';
      final a = parsePhoneAgentAction(text);
      expect(a['tool_name'], isEmpty, reason: '白名单外不行动');
      expect(a['thought'], isNotEmpty, reason: '内容记录为思考');
      expect(a['done'], isFalse);
    });
    test('T7 解析·DONE 汇报', () {
      final a = parsePhoneAgentAction('任务完成，已在关于手机页。\nDONE: 已打开设置→关于手机');
      expect(a['done'], isTrue);
      expect(a['done_text'], '已打开设置→关于手机');
      expect(a['tool_name'], isEmpty);
    });
    test('T8 解析·纯文本=中间思考', () {
      final a = parsePhoneAgentAction('屏幕上看到了设置图标，下一步点击它');
      expect(a['tool_name'], isEmpty);
      expect(a['thought'], isNotEmpty);
      expect(a['done'], isFalse);
    });
    test('T9 解析·坏 arguments 字符串容错', () {
      final a = parsePhoneAgentAction('x', toolCalls: [
        {'name': 'tap', 'arguments': '{broken json'},
      ]);
      expect(a['tool_name'], 'tap');
      expect(a['tool_args'], isEmpty, reason: '解析失败空参数不抛');
    });
    test('T10 循环终止判定', () {
      // 未到上限未完成 → 继续
      expect(
          shouldContinuePhoneLoop(round: 0, maxRounds: 10, done: false), isTrue);
      // done → 停
      expect(shouldContinuePhoneLoop(round: 0, maxRounds: 10, done: true),
          isFalse);
      // 取消 → 停
      expect(
          shouldContinuePhoneLoop(
              round: 0, maxRounds: 10, done: false, cancelled: true),
          isFalse);
      // 到上限 → 停
      expect(shouldContinuePhoneLoop(round: 9, maxRounds: 10, done: false),
          isFalse);
    });
    test('T11 stop_reason 如实标注', () {
      expect(
          phoneAgentStopReason(
              done: false, round: 0, maxRounds: 10, cancelled: true),
          'cancelled');
      expect(phoneAgentStopReason(done: true, round: 3, maxRounds: 10), 'done');
      expect(phoneAgentStopReason(done: false, round: 9, maxRounds: 10),
          'max_rounds');
    });
    test('T12 日志行格式', () {
      final ok = phoneAgentLogLine(1, 'tap', {'success': true, 'output': 'ok'});
      expect(ok.startsWith('R1 ✓ tap'), isTrue);
      final fail =
          phoneAgentLogLine(2, 'tap', {'success': false, 'output': '失败'});
      expect(fail.startsWith('R2 ✗ tap'), isTrue);
      final long = phoneAgentLogLine(3, 'screenshot',
          {'success': true, 'output': 'x' * 200});
      expect(long.contains('…'), isTrue, reason: '超长输出截断');
      final withT = phoneAgentLogLine(4, 'tap',
          {'success': true, 'output': 'ok'}, thought: '找到按钮');
      expect(withT.contains('找到按钮'), isTrue);
    });
    test('T13 JSON 块提取边界', () {
      // 嵌套平衡
      final a = parsePhoneAgentAction(
          '{"tool":"tap","args":{"p":{"x":1}}}');
      expect(a['tool_name'], 'tap');
      // 不平衡 → null → 回落纯文本
      final b = parsePhoneAgentAction('{"tool":"tap","args":');
      expect(b['tool_name'], isEmpty);
    });
  });

  group('I. 集成（mock 上游循环）', () {
    late Directory tmp;
    late Store store;
    late LlmService svc;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('agn-b1-');
      store = Store(tmp.path)..seed();
      // 配置 mock 上游提供商/模型/Key
      store.providers.add({
        'name': 'mock',
        'base': 'http://127.0.0.1:19999',
        'protocol': 'openai',
      });
      store.models.add({'id': 'mock-model', 'prov': 'mock', 'on': true});
      store.keys.add({
        'kid': 'k1', 'realKey': 'sk-test', 'prov': 'mock', 'status': 'available',
        'req': 0, 'ok': 0, 'fail': 0, 'rpm': 0, 'tpm': 0, 'tftt': 0,
      });
      svc = LlmService(store);
    });
    tearDown(() {
      tmp.deleteSync(recursive: true);
    });
    test('I1 两轮循环 tap→DONE 完整执行', () async {
      // mock 上游：第 1 轮返回 tool_call(tap)，第 2 轮返回 DONE
      var call = 0;
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) async {
        call++;
        String body;
        if (call == 1) {
          body = jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': '看到桌面，点击设置',
                  'tool_calls': [
                    {
                      'id': 'tc1',
                      'type': 'function',
                      'function': {
                        'name': 'ui_click_text',
                        'arguments': '{"text": "设置"}',
                      },
                    },
                  ],
                },
                'finish_reason': 'tool_calls',
              }
            ],
          });
        } else {
          body = jsonEncode({
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': 'DONE: 已点击设置，进入设置页',
                },
                'finish_reason': 'stop',
              }
            ],
          });
        }
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(body);
        await req.response.close();
      });
      try {
        // 动态改 base 到实际端口
        store.providers.first['base'] = 'http://127.0.0.1:${server.port}';
        final r = await svc.runPhoneAgent(task: '打开设置', maxRounds: 4);
        expect(r['ok'], isTrue, reason: '两轮内完成');
        expect(r['done'], isTrue);
        expect(r['report'], '已点击设置，进入设置页');
        expect(r['rounds_used'], 2);
        expect(r['stop_reason'], 'done');
        expect((r['trace'] as List).isNotEmpty, isTrue, reason: '有执行轨迹');
        expect(call, 2, reason: '上游恰好两次调用');
      } finally {
        await server.close();
      }
    });
    test('I2 上游失败如实返回不伪造', () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) async {
        req.response.statusCode = 500;
        await req.response.close();
      });
      try {
        store.providers.first['base'] = 'http://127.0.0.1:${server.port}';
        final r = await svc.runPhoneAgent(task: '打开设置', maxRounds: 3);
        expect(r['ok'], isFalse);
        expect(r['stop_reason'], 'upstream_error');
        expect((r['error'] as String).contains('失败'), isTrue);
        expect(r['rounds_used'], 0, reason: '第 1 轮就没成功');
      } finally {
        await server.close();
      }
    });
    test('I3 轮数上限耗尽不伪造完成', () async {
      // mock 上游：永远返回无行动纯文本思考
      final server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) async {
        final body = jsonEncode({
          'choices': [
            {
              'message': {'role': 'assistant', 'content': '正在思考下一步…'},
              'finish_reason': 'stop',
            }
          ],
        });
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType.json;
        req.response.write(body);
        await req.response.close();
      });
      try {
        store.providers.first['base'] = 'http://127.0.0.1:${server.port}';
        final r = await svc.runPhoneAgent(task: '打开设置', maxRounds: 2);
        expect(r['ok'], isFalse, reason: '没有 DONE 不伪造 ok');
        expect(r['done'], isFalse);
        expect(r['stop_reason'], 'max_rounds');
        expect((r['error'] as String).contains('未伪造'), isTrue);
        expect(r['rounds_used'], 2);
      } finally {
        await server.close();
      }
    });
  });
}