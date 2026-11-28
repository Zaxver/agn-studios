// v1.4.30 · 第 3 期第 1 批「会话编排与创作能力」统一 REST 聚合层。
//
// 设计原则（G1/G2/G4/G7/G8）：
//  - 本版只交付**纯软件可离线完整验证**的 6 项：并行对话（任务表 + Zone 隔离）、
//    多角色群聊 / @ 交互、角色卡结构化生成（prompt / 解析 / 校验）、代码 Diff
//    （Rust 原语统一分派）、渲染配置前端真生效、WebUI v2 深度体验。
//  - 代码 Diff 走 Rust `agn-core` 统一 C ABI `agn_native_dispatch`（G1/G2）；
//    `.so` 缺失 / ABI 不匹配 / 原语报错一律 503 + `engine:'dart-fallback'`，
//    绝不伪造计算结果（G7）。
//  - 角色卡**不接真上游**：本版只交付 prompt 构建与输出解析/校验，
//    AI 真生成需上游 Key，如实标注留待后续期，绝不伪造卡片内容。
//  - 并发上限支持运行时热调整（1..8，越界如实拒绝），已在生成中的任务不受影响。
//  - 不引入任何联网在线市场（G8：在线市场属永久排除项，2026-11-24 终局批示后仍生效）；
//    音频/语音能力红线已按同一批示解除（v4 需求清单 12-A：全量移植、P0），
//    实现归语音批，本批未新增任何语音功能。
//  - 精确路由注册在 bootstrap 的 `/api/` 通配 mount 之前。
library;

import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'agn_ffi.dart' show agnNativeDispatch, agnNativeOps;
import 'card_generator.dart'
    show buildCardGenPrompt, parseCardDraft, validateCard;
import 'group_chat.dart'
    show
        GroupChatRegistry,
        GroupMember,
        TurnPolicy,
        buildGroupTurnMessages,
        parseMentions;
import 'llm.dart' show LlmService;
import 'native_capabilities.dart' show capabilitySummary, isHonestMatrix;
import 'parallel_chat.dart' show ParallelChatRegistry;
import 'store.dart' show Store;
import 'transformers.dart' show normalizeRenderConfig;
import 'version.dart';

/// v1.4.30 全部新增 REST 端点的注册器。
class ApiV1430 {
  ApiV1430(
    this.store, {
    required this.registry,
    this.llm,
  }) : _groups = GroupChatRegistry();

  final Store store;
  final ParallelChatRegistry registry;
  final LlmService? llm;
  final GroupChatRegistry _groups;

  /// 本版经 Rust 统一分派新增的 3 个代码 Diff 原语。
  static const Set<String> _codeOps = <String>{
    'code.diff.lines',
    'code.diff.stat',
    'code.patch.apply',
  };

  /// v1.4.29 已交付的 11 个原生原语（健康自检时用于零回归核验）。
  static const Set<String> _legacyNativeOps = <String>{
    'a11y.tree.flatten',
    'a11y.tree.find',
    'screen.frame.rle',
    'screen.frame.diff',
    'pty.ansi.strip',
    'pty.line.feed',
    'workflow.dag.topo',
    'workflow.dag.validate',
    'store.patch.merge',
    'proot.cmd.check',
    'gguf.header.parse',
  };

  void register(Router root) {
    // —— P2 A-4 并行对话：会话级生成任务表 ——
    root.get('/api/parallel/summary', _parallelSummary);
    root.get('/api/parallel/tasks', _parallelTasks);
    root.post('/api/parallel/cancel', _parallelCancel);
    root.get('/api/parallel/config', _parallelConfig);
    root.post('/api/parallel/config', _parallelConfigPost);
    // —— P2 A-8 多角色群聊 / @ 交互 / 独立历史 ——
    root.get('/api/group/rooms', _groupRooms);
    root.post('/api/group/rooms', _groupCreate);
    root.get('/api/group/rooms/<id>', _groupGet);
    root.delete('/api/group/rooms/<id>', _groupDelete);
    root.post('/api/group/rooms/<id>/turn', _groupTurn);
    root.post('/api/group/rooms/<id>/message', _groupMessage);
    root.post('/api/group/mentions', _groupMentions);
    // —— P2 A-9 角色卡 AI 生成（结构化层，不接真上游）——
    root.post('/api/card/prompt', _cardPrompt);
    root.post('/api/card/parse', _cardParse);
    root.post('/api/card/validate', _cardValidate);
    // —— P2 A-6 代码 Diff（Rust 原语）——
    root.post('/api/code/diff', _codeDiff);
    // —— §4.2-21 渲染配置（前端真生效的数据源）——
    // 注意：v1.4.28 已注册 GET /api/render/config（返回 {'config':...}），
    // 这里用独立路径，避免路由覆盖并保证旧端点零回归。
    root.get('/api/v1430/render/config', _renderConfig);
    // —— 聚合自检 ——
    root.get('/api/v1430/health', _health);
  }

  Response _json(Object? obj, [int status = 200]) => Response(
        status,
        body: jsonEncode(obj),
        headers: const <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );

  Future<Map<String, dynamic>> _body(Request req) async {
    try {
      final s = await req.readAsString();
      if (s.trim().isEmpty) return <String, dynamic>{};
      final v = jsonDecode(s);
      return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  static Map<String, dynamic> _map(dynamic v) =>
      v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

  // ---------------- P2 A-4 并行对话 ----------------

  Response _parallelSummary(Request req) => _json(registry.summary());

  Response _parallelTasks(Request req) => _json(<String, dynamic>{
        'ok': true,
        'version': agnSoftwareVersion,
        'total': registry.tasks.length,
        'tasks': registry.tasks.map((t) => t.toJson()).toList(),
      });

  Future<Response> _parallelCancel(Request req) async {
    final b = await _body(req);
    final id = (b['conversation_id'] ?? '').toString().trim();
    if (id.isEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'conversation_id is required',
      }, 400);
    }
    final ok = registry.cancel(id);
    return _json(<String, dynamic>{
      'ok': ok,
      'conversation_id': id,
      'state': ok ? 'cancelling' : 'not_found_or_inactive',
      'note': '任务表置 cancelling；WS 侧 _cancelByConv 双保险仍生效',
    }, ok ? 200 : 404);
  }

  /// 并发上限可运行时热调整（1..8），由 ParallelChatRegistry 校验越界。
  Response _parallelConfig(Request req) => _json(<String, dynamic>{
        'ok': true,
        'version': agnSoftwareVersion,
        'max_concurrent': registry.maxConcurrent,
        'runtime_adjustable': true,
        'allowed_range': '1..8',
        'note': 'POST 本路径可调整并发上限；已在生成中的任务不受影响，新任务按新上限判定',
      });

  Future<Response> _parallelConfigPost(Request req) async {
    final b = await _body(req);
    final raw = b['max_concurrent'];
    if (raw is! int) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'max_concurrent 必须是 1..8 的整数',
        'max_concurrent': registry.maxConcurrent,
      }, 400);
    }
    final ok = registry.setMaxConcurrent(raw);
    return _json(<String, dynamic>{
      'ok': ok,
      'version': agnSoftwareVersion,
      'max_concurrent': registry.maxConcurrent,
      'note': ok ? '并发上限已更新' : '越界（允许 1..8），未修改',
    }, ok ? 200 : 400);
  }

  // ---------------- P2 A-8 多角色群聊 ----------------

  Response _groupRooms(Request req) => _json(_groups.summary());

  Future<Response> _groupCreate(Request req) async {
    final b = await _body(req);
    final id = (b['id'] ?? '').toString().trim();
    if (id.isEmpty) {
      return _json(<String, dynamic>{'ok': false, 'error': 'id is required'},
          400);
    }
    final rawMembers = b['members'];
    if (rawMembers is! List || rawMembers.isEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'members 必须是非空数组',
      }, 400);
    }
    final members = <GroupMember>[];
    for (final m in rawMembers) {
      final mm = _map(m);
      final mid = (mm['id'] ?? '').toString().trim();
      final name = (mm['name'] ?? '').toString().trim();
      if (mid.isEmpty || name.isEmpty) continue;
      members.add(GroupMember(
        id: mid,
        name: name,
        persona: (mm['persona'] ?? '').toString(),
      ));
    }
    if (members.isEmpty) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': 'members 中无有效成员（需 id + name）',
      }, 400);
    }
    final policy = _parsePolicy(b['policy']);
    final room = _groups.create(id, members, policy: policy);
    return _json(<String, dynamic>{
      'ok': true,
      'version': agnSoftwareVersion,
      'room': room.toJson(),
    });
  }

  static TurnPolicy _parsePolicy(dynamic v) {
    final s = (v ?? '').toString().toLowerCase().trim();
    for (final p in TurnPolicy.values) {
      if (p.name.toLowerCase() == s) return p;
    }
    // 兼容蛇形命名
    switch (s) {
      case 'round_robin':
        return TurnPolicy.roundRobin;
      case 'mention_first':
        return TurnPolicy.mentionFirst;
      default:
        return TurnPolicy.roundRobin;
    }
  }

  Response _groupGet(Request req, String id) {
    final room = _groups.get(id);
    if (room == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '未知群聊房间：$id',
      }, 404);
    }
    return _json(<String, dynamic>{
      'ok': true,
      'version': agnSoftwareVersion,
      'room': room.toJson(),
    });
  }

  Response _groupDelete(Request req, String id) {
    final ok = _groups.delete(id);
    return _json(<String, dynamic>{'ok': ok, 'id': id}, ok ? 200 : 404);
  }

  Future<Response> _groupTurn(Request req, String id) async {
    final room = _groups.get(id);
    if (room == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '未知群聊房间：$id',
      }, 404);
    }
    final b = await _body(req);
    final lastText = (b['last_text'] ?? '').toString();
    final seed = b['seed'] is int ? b['seed'] as int : null;
    final mentions = parseMentions(lastText);
    // v1.4.33 P1-9：@ 点名优先（与 policy 无关），否则沿用轮转 / 随机调度。
    final speaker = room.mentionedSpeaker(lastText) ??
        room.nextSpeaker(lastText: lastText, seed: seed);
    final result = <String, dynamic>{
      'ok': speaker != null,
      'version': agnSoftwareVersion,
      'room_id': id,
      'policy': room.policy.name,
      'next_speaker': speaker,
      'mentions': mentions,
      'note': speaker == null
          ? '房间无成员，无法选出发言者'
          : (mentions.isNotEmpty ? '@ 点名优先 / 轮转调度' : '轮转调度 / @ 优先'),
    };
    // v1.4.33 P1-9：真按 persona 调上游生成发言，写回该成员独立 history。
    // generate:false 或未注入 LlmService 时逐字保留旧「仅调度」行为；
    // 上游无 Key / 失败 / 异常一律如实降级，绝不伪造 AI 发言。
    if (speaker != null && llm != null && b['generate'] != false) {
      GroupMember? member;
      for (final m in room.members) {
        if (m.id == speaker) {
          member = m;
          break;
        }
      }
      if (member != null) {
        final messages = buildGroupTurnMessages(
          speaker: member,
          lastText: lastText,
          independentHistory: room.historyFor(speaker),
          mentions: mentions,
        );
        try {
          final text = await llm!.completeOnce(messages, 512);
          if (text != null && text.trim().isNotEmpty) {
            room.pushMessage(<String, dynamic>{
              'role': 'assistant',
              'member_id': speaker,
              'content': text.trim(),
              'generated': true,
            });
            result['generated'] = true;
            result['generated_text'] = text.trim();
            result['upstream_called'] = true;
            result['independent_history'] = room.historyFor(speaker);
            result['history_total'] = room.history.length;
            result['note'] = '已按 persona 调上游真生成发言并写回独立 history';
          } else {
            result['generated'] = false;
            result['upstream_called'] = true;
            result['reason'] = '上游未返回可用文本（无可用模型 / Key 或调用失败），'
                '如实降级为仅调度';
          }
        } catch (e) {
          result['generated'] = false;
          result['upstream_called'] = true;
          result['reason'] = '发言生成异常：$e';
        }
      }
    } else if (speaker != null) {
      result['generated'] = false;
      result['upstream_called'] = false;
      result['reason'] = llm == null
          ? '未注入 LlmService，仅做调度'
          : '请求指定 generate:false，仅做调度';
    }
    return _json(result, speaker == null ? 422 : 200);
  }

  Future<Response> _groupMessage(Request req, String id) async {
    final room = _groups.get(id);
    if (room == null) {
      return _json(<String, dynamic>{
        'ok': false,
        'error': '未知群聊房间：$id',
      }, 404);
    }
    final b = await _body(req);
    final msg = <String, dynamic>{
      'role': (b['role'] ?? 'user').toString(),
      'member_id': (b['member_id'] ?? '').toString(),
      'content': (b['content'] ?? '').toString(),
    };
    room.pushMessage(msg);
    final filterId = (b['member_id'] ?? '').toString();
    return _json(<String, dynamic>{
      'ok': true,
      'version': agnSoftwareVersion,
      'room_id': id,
      'history_total': room.history.length,
      'independent_history': filterId.isEmpty
          ? room.history
          : room.historyFor(filterId),
      'room': room.toJson(),
    });
  }

  Future<Response> _groupMentions(Request req) async {
    final b = await _body(req);
    final text = (b['text'] ?? '').toString();
    final mentions = parseMentions(text);
    return _json(<String, dynamic>{
      'ok': true,
      'version': agnSoftwareVersion,
      'text': text,
      'mentions': mentions,
      'count': mentions.length,
    });
  }

  // ---------------- P2 A-9 角色卡 AI 生成（结构化层） ----------------

  Future<Response> _cardPrompt(Request req) async {
    final b = await _body(req);
    final idea = (b['idea'] ?? '').toString();
    if (idea.trim().isEmpty) {
      return _json(<String, dynamic>{'ok': false, 'error': 'idea is required'},
          400);
    }
    final lang = (b['lang'] ?? 'zh').toString();
    return _json(<String, dynamic>{
      'ok': true,
      'version': agnSoftwareVersion,
      'upstream_called': false,
      'note': '本端点只返回结构化 prompt / schema；AI 真生成需上游 Key，本版不伪造卡片内容',
      'prompt': buildCardGenPrompt(idea, lang: lang),
    });
  }

  Future<Response> _cardParse(Request req) async {
    final b = await _body(req);
    final raw = (b['raw'] ?? '').toString();
    final r = parseCardDraft(raw);
    return _json(<String, dynamic>{
      'ok': r['ok'] == true,
      'version': agnSoftwareVersion,
      'result': r,
    }, r['ok'] == true ? 200 : 422);
  }

  Future<Response> _cardValidate(Request req) async {
    final b = await _body(req);
    final card = _map(b['card']);
    final r = validateCard(card);
    return _json(<String, dynamic>{
      'ok': r['ok'] == true,
      'version': agnSoftwareVersion,
      'result': r,
    }, r['ok'] == true ? 200 : 422);
  }

  // ---------------- P2 A-6 代码 Diff（Rust 原语统一分派） ----------------

  Future<Response> _codeDiff(Request req) async {
    final b = await _body(req);
    final op = (b['op'] ?? 'code.diff.lines').toString().trim();
    if (!_codeOps.contains(op)) {
      return _json(<String, dynamic>{
        'ok': false,
        'op': op,
        'error': 'unknown code diff op',
        'available': _codeOps.toList()..sort(),
      }, 400);
    }
    // 除 op 外的所有字段原样作为 payload 交给 Rust，支持
    // {a,b,context} 与 {ops} 两种输入形态。
    final payload = Map<String, dynamic>.from(b)..remove('op');
    final r = agnNativeDispatch(op, payload);
    final ok = r['ok'] == true;
    // `.so` 缺失 / 降级 / Rust 报错一律 503，绝不把失败伪装成成功（G7）。
    return _json(<String, dynamic>{
      'ok': ok,
      'version': agnSoftwareVersion,
      'engine': r['engine'] ?? (ok ? 'agn-core' : 'dart-fallback'),
      'result': r,
    }, ok ? 200 : 503);
  }

  // ---------------- §4.2-21 渲染配置（前端真生效数据源） ----------------

  Response _renderConfig(Request req) {
    final advanced = _map(store.config['advanced']);
    final cfg = normalizeRenderConfig(advanced['render_config']);
    return _json(<String, dynamic>{
      'ok': true,
      'version': agnSoftwareVersion,
      'render_config': cfg,
      'keys': cfg.keys.toList()..sort(),
      'frontend_consumed': true,
      'note': 'v1.4.28 仅后端下发；v1.4.31 前端 RenderConfig 已按 7 键真生效（行号/折叠/引用/字号/思考尾部/mermaid）',
    });
  }

  // ---------------- 聚合自检 ----------------

  Response _health(Request req) {
    final ops = agnNativeOps();
    final rustOk = ops['ok'] == true;
    final rustOps = (ops['ops'] is List)
        ? (ops['ops'] as List).map((e) => e.toString()).toSet()
        : <String>{};
    final newPresent = _codeOps.intersection(rustOps).toList()..sort();
    final legacyMissing =
        _legacyNativeOps.difference(rustOps).toList()..sort();
    final cap = capabilitySummary();
    return _json(<String, dynamic>{
      'ok': true,
      'version': agnSoftwareVersion,
      'rust_engine': rustOk ? 'agn-core' : 'dart-fallback',
      'rust_ops_total': rustOps.length,
      'code_diff_ops_declared': _codeOps.length,
      'code_diff_ops_in_rust': newPresent,
      'code_diff_ops_missing_in_rust':
          _codeOps.difference(rustOps).toList()..sort(),
      'v1429_ops_missing_in_rust': legacyMissing,
      'native_matrix_honest': isHonestMatrix(),
      'native_capabilities': cap['total'] ?? 18,
      'implemented_on_device': cap['implemented_on_device'] ?? 0,
      'parallel': registry.summary(),
      'group_rooms': _groups.summary()['total'],
      'card_generation': 'structured_only',
      'card_upstream_called': false,
      'render_config_frontend_consumed': true,
      'disclaimer':
          '本版只交付纯软件可离线验证能力；系统级真执行 / OAuth / SSH / 浏览器 Agent / JS 引擎 / M3 动态取色仍需真机或后续期，绝不冒充完成',
    });
  }
}
