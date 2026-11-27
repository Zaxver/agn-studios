// v1.4.30：基于 Dart Zone 的请求级 LLM 上下文隔离。
//
// chat.dart 用 unawaited(_handleChat(...)) 允许多个 WS 消息并发，而 LlmService
// 是单例，其 debugLevel/clientEnv/workspaceBound/terminalReady/terminalMode/
// terminalLogger 是全局可变字段——并发请求之间会互相串状态。把每个请求的
// 状态快照放进 Zone 的 zoneValues：Zone 值随 async/await、Future、Timer
// 自动传播，因此 llm.dart 的读取点只需改成
//   currentLlmContext()?.workspaceBound ?? _workspaceBound
// 无需改动任何 helper 的签名；未包裹 Zone 时 currentLlmContext() 返回 null，
// `?.xxx ?? _xxx` 自动回落到私有 legacy 字段，旧行为完全保留。
library;

import 'dart:async';

/// 一次 chat 请求专属的状态快照（替代 LlmService 单例上的全局可变字段）。
class LlmRequestContext {
  const LlmRequestContext({
    this.convId = '',
    this.debugLevel = 'normal',
    this.clientEnv = const <String, dynamic>{},
    this.workspaceBound = false,
    this.terminalReady = false,
    this.terminalMode = 'builtin',
    this.terminalLogger,
  });

  /// v3 审计 §7.5（第七十三批）：本请求所属会话 id（确认门会话级
  /// allow_always 记忆与 confirm_request 事件回传用；空 = 无 Zone 旧路径）。
  final String convId;
  final String debugLevel;
  final Map<String, dynamic> clientEnv;
  final bool workspaceBound;
  final bool terminalReady;
  final String terminalMode;
  final void Function(String cmd, String output)? terminalLogger;

  /// 供日志 / REST 自检使用。terminalLogger 是函数句柄，既不可 JSON 序列化、
  /// 也属进程内回调，因此刻意不写入（契约要求）。
  Map<String, dynamic> toJson() => <String, dynamic>{
        'conv_id': convId,
        'debug_level': debugLevel,
        'client_env': clientEnv,
        'workspace_bound': workspaceBound,
        'terminal_ready': terminalReady,
        'terminal_mode': terminalMode,
      };
}

// 库私有 key：其它库无法引用，杜绝 zoneValues 的 key 冲突。
final Object _contextKey = Object();

/// 在 [body] 执行期间把 [ctx] 绑定到当前 Zone，并返回 [body] 的结果。
/// [body] 可以是同步函数，也可以是返回 Future/Stream 的异步函数——Zone 值会在
/// 整条 async/await 链路（含 Future.then / Timer 回调）中自动传播。
R runWithLlmContext<R>(LlmRequestContext ctx, R Function() body) {
  return runZoned<R>(body, zoneValues: <Object?, Object?>{_contextKey: ctx});
}

/// 读取当前 Zone 绑定的请求上下文；未用 [runWithLlmContext] 包裹时返回 null
///（旧行为 / 根 Zone 完全保留）。
LlmRequestContext? currentLlmContext() {
  final v = Zone.current[_contextKey];
  return v is LlmRequestContext ? v : null;
}
