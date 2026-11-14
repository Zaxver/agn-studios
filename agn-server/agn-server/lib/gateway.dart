/// v1.4.4：对外网关 API（/v1/*）——把 agn-server 的 Key 池以标准
/// OpenAI / Anthropic 协议暴露给局域网设备（bootstrap 挂载 /v1/）。
///
/// 移植 网关 核心语义：
/// - POST /v1/chat/completions —— OpenAI 兼容转发（SSE 流式透传）
/// - POST /v1/messages        —— Anthropic Messages 协议 ↔ OpenAI 互译
/// - GET  /v1/models          —— 模型目录（OpenAI 格式）
/// - 路由：按模型 → 提供商 → 排序键选 Key；失败分类冷却 + 换 Key 重试
///   （429 Retry-After / 401·403·配额 30min / 5xx·网络 5s，用 strategy.dart）
/// - 记分：成功 ok++/tftt、失败 fail++ + 换Key计数；usage 入 24h 小时桶
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart';

import 'store.dart';
import 'strategy.dart';

class GatewayApi {
  final Store store;
  GatewayApi(this.store);

  shelf.Response _json(Object o, [int code = 200]) => shelf.Response(code,
      body: jsonEncode(o),
      headers: {'content-type': 'application/json; charset=utf-8'});

  shelf.Response _err(int code, String type, String msg) => _json({
        'error': {'type': type, 'message': msg}
      }, code);

  Router get router {
    final r = Router();
    r.get('/models', (req) => _handleModels());
    r.post('/chat/completions', (req) => _handleChat(req, anthropic: false));
    r.post('/messages', (req) => _handleChat(req, anthropic: true));
    // v1.4.25 §3-A1#11：配置 gateway.embeddings_provider 后真实转发到上游
    // /embeddings；未配置时保持 501 明确文案（v1.4.23 契约零回归）。
    r.post('/embeddings', (req) => _handleEmbeddings(req));
    r.all('/<ignored|.*>',
        (req) => _err(404, 'not_found', 'unknown /v1 route'));
    return r;
  }

  // ================= GET /v1/models =================
  shelf.Response _handleModels() {
    final g = cfgMap(store.config['gateway']);
    final groups = cfgMap(g['groups']);
    return _json({
      'object': 'list',
      'data': [
        for (final m in store.models)
          {
            'id': m['id'],
            'object': 'model',
            'owned_by': m['prov'] ?? 'agn',
          },
        // 模型组也作为可请求的 model id 暴露（路由时组内轮换）
        for (final name in groups.keys)
          {'id': name, 'object': 'model', 'owned_by': 'agn-group'},
      ],
    });
  }

  // ================= POST /v1/embeddings（v1.4.25） =================
  /// 默认（未配置 `gateway.embeddings_provider`）保持 501 明确文案，避免假装实现；
  /// 配置后按该 provider 的 base + Key 池真实转发请求体，并把上游响应原样回传。
  /// 仅支持 OpenAI 兼容的 /embeddings，不做协议互译（如实标注）。
  Future<shelf.Response> _handleEmbeddings(shelf.Request req) async {
    final g = cfgMap(store.config['gateway']);
    final providerName = (g['embeddings_provider'] ?? '').toString();
    if (providerName.isEmpty) {
      return _err(501, 'not_implemented', embeddingsNotSupportedMessage);
    }
    Map<String, dynamic> body;
    try {
      body = jsonDecode(await req.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return _err(400, 'invalid_request', 'request body is not valid JSON');
    }
    if ((body['model'] ?? '').toString().isEmpty) {
      return _err(400, 'invalid_request', 'model is required');
    }
    Map<String, dynamic>? prov;
    for (final p in store.providers) {
      if ((p['name'] ?? '').toString() == providerName) {
        prov = Map<String, dynamic>.from(p);
        break;
      }
    }
    if (prov == null) {
      return _err(404, 'provider_not_found',
          'embeddings_provider "$providerName" 未在提供商列表中配置');
    }
    final base = (prov['base'] ?? '').toString();
    if (base.isEmpty) {
      return _err(503, 'no_base', '提供商 "$providerName" 未配置 base URL');
    }
    Map<String, dynamic>? key;
    for (final k in store.keys) {
      final st = (k['status'] ?? 'available').toString();
      if ((k['prov'] ?? '').toString() == providerName &&
          st != 'cooling' &&
          st != 'disabled' &&
          st != 'invalid') {
        key = k;
        break;
      }
    }
    if (key == null) {
      return _err(503, 'no_key',
          '提供商 "$providerName" 无可用 Key（全部冷却/禁用/未配置）');
    }
    final uri = Uri.parse(
        '${base.replaceAll(RegExp(r'/$'), '')}/embeddings');
    final client = HttpClient();
    try {
      final rq = await client.postUrl(uri).timeout(const Duration(seconds: 15));
      rq.headers.set('content-type', 'application/json');
      rq.headers.set('authorization', 'Bearer ${key['realKey'] ?? ''}');
      rq.add(utf8.encode(jsonEncode(body)));
      final rs = await rq.close().timeout(const Duration(seconds: 60));
      final raw = await utf8.decoder.bind(rs).join();
      if (rs.statusCode >= 400) {
        coolKey(key, coolSecondsFor(rs.statusCode, {}, raw),
            'embeddings HTTP ${rs.statusCode}', invalid: false);
        store.markDirty();
        return _err(rs.statusCode, 'upstream_error',
            raw.length > 600 ? '${raw.substring(0, 600)}…' : raw);
      }
      scoreKey(key, tfttMs: 0);
      store.markDirty();
      dynamic data;
      try {
        data = jsonDecode(raw);
      } catch (_) {
        data = raw;
      }
      // 上游返回非 JSON 时包一层，保证客户端拿到合法 JSON
      return _json(data is Map ? data : {'data': data}, rs.statusCode);
    } catch (e) {
      return _err(502, 'upstream_error', 'embeddings 转发失败: $e');
    } finally {
      client.close();
    }
  }

  // ================= 主流程 =================
  Future<shelf.Response> _handleChat(shelf.Request req,
      {required bool anthropic}) async {
    Map<String, dynamic> body;
    try {
      body = jsonDecode(await req.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return _err(400, 'invalid_request', 'request body is not valid JSON');
    }

    // —— Anthropic → OpenAI 请求转换 ——
    var openaiBody = body;
    if (anthropic) openaiBody = anthropicToOpenai(body);

    final model = (openaiBody['model'] ?? '') as String;
    if (model.isEmpty) {
      return _err(400, 'invalid_request', 'model is required');
    }
    // v1.4.15：模型禁用真实生效——目录内 on==false 的模型拒绝路由
    // （此前只在前端选择列表过滤，直接请求 /v1 网关仍可用，验收反馈无效）
    var modelDisabled = false;
    for (final m in store.models) {
      if (m['id'] == model) {
        modelDisabled = m['on'] == false;
        break;
      }
    }
    if (modelDisabled) {
      return _err(404, 'model_disabled',
          'model "$model" is disabled（在 AGN 设置 → 模型设置 中重新启用）');
    }
    final wantStream = (openaiBody['stream'] ?? false) == true;
    final maxRetry = ((cfgMap(store.config['gateway'])['max_retry'] ?? 3) as num)
        .toInt()
        .clamp(1, 10);
    // v1.4.23 P1-5：Anthropic 流式请求向上游索要真实 usage（末尾 chunk），
    // 供 SSE 互译回填；上游不认该选项时由累计文本字符数估算兜底。
    // 仅作用于需要互译的 anthropic 分支，不改变 OpenAI 客户端直连的透传协议。
    final forwardBody = (wantStream && anthropic)
        ? <String, dynamic>{
            ...openaiBody,
            'stream_options': <String, dynamic>{
              ...(openaiBody['stream_options'] is Map
                  ? Map<String, dynamic>.from(
                      openaiBody['stream_options'] as Map)
                  : const <String, dynamic>{}),
              'include_usage': true,
            },
          }
        : openaiBody;

    // —— 选 Key → 转发 → 失败换 Key 重试 ——
    Object? lastErrBody;
    int? lastErrCode;
    for (var attempt = 0; attempt < maxRetry; attempt++) {
      final route = _route(model);
      if (route == null) {
        return _err(503, 'no_key',
            'no available key for model "$model"（全部冷却/未配置）');
      }
      final (prov, key) = route;
      final sw = Stopwatch()..start();
      try {
        final uri = Uri.parse(
            '${(prov['base'] as String? ?? '').replaceAll(RegExp(r'/$'), '')}'
            '/chat/completions');
        // dart:io HttpClient（与 llm.dart 一致；package:http 不在依赖里）
        final rq = await HttpClient()
            .postUrl(uri)
            .timeout(const Duration(seconds: 15));
        rq.headers.set('content-type', 'application/json');
        rq.headers.set('authorization', 'Bearer ${key['realKey'] ?? ''}');
        rq.add(utf8.encode(jsonEncode(forwardBody)));
        final rs = await rq.close().timeout(const Duration(seconds: 120));

        // 上游报错 → 分类冷却 + 换 Key
        if (rs.statusCode >= 400) {
          final errBody = await utf8.decoder.bind(rs).join();
          lastErrCode = rs.statusCode;
          lastErrBody = errBody;
          coolKey(
              key,
              coolSecondsFor(rs.statusCode, {}, errBody),
              'HTTP ${rs.statusCode}: ${errBody.length > 180 ? '${errBody.substring(0, 180)}…' : errBody}',
              invalid: rs.statusCode == 401 || rs.statusCode == 403);
          store.stats['key_switches'] =
              ((store.stats['key_switches'] ?? 0) as num).toInt() + 1;
          continue;
        }

        // —— 成功：记分 + 转发响应 ——
        final tftt = sw.elapsedMilliseconds;
        scoreKey(key, tfttMs: tftt);
        store.markDirty();
        _bumpHourly(openaiBody);

        if (!wantStream) {
          final raw = await utf8.decoder.bind(rs).join();
          dynamic data;
          try {
            data = jsonDecode(raw);
          } catch (_) {
            data = raw;
          }
          if (anthropic) {
            return _json(openaiToAnthropic(data, model, openaiBody),
                rs.statusCode);
          }
          return shelf.Response(rs.statusCode, body: raw,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }

        // 流式：SSE 透传（Anthropic 请求则逐事件转换；转换器自己负责 close）
        if (anthropic) {
          final controller = StreamController<List<int>>();
          _pumpAnthropicSse(rs, controller, model, openaiBody);
          return shelf.Response(rs.statusCode,
              body: controller.stream,
              headers: {
                'content-type': 'text/event-stream; charset=utf-8',
                'cache-control': 'no-cache',
              });
        }
        return shelf.Response(rs.statusCode,
            body: rs,
            headers: {
              'content-type': 'text/event-stream; charset=utf-8',
              'cache-control': 'no-cache',
            });
      } catch (e) {
        lastErrBody = 'upstream error: $e';
        coolKey(key, coolSecondsFor(null, const {}, '$e'), 'network: $e');
        store.stats['key_switches'] =
            ((store.stats['key_switches'] ?? 0) as num).toInt() + 1;
        continue;
      }
    }
    return _err(lastErrCode ?? 502, 'upstream_error',
        lastErrBody is String ? lastErrBody : jsonEncode(lastErrBody));
  }

  /// 模型 → (提供商, Key)。找不到提供商时退化为任意提供商的可用 Key。
  /// （排序键策略 + 游标轮换，见 strategy.dart）
  /// v1.4.4：模型组支持——请求的 model 若不在模型目录但在
  /// config.gateway.groups 里（组名 → 成员模型列表），从成员中按游标
  /// 轮换取一个再路由（组内成员共享同一入口名，多上游负载分散）。
  (Map<String, dynamic>, Map<String, dynamic>)? _route(String model) {
    final g = cfgMap(store.config['gateway']);
    final st = cfgMap(g['strategy']);
    final sortKeys = [
      for (final s in (st['sort'] as List? ?? const ['K'])) s.toString()
    ];
    var target = model;
    final inCatalog = store.models.any((m) => m['id'] == model);
    if (!inCatalog) {
      final groups = cfgMap(g['groups']);
      final members = groups[model] is List
          ? (groups[model] as List).map((e) => e.toString()).toList()
          : <String>[];
      if (members.isNotEmpty) {
        // 组内按游标轮换取成员（每请求轮换 = 简单负载均衡）
        // v1.4.15：组内成员也须未被禁用（on!=false）
        final valid = members
            .where((m) =>
                store.models.any((x) => x['id'] == m && x['on'] != false))
            .toList();
        if (valid.isNotEmpty) target = valid[_nextCursor() % valid.length];
      }
    }
    String? provName;
    for (final m in store.models) {
      if (m['id'] == target) {
        provName = m['prov'] as String?;
        break;
      }
    }
    Map<String, dynamic>? prov;
    if (provName != null) {
      for (final p in store.providers) {
        if (p['id'] == provName || p['name'] == provName) {
          prov = p;
          break;
        }
      }
    }
    final keys = store.keys.toList();
    // 优先该提供商的 Key；该提供商无 Key 时退化为全池
    var pool = provName == null
        ? keys
        : keys.where((k) => k['prov'] == provName).toList();
    if (pool.isEmpty && provName != null) pool = keys;
    final key = pickKeyByStrategy(pool, sortKeys, _nextCursor);
    if (key == null) return null;
    return ((prov ?? (provName != null ? {'name': provName} : <String, dynamic>{})),
        key);
  }

  int _cursor = 0;
  int _nextCursor() => _cursor++;

  /// usage 入 24h 小时桶（网关统计页直方图）
  void _bumpHourly(Map<String, dynamic> openaiBody) {
    final now = DateTime.now();
    final h =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} ${now.hour.toString().padLeft(2, '0')}';
    final hist = store.stats['hourly'] is Map
        ? Map<String, dynamic>.from(store.stats['hourly'] as Map)
        : <String, dynamic>{};
    final cur = hist[h] is Map
        ? Map<String, dynamic>.from(hist[h] as Map)
        : <String, dynamic>{'req': 0, 'tok': 0};
    cur['req'] = ((cur['req'] ?? 0) as num).toInt() + 1;
    final u = openaiBody['usage'];
    if (u is Map) {
      cur['tok'] = ((cur['tok'] ?? 0) as num).toInt() +
          (((u['total_tokens'] ?? 0) as num?)?.toInt() ?? 0);
    }
    hist[h] = cur;
    // 只保留 48 小时
    final keys = hist.keys.toList()..sort();
    while (keys.length > 48) {
      hist.remove(keys.removeAt(0));
    }
    store.stats['hourly'] = hist;
  }

  // ================= Anthropic ↔ OpenAI 互译 =================
  /// Anthropic /v1/messages 请求 → OpenAI /chat/completions 请求
  Map<String, dynamic> anthropicToOpenai(Map<String, dynamic> a) {
    final messages = <Map<String, dynamic>>[];
    final sys = a['system'];
    if (sys is String && sys.isNotEmpty) {
      messages.add({'role': 'system', 'content': sys});
    } else if (sys is List) {
      final text = sys
          .whereType<Map>()
          .map((b) => b['text'])
          .whereType<String>()
          .join('\n');
      if (text.isNotEmpty) messages.add({'role': 'system', 'content': text});
    }
    for (final m in (a['messages'] as List? ?? const [])) {
      if (m is! Map) continue;
      final role = (m['role'] ?? 'user') as String;
      final content = m['content'];
      if (content is String) {
        messages.add({'role': role, 'content': content});
        continue;
      }
      // blocks：text / image / tool_use / tool_result
      var textBuf = '';
      final toolCalls = <Map<String, dynamic>>[];
      final toolResults = <Map<String, dynamic>>[];
      for (final b in (content as List? ?? const [])) {
        if (b is! Map) continue;
        switch (b['type']) {
          case 'text':
            textBuf += (b['text'] ?? '') as String;
          case 'image':
            final src = b['source'] as Map? ?? {};
            if (src['type'] == 'base64') {
              messages.add({
                'role': role,
                'content': [
                  {
                    'type': 'image_url',
                    'image_url': {
                      'url':
                          'data:${src['media_type'] ?? 'image/png'};base64,${src['data']}'
                    }
                  }
                ],
              });
            }
          case 'tool_use':
            toolCalls.add({
              'id': b['id'],
              'type': 'function',
              'function': {'name': b['name'], 'arguments': jsonEncode(b['input'] ?? {})},
            });
          case 'tool_result':
            String out;
            final c = b['content'];
            if (c is String) {
              out = c;
            } else if (c is List) {
              out = c.whereType<Map>().map((x) => x['text'] ?? '').join('\n');
            } else {
              out = '';
            }
            toolResults.add({
              'role': 'tool',
              'tool_call_id': b['tool_use_id'],
              'content': out,
            });
        }
      }
      if (toolCalls.isNotEmpty) {
        messages.add({
          'role': 'assistant',
          if (textBuf.isNotEmpty) 'content': textBuf,
          'tool_calls': toolCalls,
        });
      } else if (textBuf.isNotEmpty) {
        messages.add({'role': role, 'content': textBuf});
      }
      messages.addAll(toolResults);
    }
    // tools：input_schema → parameters
    final tools = (a['tools'] as List?)
        ?.whereType<Map>()
        .map((t) => {
              'type': 'function',
              'function': {
                'name': t['name'],
                if (t['description'] != null) 'description': t['description'],
                'parameters': t['input_schema'] ?? {},
              }
            })
        .toList();
    return {
      'model': a['model'],
      'messages': messages,
      'max_tokens': a['max_tokens'] ?? 4096,
      if (a['temperature'] != null) 'temperature': a['temperature'],
      if (a['top_p'] != null) 'top_p': a['top_p'],
      if (a['stream'] != null) 'stream': a['stream'],
      if (tools != null && tools.isNotEmpty) 'tools': tools,
      if (a['stop_sequences'] is List && (a['stop_sequences'] as List).isNotEmpty)
        'stop': a['stop_sequences'],
    };
  }

  /// OpenAI 非流式响应 → Anthropic message
  Map<String, dynamic> openaiToAnthropic(
      dynamic o, String model, Map<String, dynamic> req) {
    if (o is! Map) {
      final text = jsonEncode(o);
      return {
        'id': 'msg_err', 'type': 'message', 'role': 'assistant',
        'model': model,
        'content': [
          {'type': 'text', 'text': text}
        ],
        'stop_reason': 'end_turn', 'stop_sequence': null,
        // v1.4.23 P1-5：异常响应无真实 usage，按请求/响应文本估算兜底并标注
        'usage': toAnthropicUsage(normalizeUsage(null,
            promptText: requestPromptText(req), completionText: text)),
      };
    }
    final choice = (o['choices'] as List? ?? const []).firstOrNull;
    final msg = choice is Map ? (choice['message'] as Map? ?? {}) : <String, dynamic>{};
    final content = <Map<String, dynamic>>[];
    final text = (msg['content'] ?? '') as String;
    if (text.isNotEmpty) content.add({'type': 'text', 'text': text});
    if (msg['reasoning_content'] is String) {
      content.insert(0, {'type': 'thinking', 'thinking': msg['reasoning_content']});
    }
    for (final tc in (msg['tool_calls'] as List? ?? const [])) {
      if (tc is! Map) continue;
      final fn = tc['function'] as Map? ?? {};
      dynamic input;
      try {
        input = jsonDecode((fn['arguments'] ?? '{}') as String? ?? '{}');
      } catch (_) {
        input = {};
      }
      content.add({
        'type': 'tool_use',
        'id': tc['id'] ?? 'tu_${DateTime.now().millisecondsSinceEpoch}',
        'name': fn['name'],
        'input': input,
      });
    }
    final finish = (choice is Map ? choice['finish_reason'] : null) as String?;
    final rawUsage = o['usage'] is Map
        ? Map<String, dynamic>.from(o['usage'] as Map)
        : null;
    return {
      'id': (o['id'] ?? 'msg_${DateTime.now().millisecondsSinceEpoch}') as String,
      'type': 'message',
      'role': 'assistant',
      'model': model,
      'content': content,
      'stop_reason': switch (finish) {
        'tool_calls' => 'tool_use',
        'length' => 'max_tokens',
        _ => 'end_turn',
      },
      'stop_sequence': null,
      // v1.4.23 P1-5：复用 normalizeUsage，兼容 OpenAI/Anthropic 两套字段名，
      // 上游缺 usage 时按字符数估算兜底（estimated 标注），不再写死 0。
      'usage': toAnthropicUsage(normalizeUsage(rawUsage,
          promptText: requestPromptText(req), completionText: text)),
    };
  }

  /// OpenAI SSE → Anthropic SSE 事件流转换（message_start/content_block_*/
  /// content_block_delta/message_delta/message_stop）
  void _pumpAnthropicSse(
      HttpClientResponse upstream,
      StreamController<List<int>> out,
      String model,
      Map<String, dynamic> req) {
    final buf = StringBuffer();
    final completionBuf = StringBuffer(); // 累计输出文本（估算兜底用）
    final chunkUsages = <Map<String, dynamic>?>[]; // 各 chunk 的 usage（include_usage）
    final promptText = requestPromptText(req);
    var started = false;
    var textBlockOpen = false;
    var blockIdx = 0;
    // tool_use 块：openai index → anthropic block index
    final toolBlocks = <int, int>{};
    var stopReason = 'end_turn';

    // v1.4.23 P1-5：message_start 早于上游 usage 到达，先按请求文本估算并
    // 标注 estimated；流结束 message_delta 用累计真实值回填。两处字段结构
    // 与 OpenAI 侧（prompt_tokens/completion_tokens）语义一致。
    Map<String, dynamic> startUsage() => mergeStreamUsage(
        const <Map<String, dynamic>?>[], promptText: promptText);
    Map<String, dynamic> finalUsage() => mergeStreamUsage(chunkUsages,
        promptText: promptText, completionText: completionBuf.toString());

    upstream
        .transform(utf8.decoder)
        .listen((chunk) {
      buf.write(chunk);
      for (final raw in buf.toString().split('\n\n')) {
        final line = raw
            .split('\n')
            .firstWhere((l) => l.startsWith('data:'), orElse: () => '');
        if (!line.startsWith('data:')) continue;
        final payload = line.substring(5).trim();
        if (payload == '[DONE]') {
          _anthropicClose(out, blockIdx, textBlockOpen, stopReason,
              finalUsage(), model, started: started);
          return;
        }
        dynamic ev;
        try {
          ev = jsonDecode(payload);
        } catch (_) {
          continue;
        }
        if (ev is! Map) continue;
        if (!started) {
          started = true;
          out.add(utf8.encode('event: message_start\ndata: ${jsonEncode({
                'type': 'message_start',
                'message': {
                  'id': ev['id'] ?? 'msg_${DateTime.now().millisecondsSinceEpoch}',
                  'type': 'message', 'role': 'assistant', 'model': model,
                  'content': const [],
                  'usage': toAnthropicUsage(startUsage()),
                }
              })}\n\n'));
        }
        // 收集每个 chunk 的 usage（include_usage 的末尾 chunk 也在此，
        // 即使其 choices 为空）——统一交给 mergeStreamUsage 累计。
        final u = ev['usage'];
        chunkUsages.add(u is Map ? Map<String, dynamic>.from(u) : null);
        final choice = (ev['choices'] as List? ?? const []).firstOrNull;
        if (choice is! Map) continue;
        final delta = choice['delta'] as Map? ?? {};

        // 文本增量
        final piece = delta['content'];
        if (piece is String && piece.isNotEmpty) {
          completionBuf.write(piece);
          if (!textBlockOpen) {
            textBlockOpen = true;
            out.add(utf8.encode(
                'event: content_block_start\ndata: ${jsonEncode({
                  'type': 'content_block_start',
                  'index': blockIdx,
                  'content_block': {'type': 'text', 'text': ''}
                })}\n\n'));
          }
          out.add(utf8.encode(
              'event: content_block_delta\ndata: ${jsonEncode({
                'type': 'content_block_delta',
                'index': blockIdx,
                'delta': {'type': 'text_delta', 'text': piece}
              })}\n\n'));
        }
        // 推理内容（thinking 透传）
        final think = delta['reasoning_content'];
        if (think is String && think.isNotEmpty) {
          completionBuf.write(think);
          out.add(utf8.encode(
              'event: content_block_delta\ndata: ${jsonEncode({
                'type': 'content_block_delta',
                'index': blockIdx,
                'delta': {'type': 'thinking_delta', 'thinking': think}
              })}\n\n'));
        }
        // 工具调用增量
        for (final tc in (delta['tool_calls'] as List? ?? const [])) {
          if (tc is! Map) continue;
          final idx = (tc['index'] ?? 0) as int;
          if (!toolBlocks.containsKey(idx)) {
            final fn = tc['function'] as Map? ?? {};
            blockIdx += 1;
            toolBlocks[idx] = blockIdx;
            out.add(utf8.encode(
                'event: content_block_start\ndata: ${jsonEncode({
                  'type': 'content_block_start',
                  'index': blockIdx,
                  'content_block': {
                    'type': 'tool_use',
                    'id': tc['id'] ?? 'tu_${DateTime.now().millisecondsSinceEpoch}_$idx',
                    'name': fn['name'] ?? '',
                    'input': {},
                  }
                })}\n\n'));
          }
          final args = (tc['function'] as Map? ?? {})['arguments'];
          if (args is String && args.isNotEmpty) {
            completionBuf.write(args);
            out.add(utf8.encode(
                'event: content_block_delta\ndata: ${jsonEncode({
                  'type': 'content_block_delta',
                  'index': toolBlocks[idx],
                  'delta': {'type': 'input_json_delta', 'partial_json': args}
                })}\n\n'));
          }
        }
        final fr = choice['finish_reason'];
        if (fr is String) {
          stopReason = switch (fr) {
            'tool_calls' => 'tool_use',
            'length' => 'max_tokens',
            _ => 'end_turn',
          };
        }
      }
      // 保留不完整尾部
      final s = buf.toString();
      final lastSep = s.lastIndexOf('\n\n');
      buf.clear();
      if (lastSep >= 0 && lastSep + 2 < s.length) {
        buf.write(s.substring(lastSep + 2));
      }
    }, onDone: () {
      _anthropicClose(out, blockIdx, textBlockOpen, stopReason,
          finalUsage(), model,
          started: started);
    }, onError: (Object e) {
      if (!out.isClosed) out.addError(e);
      if (!out.isClosed) out.close();
    });
  }

  void _anthropicClose(StreamController<List<int>> out, int blockIdx,
      bool textBlockOpen, String stopReason,
      Map<String, dynamic> normalized, String model,
      {required bool started}) {
    if (out.isClosed) return;
    if (!started) {
      // v1.4.23 P1-5：空流兜底的 message_start 也用归一化 usage（估算/真实），不再写死 0
      out.add(utf8.encode('event: message_start\ndata: ${jsonEncode({
            'type': 'message_start',
            'message': {
              'id': 'msg_${DateTime.now().millisecondsSinceEpoch}',
              'type': 'message', 'role': 'assistant', 'model': model,
              'content': const [],
              'usage': toAnthropicUsage(normalized),
            }
          })}\n\n'));
    }
    if (textBlockOpen || blockIdx == 0) {
      out.add(utf8.encode(
          'event: content_block_stop\ndata: ${jsonEncode({
            'type': 'content_block_stop', 'index': blockIdx
          })}\n\n'));
    }
    // v1.4.23 P1-5：message_delta 与 message_start 同构同源，
    // usage 字段与 OpenAI 侧（prompt_tokens/completion_tokens）一致。
    out.add(utf8.encode('event: message_delta\ndata: ${jsonEncode({
          'type': 'message_delta',
          'delta': {'stop_reason': stopReason, 'stop_sequence': null},
          'usage': toAnthropicUsage(normalized),
        })}\n\n'));
    out.add(utf8.encode(
        'event: message_stop\ndata: {"type":"message_stop"}\n\n'));
    out.close();
  }
}

// ================= usage 归一化（顶层纯函数，便于单测 + 三处接线复用） =================

/// embeddings 端点（保持 501，未实现）的明确文案：不假装实现，指引使用
/// 兼容 OpenAI 的上游。router 与测试共用此常量。
const String embeddingsNotSupportedMessage =
    'embeddings 暂不支持，请使用兼容 OpenAI 的上游（本网关仅转发 chat/completions 与 messages）';

/// 字符数估算 token 数兜底：约 4 字符 ≈ 1 token（保守上取整）。
/// 空文本返回 0；是否为估算由 normalizeUsage 的 `estimated` 字段如实标注。
int estimateTokens(String text) =>
    text.isEmpty ? 0 : (text.length / 4).ceil();

/// 从 OpenAI 请求体拼接用于估算的 prompt 文本（messages 的 content）。
String requestPromptText(Map<String, dynamic> req) {
  final buf = StringBuffer();
  for (final m in (req['messages'] as List? ?? const [])) {
    if (m is! Map) continue;
    final c = m['content'];
    if (c is String) {
      buf.write(c);
    } else if (c is List) {
      for (final b in c) {
        if (b is Map && b['text'] is String) buf.write(b['text'] as String);
      }
    }
  }
  return buf.toString();
}

/// 归一化上游 usage：兼容 OpenAI（prompt_tokens/completion_tokens）与
/// Anthropic（input_tokens/output_tokens）两套字段名；任一字段缺失时用
/// 字符数估算兜底，并以 `estimated=true` + `estimate_note` 如实标注，
/// 绝不写死 0 冒充真实值。返回值同时含两套字段且数值一致，保证互译到
/// Anthropic / OpenAI 任一侧对齐。
Map<String, dynamic> normalizeUsage(
  Map<String, dynamic>? raw, {
  String? promptText,
  String? completionText,
}) {
  int? pick(Map<String, dynamic> m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v is num) return v.toInt();
    }
    return null;
  }

  final m = raw ?? const <String, dynamic>{};
  final pi = pick(m, const ['prompt_tokens', 'input_tokens']);
  final po = pick(m, const ['completion_tokens', 'output_tokens']);
  final estimated = pi == null || po == null;
  final input = pi ?? estimateTokens(promptText ?? '');
  final output = po ?? estimateTokens(completionText ?? '');
  return <String, dynamic>{
    'input_tokens': input,
    'output_tokens': output,
    'prompt_tokens': input,
    'completion_tokens': output,
    'total_tokens': input + output,
    'estimated': estimated,
    if (estimated)
      'estimate_note': '上游未提供 usage，按字符数估算（约 4 字符/token）',
  };
}

/// 投影为 Anthropic `usage` 形状（input_tokens/output_tokens），并透出
/// `estimated` 标注。额外字段不影响既有协议（客户端忽略未知字段）。
Map<String, dynamic> toAnthropicUsage(Map<String, dynamic> normalized) =>
    <String, dynamic>{
      'input_tokens': normalized['input_tokens'],
      'output_tokens': normalized['output_tokens'],
      if (normalized['estimated'] == true) 'estimated': true,
    };

/// 汇总流式各 SSE chunk 的 usage，兼容两类上游：
/// - `stream_options.include_usage`：末尾单块给完整累计值；
/// - 逐块带累计值：prompt/completion 取所有已见 chunk 的最大值。
/// 再统一交给 normalizeUsage（缺失字段用文本估算兜底）。
Map<String, dynamic> mergeStreamUsage(
  Iterable<Map<String, dynamic>?> chunkUsages, {
  String? promptText,
  String? completionText,
}) {
  int? pick(Map<String, dynamic> m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v is num) return v.toInt();
    }
    return null;
  }
  void maxInto(Map<String, dynamic> acc, String key, int? v) {
    if (v == null) return;
    final cur = acc[key] is num ? (acc[key] as num).toInt() : null;
    if (cur == null || v > cur) acc[key] = v;
  }

  final acc = <String, dynamic>{};
  for (final u in chunkUsages) {
    if (u == null) continue;
    maxInto(acc, 'prompt_tokens',
        pick(u, const ['prompt_tokens', 'input_tokens']));
    maxInto(acc, 'completion_tokens',
        pick(u, const ['completion_tokens', 'output_tokens']));
  }
  return normalizeUsage(acc.isEmpty ? null : acc,
      promptText: promptText, completionText: completionText);
}
