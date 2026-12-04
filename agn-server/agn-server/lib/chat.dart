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
import 'llm.dart' show LlmService, kBridgeZoneKey;
import 'llm_context.dart' show LlmRequestContext, runWithLlmContext;
import 'parallel_chat.dart' show ParallelChatRegistry;
import 'store.dart';

class ChatService {
  ChatService(this.store) : _llm = LlmService(store);

  final Store store;
  final LlmService _llm;
  /// v1.4.26：暴露给 ApiAdvanced 读取工具统计 / 后台任务板（同一进程单例）。
  LlmService get llm => _llm;
  /// v1.4.30 · P2 A-4 并行对话：会话级生成任务表（并发上限 / 状态机 /
  /// 按 convId 取消 / 超时清理）。后端进程单例，经 ApiV1430 暴露 REST。
  /// 与既有 `_cancelByConv` 双保险并存，旧取消语义完全保留。
  final ParallelChatRegistry registry = ParallelChatRegistry();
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
                // v1.4.30：同步置任务表 cancelling（REST 可观测），双保险。
                registry.cancel(convId);
              } else {
                // 兼容旧前端：无会话 id 时取消全部进行中的会话。
                // v1.4.1：删除 __last__ 全局毒药——旧实现把 __last__ 永久
                // 置位后，isCancelled 对所有无标志会话恒 true，导致停止
                // 一次之后该端全部后续发送都被立即取消（实测 P0）。
                for (final k in _cancelByConv.keys.toList()) {
                  _cancelByConv[k] = true;
                }
                // v1.4.30：无 convId 的旧式「取消全部」同步到任务表。
                for (final t in registry.tasks) {
                  if (t.active) registry.cancel(t.convId);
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

  /// 一轮对话：真实 LLM 代理（Key 池路由 / 搜索 / 提示词注入链 / 工具全集）。
  ///
  /// v1.4.30 · P2 A-4 并行对话：接入会话级生成任务表 + Zone 请求级状态隔离。
  /// 多个 conversation_id 的 streamChat 可真正并行，且各自读取自己的
  /// 调试等级 / 环境快照 / 工作区绑定 / 终端状态 / 终端回显 / bridge 回调，
  /// 不再互相覆盖。旧单流路径（无 Zone 时的 legacy 字段、_cancelByConv）
  /// 逐字保留，守住 G4「别修坏」。
  Future<void> _handleChat(
      Map<String, dynamic> req, WebSocketChannel ws) async {
    final convId = (req['conversation_id'] ?? '') as String;
    final content = (req['content'] ?? '') as String;
    final model = (req['model'] ??
        ((store.config['agent'] ?? {})['selected_model'] ?? ''))
        as String;

    // v1.4.11：所有流式事件统一注入 conversation_id——前端据此做会话
    // 隔离（生成中切到别的会话，旧会话的流式内容不再串到当前界面）。
    // v1.4.30：提前定义，使「并行上限拒绝」也能通过既有 status 事件如实告知。
    void emit(Map<String, dynamic> ev) {
      final out = Map<String, dynamic>.from(ev);
      if (!out.containsKey('conversation_id')) out['conversation_id'] = convId;
      try {
        ws.sink.add(jsonEncode(out));
      } catch (_) {}
    }

    // 并发上限 / 同会话重复生成：如实拒绝，绝不伪造「已开始」。
    if (!registry.tryAcquire(convId, model: model)) {
      emit({
        'type': 'status',
        'state': 'error',
        'message':
            '并行生成已达上限（${registry.maxConcurrent}）或该会话正在生成中，请先停止当前生成或稍后再试',
      });
      store.log('warn', 'chat', '会话 $convId 被并行任务表拒绝（上限或重复）');
      return;
    }

    final effort = req['effort'] as String?;
    final search = (req['search'] ?? false) as bool;
    // v5 审计 P1-2/P1-22：闪电模式（父 agent 只做编排，活全部派给子代理）。
    final lightning = (req['lightning'] ?? false) == true;
    Map<String, dynamic>? persona;
    if (req['persona'] is Map) {
      persona = Map<String, dynamic>.from(req['persona'] as Map);
    }
    // v5 审计 P1-20：WebUI 参数页 system_prompt 下拉（选项值 = persona 名）
    // → 按名查 store.personas 注入角色卡；未命中时忽略并如实落日志
    // （不为伪注入、不静默报错，与「绝不伪造」原则一致）。
    if (persona == null && req['system_prompt'] is String) {
      final spName = (req['system_prompt'] as String).trim();
      if (spName.isNotEmpty) {
        for (final p in store.personas) {
          if ((p['name'] ?? '').toString() == spName) {
            persona = Map<String, dynamic>.from(p);
            break;
          }
        }
        if (persona == null) {
          store.log('warn', 'chat', 'WebUI system_prompt 未命中角色卡：$spName');
        }
      }
    }
    // v5 审计 P1-20：WebUI 参数页流式开关（streamToggle）——请求级覆盖
    // general.stream（null = 未传，沿用全局设置零回归）。
    final bool? streamOverride = req['stream'] is bool ? req['stream'] as bool : null;
    final attachments = (req['attachments'] as List?)
            ?.map((a) => a.toString())
            .toList() ??
        const <String>[];
    // v1.4.8 / v1.4.23：终端模式（termux = AI 命令仅转发前端 Termux 执行，
    // 服务端不执行、且 RUN_COMMAND 协议不回传终端输出）+ 终端回显。
    // 能力边界见 kTermuxCapabilityNote，下面在进入 termux 模式时如实标注。
    final termCfg = (req['terminal'] is Map)
        ? Map<String, dynamic>.from(req['terminal'] as Map)
        : <String, dynamic>{};
    final terminalMode = (termCfg['mode'] ?? 'builtin').toString();
    final debugLevel = (req['debug_level'] ?? 'normal') as String;
    final clientEnv = req['env'] is Map
        ? Map<String, dynamic>.from(req['env'] as Map)
        : <String, dynamic>{};
    final workspaceBound = (req['workspace_bound'] ?? false) == true;
    final terminalReady = (req['terminal_ready'] ?? false) == true;
    void logTerminal(String cmd, String output) =>
        emit({'type': 'terminal_log', 'cmd': cmd, 'output': output});

    // legacy 赋值全部保留：无 Zone 时的兜底，旧行为逐字不变。
    _llm.debugLevel = debugLevel;
    _llm.clientEnv = clientEnv;
    _llm.workspaceBound = workspaceBound;
    _llm.terminalReady = terminalReady;
    _llm.terminalMode = terminalMode;
    _llm.terminalLogger = logTerminal;

    // 本请求独立的状态快照：runWithLlmContext 放进 Zone，async/await 链路
    // 自动传播，llm.dart 的 6 个 getter 优先读这里，多流之间零串扰。
    // v3 审计 §7.5（第七十三批）：convId 一并放进 Zone（工具确认门的
    // 会话级 allow_always 记忆与 confirm_request 事件归属用）。
    final ctx = LlmRequestContext(
      convId: convId,
      debugLevel: debugLevel,
      clientEnv: clientEnv,
      workspaceBound: workspaceBound,
      terminalReady: terminalReady,
      terminalMode: terminalMode,
      terminalLogger: logTerminal,
    );

    // v1.4.23：Termux 入口如实标注能力边界（不假装服务端真正执行命令/回传输出）。
    if (terminalMode == 'termux') {
      emit({'type': 'status', 'state': 'info', 'message': kTermuxCapabilityNote});
      store.log('info', 'chat', kTermuxCapabilityNote);
    }

    // 原生桥接：后端工具请求 → 下发给前端 → 等待 bridge_result。
    // v1.4.2：tool_confirm（工具执行确认弹窗）等用户操作，70s 超时；
    // 其余桥接维持 12s。v1.4.31：本回调放进 Zone，避免并发串到别的 WS。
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

    registry.markRunning(convId);
    var failed = false;
    try {
      await runZoned<Future<void>>(
        () => runWithLlmContext<Future<void>>(
            ctx,
            () => _llm.streamChat(
                  convId: convId,
                  content: content,
                  model: model,
                  effort: effort,
                  search: search,
                  lightning: lightning,
                  streamOverride: streamOverride,
                  persona: persona,
                  attachments: attachments,
                  // v1.4.5：重发/重新生成——原 user 消息已在会话中，跳过落库
                  //（否则会话里同一句话出现两条）
                  skipUserTurn: (req['resend'] ?? false) == true,
                  // 双保险：既有 _cancelByConv + 任务表 cancelling 状态。
                  isCancelled: () =>
                      _isCancelled(convId) || registry.isCancelled(convId),
                  onEvent: emit,
                  bridge: bridge,
                )),
        zoneValues: <Object, Object?>{kBridgeZoneKey: bridge},
      );
    } catch (e) {
      // 不吞异常：如实通过既有 status 事件告知前端并落日志（G7）。
      failed = true;
      emit({'type': 'status', 'state': 'error', 'message': '生成异常：$e'});
      store.log('error', 'chat', '会话 $convId 异常：$e');
    } finally {
      registry.finish(convId, failed: failed);
      registry.release(convId);
      _cancelByConv.remove(convId);
    }
    store.log('info', 'chat', '会话 $convId 完成（model=$model）');
  }
}
