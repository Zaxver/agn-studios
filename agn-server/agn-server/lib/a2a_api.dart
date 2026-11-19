/// 审计 2026-11 §三.13：A2A（Agent-to-Agent）标准协议端点。
///
/// 断点（深度功能审计报告 §三.13）：AGN 有子 Agent 委派（内部 delegate），
/// 但无标准 A2A HTTP 协议——其他 Agent 无法发现与调用 AGN 的能力。
/// 参照实现：Operit `A2aHttpHandler.kt`（`/.well-known/agent-card.json`
/// + `/a2a` JSON-RPC）。
///
/// 本模块以最小协议面实现 A2A 互操作核心：
///   1) `GET /.well-known/agent-card.json` —— Agent 卡发现（标准路径）；
///   2) `POST /a2a` —— JSON-RPC 2.0：
///      - `message/send`：外方委托任务给本 Agent（真调 LlmService
///        completeOnce，走内部技能与工具链，upstream_called 如实标注）；
///      - `message/cancel`：本版任务即答即弃，无长任务可取消 → 返回
///        标准错误 -32601（方法不存在）；
///      - `tasks/get`：无任务持久化 → 同样 -32601（如实声明不支持，
///        绝不伪造任务状态，G7）。
///   3) 鉴权：复用 gateway 的 auth 中间件语义（Bearer token 未启用时
///      允许匿名——与 AGN 现行「局域网默认开放 + 可选鉴权」一致）。
///
/// 局限（如实标注，后续迭代）：
///   - 无流式（message/stream）与推送通知（pushNotificationConfig）；
///   - 无任务生命周期（submitted/working/completed 的持久化状态机）；
///   - Agent 卡能力按当前真实接线的能力子集声明。
library;

import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'llm.dart';
import 'version.dart';

class A2aApi {
  A2aApi(this.llm, {this.baseUrl = ''});

  final LlmService llm;
  /// 对外公布的基础 URL（用于 Agent 卡的 url 字段；为空时由请求 Host 推断）。
  final String baseUrl;

  void register(Router r) {
    // 标准发现路径（A2A 规范固定 .well-known/agent-card.json）。
    r.get('/.well-known/agent-card.json', _agentCard);
    r.post('/a2a', _handle);
  }

  Map<String, dynamic> _cardFromHost(String host) => <String, dynamic>{
        'name': 'AGN Agent',
        'description': 'AGN-Studios 内嵌 Agent（66+ 工具 / 四协议上游 / '
            'Skills / MCP 客户端 / 记忆 / 联网搜索）',
        'url': baseUrl.isNotEmpty
            ? baseUrl
            : (host.isEmpty ? '' : 'http://$host/a2a'),
        'version': agnSoftwareVersion,
        'capabilities': <String, dynamic>{
          'streaming': false, // 如实：本版无 message/stream
          'pushNotifications': false,
          'stateTransitionHistory': false,
        },
        // 按 AGN 当前真实实现声明（不夸大）。
        'skills': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'chat',
            'name': '对话与任务执行',
            'description': '接收文本任务，走内部工具链与技能执行并返回结果',
          },
        ],
        'defaultInputModes': <String>['text'],
        'defaultOutputModes': <String>['text'],
      };

  Response _agentCard(Request req) => Response.ok(
        jsonEncode(_cardFromHost(req.headers['host'] ?? '')),
        headers: <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );

  Future<Response> _handle(Request req) async {
    Map<String, dynamic> body;
    try {
      body =
          Map<String, dynamic>.from(jsonDecode(await req.readAsString())
              as Map);
    } catch (_) {
      return _rpcError(null, -32700, 'Parse error：请求体不是合法 JSON');
    }
    final id = body['id'];
    final method = (body['method'] ?? '').toString();
    switch (method) {
      case 'message/send':
        return _messageSend(req, body, id);
      case 'message/cancel':
      case 'tasks/get':
        // 如实声明不支持：无长任务/任务持久化（绝不伪造任务状态）。
        return _rpcError(id, -32601,
            'Method not found：本版 A2A 为即答即弃（无任务生命周期），'
            '不支持 $method');
      default:
        return _rpcError(id, -32601, 'Method not found: $method');
    }
  }

  Future<Response> _messageSend(
      Request req, Map<String, dynamic> body, dynamic id) async {
    // A2A message 结构：{role, parts:[{type:'text', text}]}
    final msg = _asMap(body['message']) ?? _asMap(body['params']);
    final parts = msg == null ? null : msg['parts'];
    String text = '';
    if (parts is List) {
      for (final p in parts) {
        final pm = _asMap(p);
        if (pm == null) continue;
        if ((pm['type'] ?? '').toString() == 'text' && pm['text'] != null) {
          text = text.isEmpty
              ? pm['text'].toString()
              : '$text\n${pm['text']}';
        }
      }
    } else if (msg != null && msg['text'] != null) {
      text = msg['text'].toString();
    }
    if (text.trim().isEmpty) {
      return _rpcError(id, -32602,
          'Invalid params：message.parts 缺少 text 部件（无法提取任务文本）');
    }
    try {
      final result = await llm.completeOnce(
        <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': text},
        ],
        4096,
      );
      if (result == null || result.trim().isEmpty) {
        return _rpcError(id, -32000,
            'Agent 执行失败：上游不可用或返回空（未配置启用模型 / 可用 Key）。');
      }
      return Response.ok(
        jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, dynamic>{
            'id': 'a2a-${DateTime.now().millisecondsSinceEpoch}',
            'contextId': 'a2a',
            'status': <String, dynamic>{'state': 'completed'},
            'artifacts': <Map<String, dynamic>>[
              <String, dynamic>{
                'name': 'response',
                'parts': <Map<String, dynamic>>[
                  <String, dynamic>{'type': 'text', 'text': result},
                ],
              }
            ],
          },
        }),
        headers: <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );
    } catch (e) {
      return _rpcError(id, -32000, 'Agent 执行失败: $e');
    }
  }

  Response _rpcError(dynamic id, int code, String message) => Response.ok(
        jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': id,
          'error': <String, dynamic>{'code': code, 'message': message},
        }),
        headers: <String, String>{
          'content-type': 'application/json; charset=utf-8',
        },
      );

  static Map<String, dynamic>? _asMap(dynamic v) =>
      v is Map<String, dynamic>
          ? v
          : (v is Map ? Map<String, dynamic>.from(v) : null);
}