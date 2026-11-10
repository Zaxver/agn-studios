// v1.4.26 主接线回归：验证 transformer 链真实作用于 buildSystem()、
// 未配置时严格 no-op、工具统计/任务板实例可用、ApiAdvanced 路由可直调。
// 纯函数层已由 v1426_transformers_test.dart / v1426_tool_runtime_test.dart /
// v1426_research_kit_test.dart 覆盖，本文件只测「接线」而非重复纯函数。
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/api_advanced.dart';
import 'package:agn_server/llm.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:test/test.dart';

Store _seedStore() {
  final dir = Directory.systemTemp.createTempSync('agn-v1426-wiring-');
  addTearDown(() => dir.deleteSync(recursive: true));
  return Store(dir.path)..seed();
}

void _setSystemPrompt(Store s, String prompt) {
  final agent = Map<String, dynamic>.from(s.config['agent'] as Map);
  agent['system_prompt'] = prompt;
  s.config['agent'] = agent;
}

void main() {
  test('未配置 advanced.transformers 时 buildSystem 严格 no-op', () {
    final s = _seedStore();
    final llm = LlmService(s);
    _setSystemPrompt(s, 'ANCHOR_NOOP 基础提示词');
    final base = llm.buildSystem(model: 'm');

    s.config['advanced'] = <String, dynamic>{
      'transformers': <Map<String, dynamic>>[],
    };
    final withEmptyChain = llm.buildSystem(model: 'm');
    expect(withEmptyChain, equals(base),
        reason: '空规则链不应改变 system 提示词一个字符');

    // 配置段存在但完全没有 transformers 键，同样 no-op
    s.config['advanced'] = <String, dynamic>{'render_config': <String, dynamic>{}};
    expect(llm.buildSystem(model: 'm'), equals(base));
  });

  test('transformer regex 规则真实作用于 system 提示词', () {
    final s = _seedStore();
    final llm = LlmService(s);
    _setSystemPrompt(s, 'ANCHOR_X 保持内容');
    s.config['advanced'] = <String, dynamic>{
      'transformers': <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'regex',
          'pattern': 'ANCHOR_X',
          'replacement': 'REPLACED_Y',
          'flags': 'i',
          'enabled': true,
        },
      ],
    };
    final out = llm.buildSystem(model: 'm');
    expect(out, contains('REPLACED_Y'));
    expect(out, isNot(contains('ANCHOR_X')));
  });

  test('transformer template 规则解析 {{key}} 并支持规则内 vars', () {
    final s = _seedStore();
    final llm = LlmService(s);
    _setSystemPrompt(s, '你好 {{X}}，未定义 {{UNKNOWN_KEY}}');
    s.config['advanced'] = <String, dynamic>{
      'transformers': <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'template',
          'vars': <String, dynamic>{'X': '替换值'},
          'enabled': true,
        },
      ],
    };
    final out = llm.buildSystem(model: 'm');
    expect(out, contains('你好 替换值'));
    expect(out, contains('{{UNKNOWN_KEY}}'),
        reason: '未知变量保留原串，不静默抹掉');
  });

  test('非法正则 / 未知 type / 禁用规则均跳过且不抛', () {
    final s = _seedStore();
    final llm = LlmService(s);
    _setSystemPrompt(s, 'STABLE 文本');
    s.config['advanced'] = <String, dynamic>{
      'transformers': <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'regex', 'pattern': '[', 'replacement': 'x', 'enabled': true,
        },
        <String, dynamic>{'type': 'no_such_type', 'enabled': true},
        <String, dynamic>{
          'type': 'regex', 'pattern': 'STABLE',
          'replacement': 'CHANGED', 'enabled': false,
        },
        <String, dynamic>{'type': 'trim', 'enabled': true},
      ],
    };
    final out = llm.buildSystem(model: 'm');
    expect(out, contains('STABLE 文本'));
    expect(out, isNot(contains('CHANGED')));
  });

  test('LlmService 暴露工具统计与后台任务板，初始状态干净', () {
    final s = _seedStore();
    final llm = LlmService(s);
    expect(llm.toolStats.snapshot()['total'], 0);
    expect(llm.toolStats.snapshot()['by_tool'], isEmpty);
    expect(llm.taskBoard.list(), isEmpty);
    expect(llm.taskBoard.size, 0);
  });

  test('ApiAdvanced 路由可直调，config 端点返回 1.4.26 聚合配置', () async {
    final s = _seedStore();
    final llm = LlmService(s);
    final router = Router();
    ApiAdvanced(s, llm: llm, workspaceDir: s.dataDir).register(router);
    final req = Request('GET', Uri.parse('http://localhost/api/advanced/config'));
    final resp = await router.call(req);
    expect(resp.statusCode, 200);
    final j = jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
    expect(j['ok'], true);
    expect(j['version'], matches(RegExp(r'^1\.4\.\d+$')),
      reason: '具体版本随每版推进；精确值由冒烟脚本按版校验');
    expect(j['render_config'], isA<Map>());
    expect(j['render_config']['think_expand_lines'], 5);
    expect(j['assist_kinds'], isA<List>());
    expect((j['assist_kinds'] as List).length, greaterThanOrEqualTo(8));
    expect(j['transformers'], isEmpty);
  });
}
