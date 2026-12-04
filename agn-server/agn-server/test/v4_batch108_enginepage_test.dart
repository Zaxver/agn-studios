// v4 审计批（第 108 批）：WebUI「引擎」页（Agent 循环 / 命令执行 / 引擎参数）。
//
// 验证分三层，全部自包含、不依赖外网：
//  P1~P8 纯逻辑：引擎参数规格表 / 点路径读写 / 类型与范围校验 / 批量原子性 /
//         Agent 循环状态推导（任务表 + 会话表）；
//  J1~J4 WebUI 拼装（源码级，照第 76 批 v3_batch76_webui_tabs_test.dart 先例）：
//         新 tab data-tab 锚点 / switchTab 分支 / 三区元素存在 / 既有十二 tab 零回归；
//  R1~R5 REST（Router 直调，照第 94 批 v4_batch94_goal_test.dart 先例）：
//         参数读→写→读 round-trip、非法值 400、agent-loop、tools 名单。
@Timeout(Duration(seconds: 240))
library;

import 'dart:convert';

import 'package:agn_server/api_engine.dart';
import 'package:agn_server/engine_params.dart';
import 'package:agn_server/parallel_chat.dart';
import 'package:agn_server/store.dart';
import 'package:agn_server/web_ui_js.dart';
import 'package:agn_server/web_ui_style.dart';
import 'package:agn_server/web_ui_tab_admin.dart';
import 'package:agn_server/web_ui_tab_engine.dart';
import 'package:agn_server/web_ui_v2.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart' as shelf_router;
import 'package:test/test.dart';
void main() {
  // ================= 纯逻辑：引擎参数 =================
  group('P: 引擎参数规格与校验', () {
    test('P1 规格表覆盖任务书六项 + 范围口径与后端一致', () {
      final keys = engineParamSpecs.map((s) => s.key).toList();
      expect(
          keys,
          containsAll(<String>[
            'gateway.max_retry',
            'agent.auto_compress.threshold_pct',
            'agent.temperature',
            'agent.title_model',
            'agent.summary_model',
          ]));
      // 自动压缩开关（额外一项，任务书「auto_compress」整段口径）
      expect(keys, contains('agent.auto_compress.enabled'));
      expect(keys.length, 10, reason: 'v5 P2-33 后白名单 10 项：原 6 项 + tool_rounds/tools_enabled/soft_threshold_pct/并行上限');

      final retry = engineParamSpecOf('gateway.max_retry')!;
      expect(retry.min, 1);
      expect(retry.max, 10, reason: 'llm.dart clamp(1, 10)');
      final pct = engineParamSpecOf('agent.auto_compress.threshold_pct')!;
      expect(pct.min, 50);
      expect(pct.max, 95, reason: 'llm.dart clamp(50, 95)');
      expect(pct.rangeText, '50-95');
      final temp = engineParamSpecOf('agent.temperature')!;
      expect(temp.min, 0);
      expect(temp.max, 2);
      expect(temp.rangeText, '0-2');
      // 每项都必须有说明文字（WebUI 逐条展示）
      for (final s in engineParamSpecs) {
        expect(s.note, isNotEmpty, reason: '${s.key} 缺说明文字');
        expect(s.label, isNotEmpty, reason: '${s.key} 缺标签');
        expect(s.rangeText, isNotEmpty, reason: '${s.key} 缺范围文本');
      }
    });

    test('P2 点路径读写：读缺失返回 null，写自动建中间层', () {
      final cfg = <String, dynamic>{};
      expect(readByPath(cfg, 'gateway.max_retry'), isNull);
      expect(readByPath(cfg, 'agent.auto_compress.threshold_pct'), isNull);

      writeByPath(cfg, 'agent.auto_compress.threshold_pct', 88);
      expect(readByPath(cfg, 'agent.auto_compress.threshold_pct'), 88);
      expect(cfg['agent'], isA<Map>());
      expect((cfg['agent'] as Map)['auto_compress'], isA<Map>());

      // 已存在的 Map 就地写入（与 PATCH /api/config 深合并同一引用语义）
      final agentMap = cfg['agent'] as Map<String, dynamic>;
      writeByPath(cfg, 'agent.temperature', 1.2);
      expect(identical(cfg['agent'], agentMap), isTrue,
          reason: '既有中间 Map 应就地写入，不重建');
      expect(agentMap['temperature'], 1.2);

      // 中间段是非 Map 的脏数据 → 重建为 Map，不抛异常
      cfg['gateway'] = 'broken';
      writeByPath(cfg, 'gateway.max_retry', 5);
      expect(readByPath(cfg, 'gateway.max_retry'), 5);
    });

    test('P3 读参数：缺键用后端真实缺省值，不回写配置', () {
      final cfg = <String, dynamic>{};
      final params = readEngineParams(cfg);
      expect(params.length, 10, reason: 'v5 P2-33 扩至 10 项');
      final byKey = <String, Map<String, dynamic>>{
        for (final p in params) p['key'] as String: p,
      };
      expect(byKey['gateway.max_retry']!['value'], 3);
      expect(byKey['agent.auto_compress.threshold_pct']!['value'], 80);
      expect(byKey['agent.temperature']!['value'], 0.7);
      expect(byKey['agent.title_model']!['value'], 'auto');
      expect(byKey['agent.summary_model']!['value'], 'auto');
      expect(byKey['agent.auto_compress.enabled']!['value'], true);
      expect(cfg, isEmpty, reason: '只读语义：缺省值不得写回配置');

      // 已有值优先于缺省
      cfg['gateway'] = <String, dynamic>{'max_retry': 7};
      final again = <String, Map<String, dynamic>>{
        for (final p in readEngineParams(cfg)) p['key'] as String: p,
      };
      expect(again['gateway.max_retry']!['value'], 7);
    });

    test('P4 类型与范围校验：合法值归一、非法值抛 EngineParamException', () {
      final retry = engineParamSpecOf('gateway.max_retry')!;
      // 字符串形式（WebUI 表单）也要能解析
      expect(coerceEngineParam(retry, '5'), 5);
      expect(coerceEngineParam(retry, 5), 5);
      expect(() => coerceEngineParam(retry, 'abc'),
          throwsA(isA<EngineParamException>()));
      expect(() => coerceEngineParam(retry, 0),
          throwsA(isA<EngineParamException>()),
          reason: '下界 1，0 应 400');
      expect(() => coerceEngineParam(retry, 11),
          throwsA(isA<EngineParamException>()),
          reason: '上界 10，11 应 400');
      expect(() => coerceEngineParam(retry, 2.5),
          throwsA(isA<EngineParamException>()),
          reason: 'int 类型不接受小数');

      final pct = engineParamSpecOf('agent.auto_compress.threshold_pct')!;
      expect(coerceEngineParam(pct, 50), 50);
      expect(coerceEngineParam(pct, 95), 95);
      expect(() => coerceEngineParam(pct, 49),
          throwsA(isA<EngineParamException>()));
      expect(() => coerceEngineParam(pct, 96),
          throwsA(isA<EngineParamException>()));

      final temp = engineParamSpecOf('agent.temperature')!;
      expect(coerceEngineParam(temp, '0.35'), 0.35);
      expect(() => coerceEngineParam(temp, 2.1),
          throwsA(isA<EngineParamException>()));

      final on = engineParamSpecOf('agent.auto_compress.enabled')!;
      expect(coerceEngineParam(on, 'true'), isTrue);
      expect(coerceEngineParam(on, false), isFalse);
      expect(() => coerceEngineParam(on, 'yes'),
          throwsA(isA<EngineParamException>()));

      final title = engineParamSpecOf('agent.title_model')!;
      expect(coerceEngineParam(title, 'auto'), 'auto');
      expect(coerceEngineParam(title, '  gpt-x  '), 'gpt-x');
      expect(() => coerceEngineParam(title, ''),
          throwsA(isA<EngineParamException>()));
      // 传了模型集合就必须存在
      expect(
          () => coerceEngineParam(title, 'nope', modelIds: {'a-model'}),
          throwsA(isA<EngineParamException>()));
      expect(coerceEngineParam(title, 'a-model', modelIds: {'a-model'}),
          'a-model');
    });

    test('P5 批量应用：未知键 400、空 body 400、任一项非法则整体不写入', () {
      final cfg = <String, dynamic>{};
      expect(() => applyEngineParams(cfg, <String, dynamic>{}),
          throwsA(isA<EngineParamException>()));
      expect(
          () => applyEngineParams(cfg, <String, dynamic>{'not.a.key': 1}),
          throwsA(isA<EngineParamException>()));
      expect(cfg, isEmpty, reason: '未知键不得写入任何内容');

      // 一项合法 + 一项越界 → 整体拒绝，合法项也不落
      expect(
          () => applyEngineParams(cfg, <String, dynamic>{
                'gateway.max_retry': 5,
                'agent.auto_compress.threshold_pct': 99,
              }),
          throwsA(isA<EngineParamException>()));
      expect(readByPath(cfg, 'gateway.max_retry'), isNull,
          reason: '原子性：任一非法则一项都不写');

      final applied = applyEngineParams(cfg, <String, dynamic>{
        'gateway.max_retry': 5,
        'agent.auto_compress.threshold_pct': 90,
      });
      expect(applied.keys.toList(), <String>[
        'gateway.max_retry',
        'agent.auto_compress.threshold_pct',
      ], reason: 'applied 按规格表顺序返回');
      expect(readByPath(cfg, 'gateway.max_retry'), 5);
      expect(readByPath(cfg, 'agent.auto_compress.threshold_pct'), 90);
    });
  });

  // ================= 纯逻辑：Agent 循环状态 =================
  group('P6: Agent 循环状态推导', () {
    test('P6 活动 / 正在生成 / 最近完成分组正确', () {
      final conversations = <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'c-run',
          'title': '正在跑的会话',
          'messages': List<int>.filled(4, 0),
        },
        <String, dynamic>{
          'id': 'c-done',
          'title': '已完成的会话',
          'messages': List<int>.filled(2, 0),
        },
        <String, dynamic>{'id': 'c-idle', 'title': '空闲会话', 'messages': <int>[]},
      ];
      final tasks = <Map<String, dynamic>>[
        <String, dynamic>{
          'conv_id': 'c-run',
          'state': 'running',
          'model': 'm-1',
          'started_at': '2026-01-01T00:00:00.000',
          'age_ms': 1200,
        },
        <String, dynamic>{
          'conv_id': 'c-done',
          'state': 'done',
          'model': 'm-2',
          'started_at': '2026-01-01T00:05:00.000',
          'age_ms': 900,
        },
        <String, dynamic>{
          'conv_id': 'c-queued',
          'state': 'queued',
          'model': 'm-3',
          'started_at': '2026-01-01T00:02:00.000',
          'age_ms': 10,
        },
      ];
      final s = buildAgentLoopStatus(
          tasks: tasks, conversations: conversations);
      expect(s['ok'], isTrue);
      expect(s['task_total'], 3);
      expect(s['conversation_total'], 3);
      // running + queued 两个 active；done 进最近完成
      expect(s['active_count'], 2);
      final active = (s['active'] as List).cast<Map<String, dynamic>>();
      expect(active.map((r) => r['conversation_id']),
          containsAll(<String>['c-run', 'c-queued']));
      // generating 只取 running，不把 queued 混进去
      final gen = (s['generating'] as List).cast<Map<String, dynamic>>();
      expect(gen.length, 1);
      expect(gen.first['conversation_id'], 'c-run');
      expect(gen.first['title'], '正在跑的会话');
      expect(gen.first['messages'], 4, reason: '要从会话表带出真实消息数');
      expect(gen.first['age_ms'], 1200);
      final done = (s['recent_done'] as List).cast<Map<String, dynamic>>();
      expect(done.length, 1);
      expect(done.first['conversation_id'], 'c-done');
      expect(done.first['state'], 'done');
    });

    test('P7 空任务表：全部为空，不编造运行中任务', () {
      final s = buildAgentLoopStatus(
        tasks: <Map<String, dynamic>>[],
        conversations: <Map<String, dynamic>>[
          <String, dynamic>{'id': 'c1', 'title': 't', 'messages': <int>[]},
        ],
      );
      expect(s['active_count'], 0);
      expect((s['active'] as List), isEmpty);
      expect((s['generating'] as List), isEmpty);
      expect((s['recent_done'] as List), isEmpty);
      expect(s['task_total'], 0);
      expect(s['conversation_total'], 1);
      expect((s['note'] ?? '').toString(), isNotEmpty,
          reason: '必须标注数据源与不推测口径');
    });

    test('P8 最近完成按 started_at 倒序 + 上限 10 条', () {
      final tasks = <Map<String, dynamic>>[
        for (var i = 0; i < 13; i++)
          <String, dynamic>{
            'conv_id': 'c$i',
            'state': 'done',
            'started_at':
                '2026-01-01T00:${(i + 10).toString().padLeft(2, '0')}:00.000',
          },
      ];
      final s = buildAgentLoopStatus(
          tasks: tasks, conversations: <Map<String, dynamic>>[]);
      final done = (s['recent_done'] as List).cast<Map<String, dynamic>>();
      expect(done.length, 10, reason: '最多 10 条');
      expect(done.first['conversation_id'], 'c12', reason: '最新（最大时间）在前');
      expect(done.last['conversation_id'], 'c3');
      // 会话表里查不到标题时回落 conversation_id
      expect(done.first['title'], 'c12');
    });
  });

  // ================= WebUI 拼装（源码级） =================
  group('J: 引擎 tab 拼装', () {
    final html = miniWebUiV2;

    test('J1 新 tab 按钮 data-tab + switchTab 分支 + 初始化函数齐备', () {
      for (final k in <String>[
        'data-tab="engine"',
        "switchTab('engine')",
        'else if(tab==="engine") tabEngine();',
        'function tabEngine(',
      ]) {
        expect(html.contains(k), isTrue, reason: '缺少引擎 tab 标识: $k');
      }
    });

    test('J2 三区元素与真实端点字符串齐备', () {
      final js = webUiJsBlock;
      expect(js.contains(webUiTabEngineJs), isTrue,
          reason: 'webUiJsBlock 必须拼接 webUiTabEngineJs 逻辑块');
      // ① Agent 循环状态
      for (final k in <String>[
        "id='engineLoopOut'",
        'loadEngineAgentLoop',
        'toggleEnginePoll',
        '"/api/engine/agent-loop"',
      ]) {
        expect(js.contains(k), isTrue, reason: 'Agent 循环区缺 $k');
      }
      // ② 命令执行（复用第 77 批 /api/tools/run）
      for (final k in <String>[
        "id='engTool'",
        "id='engArgs'",
        'runEngineTool',
        '"/api/engine/tools"',
        '"/api/tools/run"',
      ]) {
        expect(js.contains(k), isTrue, reason: '命令执行区缺 $k');
      }
      // ③ 引擎参数
      for (final k in <String>[
        "id='engineParamsOut'",
        'loadEngineParams',
        'saveEngineParams',
        '"/api/engine/params"',
      ]) {
        expect(js.contains(k), isTrue, reason: '引擎参数区缺 $k');
      }
      // 结果 JSON 展示复用既有 pre() 组件（第 76 批先例）
      expect(js.contains('pre(JSON.stringify(d,null,2))'), isTrue,
          reason: '命令执行结果应以既有 pre() 展示 JSON');
    });

    test('J3 引擎 tab 样式与既有断点共存（只新增不覆盖）', () {
      expect(webUiStyleBlock.contains('.eng-range'), isTrue,
          reason: '引擎 tab 新组件样式应存在');
      expect(webUiStyleBlock.contains('@media (prefers-color-scheme: light)'),
          isTrue, reason: '深浅色断点不得被新样式破坏');
      expect(webUiStyleBlock.contains('@media (max-width:720px)'), isTrue,
          reason: '手机断点不得被新样式破坏');
    });

    test('J4 既有十二 tab 的 data-tab 与初始化函数全部仍在（零回归）', () {
      for (final k in <String>[
        'data-tab="perm"',
        'data-tab="adv"',
        'data-tab="stats"',
        'data-tab="trig"',
        'data-tab="phrase"',
        'data-tab="inbox"',
        'data-tab="search"',
        'data-tab="translate"',
        'data-tab="prov"',
        'data-tab="psn"',
        'data-tab="mem"',
        'data-tab="usage"',
        'function tabPerm()',
        'function tabAdv()',
        'function tabStats()',
        'function tabTrig()',
        'function tabPhrase()',
        'function tabInbox()',
        'function tabSearch()',
        'function tabTranslate()',
        'function tabProvModels()',
        'function tabPersonasSkills()',
        'function tabMemories()',
        'function tabUsage()',
      ]) {
        expect(html.contains(k), isTrue, reason: '既有 tab 回归缺失: $k');
      }
      // 既有管理块仍完整拼入（内容逐字保留）
      expect(webUiJsBlock.contains(webUiTabAdminJs), isTrue);
    });
  });

  // ================= REST（Router 直调） =================
  group('R: 引擎 REST 端点', () {
    late Store store;
    late ParallelChatRegistry registry;
    late shelf_router.Router router;

    setUp(() {
      store = Store('')..config = Store.defaultConfig();
      registry = ParallelChatRegistry();
      router = shelf_router.Router();
      ApiEngine(store, registry: registry).register(router);
    });

    Future<shelf.Response> callResp(String method, String path,
        [Map<String, dynamic>? body]) async {
      final req = shelf.Request(
        method,
        Uri.parse('http://localhost:11828$path'),
        body: body == null ? null : jsonEncode(body),
        headers: body == null ? null : {'content-type': 'application/json'},
      );
      return router(req);
    }

    Future<Map<String, dynamic>> call(String method, String path,
        [Map<String, dynamic>? body]) async {
      final res = await callResp(method, path, body);
      return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
    }

    test('R1 GET 参数：六项齐备 + 缺省值来自后端 + 规格字段完整', () async {
      final d = await call('GET', '/api/engine/params');
      expect(d['ok'], isTrue);
      final params = (d['params'] as List).cast<Map<String, dynamic>>();
      expect(params.length, 10, reason: 'v5 P2-33 扩至 10 项');
      for (final p in params) {
        expect(p['key'], isA<String>());
        expect(p['label'], isA<String>());
        expect(p['type'], isA<String>());
        expect(p.containsKey('value'), isTrue);
        expect((p['note'] ?? '').toString(), isNotEmpty);
      }
      final byKey = <String, Map<String, dynamic>>{
        for (final p in params) p['key'] as String: p,
      };
      // store.defaultConfig() 的真实缺省值
      expect(byKey['gateway.max_retry']!['value'], 3);
      expect(byKey['agent.temperature']!['value'], 0.7);
      expect(byKey['agent.auto_compress.threshold_pct']!['value'], 80);
      expect(byKey['agent.title_model']!['value'], 'auto');
    });

    test('R2 POST → GET round-trip：写入落到 store.config 同一份真源', () async {
      final resp = await callResp('POST', '/api/engine/params', <String, dynamic>{
        'params': <String, dynamic>{
          'gateway.max_retry': 5,
          'agent.auto_compress.threshold_pct': 88,
          'agent.temperature': 1.15,
          'agent.auto_compress.enabled': false,
          'agent.title_model': 'auto',
        }
      });
      expect(resp.statusCode, 200);
      final d = jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
      expect(d['ok'], isTrue);
      final applied = d['applied'] as Map<String, dynamic>;
      expect(applied['gateway.max_retry'], 5);
      expect(applied['agent.temperature'], 1.15);
      expect(applied['agent.auto_compress.enabled'], false);

      // 直接读 store.config：与 App 设置页同一份数据
      expect(store.config['gateway']['max_retry'], 5);
      expect(store.config['agent']['auto_compress']['threshold_pct'], 88);
      expect(store.config['agent']['temperature'], 1.15);

      // 再 GET 一次确认回读一致
      final again = await call('GET', '/api/engine/params');
      final byKey = <String, Map<String, dynamic>>{
        for (final p in (again['params'] as List).cast<Map<String, dynamic>>())
          p['key'] as String: p,
      };
      expect(byKey['gateway.max_retry']!['value'], 5);
      expect(byKey['agent.auto_compress.threshold_pct']!['value'], 88);
      expect(byKey['agent.temperature']!['value'], 1.15);
      expect(byKey['agent.auto_compress.enabled']!['value'], false);
    });

    test('R3 非法值 400：越界 / 类型错 / 未知键 / 空 body，且不改配置', () async {
      final before = jsonEncode(store.config);

      // 越界（threshold_pct 上限 95）
      var r = await callResp('POST', '/api/engine/params', <String, dynamic>{
        'params': <String, dynamic>{'agent.auto_compress.threshold_pct': 96}
      });
      expect(r.statusCode, 400);
      var d = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
      expect(d['ok'], isFalse);
      expect((d['error'] ?? '').toString(), contains('超出合法范围'));

      // 下界（max_retry 最小 1）
      r = await callResp('POST', '/api/engine/params', <String, dynamic>{
        'params': <String, dynamic>{'gateway.max_retry': 0}
      });
      expect(r.statusCode, 400);

      // 类型错
      r = await callResp('POST', '/api/engine/params', <String, dynamic>{
        'params': <String, dynamic>{'agent.temperature': 'hot'}
      });
      expect(r.statusCode, 400);

      // 未知键（不静默忽略）
      r = await callResp('POST', '/api/engine/params', <String, dynamic>{
        'params': <String, dynamic>{'agent.unknown_knob': 1}
      });
      expect(r.statusCode, 400);
      d = jsonDecode(await r.readAsString()) as Map<String, dynamic>;
      expect((d['error'] ?? '').toString(), contains('未知参数'));

      // 空 body
      r = await callResp('POST', '/api/engine/params', <String, dynamic>{});
      expect(r.statusCode, 400);

      // 模型不存在
      r = await callResp('POST', '/api/engine/params', <String, dynamic>{
        'params': <String, dynamic>{'agent.title_model': 'no-such-model'}
      });
      expect(r.statusCode, 400);

      // 以上失败全部不得改动配置
      expect(jsonEncode(store.config), before,
          reason: '非法写入必须零副作用');
    });

    test('R4 扁平 body 也接受（等价写法）', () async {
      final resp = await callResp('POST', '/api/engine/params',
          <String, dynamic>{'gateway.max_retry': 9});
      expect(resp.statusCode, 200);
      expect(store.config['gateway']['max_retry'], 9);
    });

    test('R5 agent-loop：真实任务表推导 + registry 为 null 时如实空表', () async {
      store.createConversation('测试会话');
      final convId = (store.conversations.first['id'] ?? '').toString();
      registry.tryAcquire(convId, model: 'm-1');
      registry.markRunning(convId);

      final d = await call('GET', '/api/engine/agent-loop');
      expect(d['ok'], isTrue);
      expect(d['active_count'], 1);
      final gen = (d['generating'] as List).cast<Map<String, dynamic>>();
      expect(gen.length, 1);
      expect(gen.first['conversation_id'], convId);
      expect(gen.first['title'], '测试会话');
      expect(gen.first['state'], 'running');

      // 未注入 registry：空表 + 说明，绝不伪造
      final bare = shelf_router.Router();
      ApiEngine(store).register(bare);
      final req = shelf.Request('GET',
          Uri.parse('http://localhost:11828/api/engine/agent-loop'));
      final res = await bare(req);
      final b = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      expect(b['active_count'], 0);
      expect((b['active'] as List), isEmpty);
      expect((b['note'] ?? '').toString(), contains('未注入'));
    });

    test('R6 tools：名单非空且与试跑口径一致（含只读工具、不含终端类）',
        () async {
      final d = await call('GET', '/api/engine/tools');
      expect(d['ok'], isTrue);
      final tools = (d['tools'] as List).cast<String>();
      expect(tools, isNotEmpty);
      expect(tools, contains('time_info'));
      expect(tools, contains('qr_matrix'));
      // 与 runToolForTester 一样拒绝有副作用的工具
      expect(tools, isNot(contains('terminal')));
      expect(tools, isNot(contains('delete_file')));
      expect(d['endpoint'], 'POST /api/tools/run');
    });
  });
}