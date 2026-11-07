// v1.4.4 回归：网关策略引擎 + Anthropic↔OpenAI 协议互译。
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/gateway.dart';
import 'package:agn_server/store.dart';
import 'package:agn_server/strategy.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

/// 互译函数不依赖 store 状态——临时 seeded store 即可
GatewayApi _gw() {
  final dir = Directory.systemTemp.createTempSync('agn-gw-test');
  addTearDown(() => dir.deleteSync(recursive: true));
  final s = Store(dir.path)..seed();
  return GatewayApi(s);
}

void main() {
  test('coolSecondsFor：429 Retry-After / 401·403·配额 30s / 5xx 5s', () {
    expect(coolSecondsFor(429, {'retry-after': '17'}, ''), 17);
    expect(coolSecondsFor(429, {}, 'rate limited'), 30);
    expect(coolSecondsFor(429, {}, 'insufficient_quota'), 30);
    expect(coolSecondsFor(401, {}, 'invalid api key'), 30);
    expect(coolSecondsFor(403, {}, 'forbidden'), 30);
    expect(coolSecondsFor(500, {}, 'oops'), 5);
    expect(coolSecondsFor(null, {}, 'SocketException'), 5);
  });

  test('pickKeyByStrategy：跳过冷却、同分轮换、到期恢复', () {
    Map<String, dynamic> k(String id, {String status = 'available'}) =>
        {'kid': id, 'status': status, 'ok': 0, 'fail': 0, 'req': 0};
    final keys = [k('a'), k('b', status: 'cooling'), k('c')];
    var cur = 0;
    final p1 = pickKeyByStrategy(keys, const ['K'], () => cur++);
    expect(p1!['kid'], anyOf('a', 'c')); // 冷却中的 b 不参与
    final p2 = pickKeyByStrategy(keys, const ['K'], () => cur++);
    // 同分轮换：两次命中不同 Key
    expect(p2!['kid'] != p1['kid'], isTrue);
    // 冷却到期恢复
    keys[1]['cdUntil'] = DateTime.now().millisecondsSinceEpoch - 1;
    recoverCooling(keys);
    expect(keys[1]['status'], 'available');
  });

  test('anthropicToOpenai：system 提取 / blocks / tool 映射', () {
    final g = _gw();
    final out = g.anthropicToOpenai({
      'model': 'claude-x',
      'max_tokens': 1024,
      'system': 'You are helpful.',
      'tools': [
        {
          'name': 'get_w',
          'description': 'Get weather',
          'input_schema': {'type': 'object'},
        }
      ],
      'messages': [
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Hello '},
            {'type': 'text', 'text': 'world'},
          ],
        },
        {
          'role': 'assistant',
          'content': [
            {
              'type': 'tool_use',
              'id': 'tu1',
              'name': 'get_w',
              'input': {'city': 'SH'},
            }
          ],
        },
        {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'tu1',
              'content': 'sunny',
            }
          ],
        },
      ],
    });
    expect(out['model'], 'claude-x');
    expect(out['max_tokens'], 1024);
    final msgs = out['messages'] as List;
    expect(msgs[0]['role'], 'system');
    expect(msgs[0]['content'], 'You are helpful.');
    expect(msgs[1]['content'], 'Hello world'); // text blocks 合并
    expect(msgs[2]['tool_calls'][0]['function']['name'], 'get_w');
    expect(msgs[3]['role'], 'tool');
    expect(msgs[3]['tool_call_id'], 'tu1');
    expect((out['tools'] as List)[0]['function']['parameters']['type'],
        'object');
  });

  test('openaiToAnthropic：stop_reason / usage / tool_use 映射', () {
    final g = _gw();
    final out = g.openaiToAnthropic({
      'id': 'chatcmpl-1',
      'choices': [
        {
          'finish_reason': 'tool_calls',
          'message': {
            'content': 'Let me check.',
            'tool_calls': [
              {
                'id': 'call_1',
                'function': {
                  'name': 'get_w',
                  'arguments': '{"city":"SH"}',
                },
              }
            ],
          },
        }
      ],
      'usage': {'prompt_tokens': 11, 'completion_tokens': 7},
    }, 'claude-x', {});
    expect(out['type'], 'message');
    expect(out['stop_reason'], 'tool_use');
    expect((out['content'] as List)[0], {
      'type': 'text', 'text': 'Let me check.',
    });
    expect((out['content'] as List)[1]['type'], 'tool_use');
    expect((out['content'] as List)[1]['input'], {'city': 'SH'});
    expect(out['usage']['input_tokens'], 11);
    expect(out['usage']['output_tokens'], 7);
  });

  test('v1.4.15：禁用模型（on=false）网关拒绝路由，启用模型正常走到无 Key', () async {
    final dir = Directory.systemTemp.createTempSync('agn-gw-test');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = Store(dir.path)..seed();
    s.models.add({
      'id': 'gpt-x', 'prov': 'p1', 'on': true, 'effort': false,
      'ctx': 32768, 'vision': false, 'rpm_limit': 0, 'tpm_limit': 0,
      'alias': <String>[],
    });
    final g = GatewayApi(s);
    // GatewayApi.router 挂载于 /v1 前缀下，这里直接打内部路径
    shelf.Request req(String model) => shelf.Request(
        'POST', Uri.parse('http://localhost/chat/completions'),
        body: jsonEncode({
          'model': model,
          'messages': [
            {'role': 'user', 'content': 'hi'}
          ],
        }));
    // 启用状态：不被「已禁用」拦截，走到无 Key 的 503 no_key
    final ok = await g.router(req('gpt-x'));
    expect(ok.statusCode, 503);
    // 禁用后：404 model_disabled（真实拒绝路由）
    s.models.first['on'] = false;
    final bad = await g.router(req('gpt-x'));
    expect(bad.statusCode, 404);
    final body = jsonDecode(await bad.readAsString()) as Map;
    expect(body['error']['type'], 'model_disabled');
  });
}
