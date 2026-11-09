/// AGN Server —— WebSocket 聊天
/// 协议与前端一致：
/// 客户端 → {type:'chat', conversation_id, content, model, env, ...}
///          {type:'cancel', conversation_id}
///          {type:'bridge_result', call_id, output, success}
/// 服务端 → status → (tool_call/tool_result) → text_chunk* → done(含 thinking/usage)
///          {type:'bridge', call_id, tool, args}  ← 需要前端原生能力时下发
library;

import 'dart:async';
import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'ids.dart';
import 'llm.dart';
import 'store.dart';

class ChatService {
  ChatService(this.store) : _llm = LlmService(store);

  final Store store;
  final LlmService _llm;
  /// v1.4.26：暴露给 ApiAdvanced 读取工具统计 / 后台任务板（同一进程单例）。
  LlmService get llm => _llm;
  final Set<WebSocketChannel> _clients = {};
  // v1.4.0：取消标志按会话 id 关联（此前按连接关联——心跳/重连会重建 WS，
  // 停止生成发到新连接、旧连接上的生成收不到取消 → 表现为"停止后不保存"）
  final Map<String, bool> _cancelByConv = {};
  // v1.4.0：原生能力桥接（后端工具 → 前端 MethodChannel 执行 → 回传）
  final Map<String, Completer<Map<String, dynamic>>> _bridgeWaiters = {};

  Handler get handler {
    return webSocketHandler((WebSocketChannel webSocket) {
      _clients.add(webSocket);
      store.log('info', 'ws', '客户端接入（在线 ${_clients.length}）');
      webSocket.sink.add(jsonEncode({
        'type': 'hello',
        'message': 'AGN Server 已连接',
      }));

      webSocket.stream.listen(
        (data) {
          try {
            final req = jsonDecode(data.toString());
            if (req is Map && req['type'] == 'chat') {

              final convId = (req['conversation_id'] ?? '').toString();
              _cancelByConv.remove(convId);
              unawaited(_handleChat(
                  Map<String, dynamic>.from(req), webSocket));
            } else if (req is Map && req['type'] == 'cancel') {
              final convId = (req['conversation_id'] ?? '').toString();
              if (convId.isNotEmpty) {
                _cancelByConv[convId] = true;
              } else {
                // 兼容旧前端：无会话 id 时取消全部进行中的会话。
                // v1.4.1：删除 __last__ 全局毒药——旧实现把 __last__ 永久
                // 置位后，isCancelled 对所有无标志会话恒 true，导致停止
                // 一次之后该端全部后续发送都被立即取消（实测 P0）。
                for (final k in _cancelByConv.keys.toList()) {
                  _cancelByConv[k] = true;
                }
              }
              store.log('info', 'chat',
                  '收到取消请求（conversation_id=$convId）');
            } else if (req is Map && req['type'] == 'bridge_result') {
              final callId = (req['call_id'] ?? '') as String;
              _bridgeWaiters.remove(callId)?.complete({
                'output': (req['output'] ?? '').toString(),
                'success': req['success'] == true,
              });
            } else if (req is Map && req['type'] == 'ping') {
              webSocket.sink.add(jsonEncode({'type': 'pong'}));
            }
          } catch (_) {}
        },
        onDone: () {
          _clients.remove(webSocket);
          store.log('info', 'ws', '客户端断开（在线 ${_clients.length}）');
        },
        onError: (_) {
          _clients.remove(webSocket);
        },
      );
    });
  }

  // v1.4.1：只认会话自身标志。__last__ 机制已删（见上：停止一次后
  // 所有后续发送被永久取消的 P0 根因）。新请求开始时会 remove 自身标志，
  // 因此"停止 → 再发送"天然干净。
  bool _isCancelled(String convId) => _cancelByConv[convId] == true;

  /// 一轮对话：真实 LLM 代理（Key 池路由 / 搜索 / 提示词注入链 / 工具全集）
  Future<void> _handleChat(
      Map<String, dynamic> req, WebSocketChannel ws) async {
    final convId = (req['conversation_id'] ?? '') as String;
    final content = (req['content'] ?? '') as String;
    final model = (req['model'] ??
        ((store.config['agent'] ?? {})['selected_model'] ?? ''))
        as String;
    final effort = req['effort'] as String?;
    final search = (req['search'] ?? false) as bool;
    Map<String, dynamic>? persona;
    if (req['persona'] is Map) {
      persona = Map<String, dynamic>.from(req['persona'] as Map);
    }
    final attachments = (req['attachments'] as List?)
            ?.map((a) => a.toString())
            .toList() ??
        const <String>[];
    // v1.3.0：调试器等级（工具调用提权：root → su -c）
    _llm.debugLevel = (req['debug_level'] ?? 'normal') as String;
    // v1.4.0：前端环境信息（提示词变量 {{battery_level}} 等）
    if (req['env'] is Map) {
      _llm.clientEnv = Map<String, dynamic>.from(req['env'] as Map);
    }
    // v1.4.0：工作区/终端可用性（未配置时 AI 不可调用对应工具）
    _llm.workspaceBound = (req['workspace_bound'] ?? false) == true;
    _llm.terminalReady = (req['terminal_ready'] ?? false) == true;
    // v1.4.8 / v1.4.23：终端模式（termux = AI 命令仅转发前端 Termux 执行，
    // 服务端不执行、且 RUN_COMMAND 协议不回传终端输出）+ 终端回显。
    // 能力边界见 kTermuxCapabilityNote，下面在进入 termux 模式时如实标注。
    final termCfg = (req['terminal'] is Map)
        ? Map<String, dynamic>.from(req['terminal'] as Map)
        : <String, dynamic>{};
    _llm.terminalMode = (termCfg['mode'] ?? 'builtin').toString();

    // v1.4.11：所有流式事件统一注入 conversation_id——前端据此做会话
    // 隔离（生成中切到别的会话，旧会话的流式内容不再串到当前界面）。
    void emit(Map<String, dynamic> ev) {
      final out = Map<String, dynamic>.from(ev);
      if (!out.containsKey('conversation_id')) out['conversation_id'] = convId;
      try {
        ws.sink.add(jsonEncode(out));
      } catch (_) {}
    }

    _llm.terminalLogger = (cmd, output) =>
        emit({'type': 'terminal_log', 'cmd': cmd, 'output': output});

    // v1.4.23：Termux 入口如实标注能力边界（不假装服务端真正执行命令/回传输出）。
    // 用 status 事件告知前端 + 落调试日志，二者均为既有协议/日志通道，不新增端点。
    if (_llm.terminalMode == 'termux') {
      emit({'type': 'status', 'state': 'info', 'message': kTermuxCapabilityNote});
      store.log('info', 'chat', kTermuxCapabilityNote);
    }

    // 原生桥接：后端工具请求 → 下发给前端 → 等待 bridge_result。
    // v1.4.2：tool_confirm（工具执行确认弹窗）等用户操作，70s 超时；
    // 其余桥接维持 12s。
    Future<Map<String, dynamic>> bridge(
        String tool, Map<String, dynamic> args) async {
      final callId = Ids.next('br');
      final c = Completer<Map<String, dynamic>>();
      _bridgeWaiters[callId] = c;
      emit({'type': 'bridge', 'call_id': callId, 'tool': tool, 'args': args});
      final timeoutSec = tool == 'tool_confirm' ? 70 : 12;
      final result = await c.future.timeout(Duration(seconds: timeoutSec),
          onTimeout: () =>
              {'output': '桥接超时（前端未响应）', 'success': false});
      return result;
    }

    await _llm.streamChat(
      convId: convId,
      content: content,
      model: model,
      effort: effort,
      search: search,
      persona: persona,
      attachments: attachments,
      // v1.4.5：重发/重新生成——原 user 消息已在会话中，跳过落库
      //（否则会话里同一句话出现两条）
      skipUserTurn: (req['resend'] ?? false) == true,
      isCancelled: () => _isCancelled(convId),
      onEvent: emit,
      bridge: bridge,
    );
    _cancelByConv.remove(convId);
    store.log('info', 'chat', '会话 $convId 完成（model=$model）');
  }
}
