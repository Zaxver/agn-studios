/// AGN Server —— WebUI「引擎」页 REST 聚合层（v4 审计批，第 108 批）。
///
/// 本层只是既有能力的**读写面**，不新建任何生成/工具逻辑：
///   - `GET  /api/engine/params`    引擎参数读（含标签 / 类型 / 范围 / 说明 / 当前值）
///   - `POST /api/engine/params`    引擎参数写（白名单 + 类型 + 范围严格校验，非法 400）
///   - `GET  /api/engine/agent-loop` Agent 循环状态（活动会话 / 正在生成 / 最近完成）
///   - `GET  /api/engine/tools`     工具测试器可试跑工具名（命令执行区候选）
///
/// 写端点落库方式与既有 `PATCH /api/config` 完全一致（按点路径深合并到
/// `store.config` + `markDirty()`），因此引擎页改的值与 App 设置页看到的
/// 是同一份数据，不存在第二套真源。
///
/// 命令执行区直接复用第 77 批的 `POST /api/tools/run`（api_v1428.dart），
/// 本层不重复实现执行逻辑。
library;

import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'engine_params.dart';
import 'llm.dart' show LlmService;
import 'parallel_chat.dart' show ParallelChatRegistry;
import 'store.dart';
import 'version.dart';

class ApiEngine {
  ApiEngine(this.store, {this.registry});

  final Store store;

  /// 并行生成任务表（与 chat.dart 同一切进程单例，经 bootstrap 注入）。
  /// 未注入时 agent-loop 如实返回空任务表 + 说明，不伪造运行中任务。
  final ParallelChatRegistry? registry;

  void register(Router root) {
    root.get('/api/engine/params', _getParams);
    root.post('/api/engine/params', _setParams);
    root.get('/api/engine/agent-loop', _agentLoop);
    root.get('/api/engine/tools', _tools);
  }

  Response _json(Object? obj, [int status = 200]) => Response(status,
      body: jsonEncode(obj),
      headers: {'content-type': 'application/json; charset=utf-8'});

  Future<Map<String, dynamic>> _body(Request req) async {
    try {
      final txt = await req.readAsString();
      if (txt.isEmpty) return <String, dynamic>{};
      final j = jsonDecode(txt);
      return j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// 当前已配置模型 id 集合（`model` 类型参数据此校验存在性）。
  Set<String> get _modelIds => <String>{
        for (final m in store.models)
          if ((m['id'] ?? '').toString().isNotEmpty)
            (m['id'] ?? '').toString(),
      };

  // ---------------- 引擎参数：读 ----------------
  Response _getParams(Request req) {
    // v5 审计 P2-33：runtime.* 参数读运行时真源（注册表），config 无此键——
    // 不显示假 defaultValue，registry 未注入时如实标注 null。
    final params = readEngineParams(store.config);
    final reg = registry;
    for (final p in params) {
      if (p['key'] == 'runtime.parallel.max_concurrent') {
        p['value'] = reg?.maxConcurrent;
        p['note'] = (p['note'] ?? '').toString() +
            (reg == null ? '（并行任务表未注入，当前值不可用）' : '（当前值：${reg.maxConcurrent}）');
      }
    }
    return _json(<String, dynamic>{
      'ok': true,
      'version': agnSoftwareVersion,
      'params': params,
      'models': _modelIds.toList()..sort(),
      'note': '读写与 App 设置页同一份 store.config（点路径深合并），'
          '无第二套真源；范围口径取自后端实际校验处。',
    });
  }

  // ---------------- 引擎参数：写 ----------------
  /// body 形态两种都接受：
  ///   `{"params": {"gateway.max_retry": 5, ...}}`（推荐）
  ///   `{"gateway.max_retry": 5, ...}`（扁平，等价）
  Future<Response> _setParams(Request req) async {
    final body = await _body(req);
    final raw = body['params'];
    final patch = raw is Map
        ? Map<String, dynamic>.from(raw)
        : <String, dynamic>{
            for (final e in body.entries)
              if (e.key != 'params') e.key: e.value,
          };
    // v5 审计 P2-33：runtime.* 参数是运行时型（存注册表等进程内状态，
    // 不落 config 持久键）——先从 patch 分流，校验后转发对应运行时通道。
    final runtimePatch = <String, dynamic>{};
    final persistPatch = <String, dynamic>{};
    for (final e in patch.entries) {
      if (e.key.startsWith('runtime.')) {
        runtimePatch[e.key] = e.value;
      } else {
        persistPatch[e.key] = e.value;
      }
    }
    // 运行时型：runtime.parallel.max_concurrent → registry.setMaxConcurrent。
    // 校验复用规格表（类型/范围一致），registry 未注入时如实 400。
    final runtimeApplied = <String, Object?>{};
    for (final e in runtimePatch.entries) {
      final spec = engineParamSpecOf(e.key);
      if (spec == null) {
        return _json(<String, dynamic>{
          'ok': false,
          'error': '未知参数「${e.key}」',
        }, 400);
      }
      // v5 P2-33：coerce 抛 EngineParamException（类型/范围非法）——
      // 转成 400 响应而非让异常冒泡成 500。
      Object? v;
      try {
        v = coerceEngineParam(spec, e.value, modelIds: _modelIds);
      } on EngineParamException catch (ex) {
        return _json(<String, dynamic>{'ok': false, 'error': ex.message},
            400);
      }
      if (e.key == 'runtime.parallel.max_concurrent') {
        final reg = registry;
        if (reg == null) {
          return _json(<String, dynamic>{
            'ok': false,
            'error': '并行任务表未注入，无法调整 ${e.key}',
          }, 400);
        }
        if (!reg.setMaxConcurrent(v as int)) {
          return _json(<String, dynamic>{
            'ok': false,
            'error': '${e.key} 越界（允许 ${spec.min}..${spec.max}）',
          }, 400);
        }
        runtimeApplied[e.key] = v;
      }
    }
    if (persistPatch.isEmpty && runtimeApplied.isEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '没有需要更新的参数（body 为空）',
      }, 400);
    }
    try {
      final applied = persistPatch.isEmpty
          ? <String, Object?>{}
          : applyEngineParams(store.config, persistPatch,
              modelIds: _modelIds);
      if (persistPatch.isNotEmpty) store.markDirty();
      final allKeys = <String>[
        ...applied.keys,
        ...runtimeApplied.keys,
      ];
      store.log('info', 'engine', '引擎参数已更新：${allKeys.join(', ')}');
      return _json(<String, dynamic>{
        'ok': true,
        'applied': <String, Object?>{...applied, ...runtimeApplied},
        'params': readEngineParams(store.config),
      });
    } on EngineParamException catch (e) {
      // 非法值如实 400，不做静默夹逼、不部分写入（applyEngineParams 先校验后落）
      return _json(<String, dynamic>{'ok': false, 'error': e.message}, 400);
    }
  }

  // ---------------- Agent 循环状态 ----------------
  Response _agentLoop(Request req) {
    final reg = registry;
    if (reg == null) {
      return _json(<String, dynamic>{
        'ok': true,
        'active_count': 0,
        'active': <Map<String, dynamic>>[],
        'generating': <Map<String, dynamic>>[],
        'recent_done': <Map<String, dynamic>>[],
        'task_total': 0,
        'conversation_total': store.conversations.length,
        'note': '并行任务表未注入（本进程未启用生成任务表），'
            '因此没有活动生成任务可显示——不伪造运行中状态。',
      });
    }
    return _json(buildAgentLoopStatus(
      tasks: reg.tasks.map((t) => t.toJson()).toList(),
      conversations: store.conversations
          .map((c) => <String, dynamic>{
                'id': c['id'],
                'title': c['title'],
                'messages': c['messages'] is List
                    ? (c['messages'] as List).length
                    : 0,
              })
          .toList(),
    ));
  }

  // ---------------- 可试跑工具名 ----------------
  Response _tools(Request req) {
    final names = LlmService.testerToolNames.toList()..sort();
    return _json(<String, dynamic>{
      'ok': true,
      'tools': names,
      'endpoint': 'POST /api/tools/run',
      'note': '仅纯函数/只读工具可试跑；有副作用的文件/终端/桥接工具会被 '
          '/api/tools/run 如实拒绝（不伪造结果）。',
    });
  }
}
