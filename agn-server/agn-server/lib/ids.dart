/// v1.4.23：全局唯一 ID 生成（消除毫秒时间戳碰撞）。
///
/// 纯 Dart、零依赖。所有后端/前端模块共用，**由主 agent 维护，子 agent
/// 只 import 不修改**。
///
/// - [uuid]：RFC4122 v4，Random.secure，含 version/variant 位。
/// - [next]：保留原前缀 + 紧凑 32 位十六进制（无横线）。
/// - [timeOrdered]：时间戳(36 进制) + 进程内单调序号 + 随机后缀，
///   用于会话/消息这类希望保持时间顺序的 ID；同一微秒内也不会碰撞。
library;

import 'dart:math';

class Ids {
  Ids._();

  static final Random _rng = Random.secure();
  static int _seq = 0;

  static String _h(int n) => n.toRadixString(16).padLeft(2, '0');

  /// 标准 UUID v4（8-4-4-4-12）。
  static String uuid() {
    final b = List<int>.generate(16, (_) => _rng.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40; // version 4
    b[8] = (b[8] & 0x3f) | 0x80; // variant 10xx
    return '${_h(b[0])}${_h(b[1])}${_h(b[2])}${_h(b[3])}-'
        '${_h(b[4])}${_h(b[5])}-'
        '${_h(b[6])}${_h(b[7])}-'
        '${_h(b[8])}${_h(b[9])}-'
        '${_h(b[10])}${_h(b[11])}${_h(b[12])}'
        '${_h(b[13])}${_h(b[14])}${_h(b[15])}';
  }

  /// 保留前缀、去掉横线的 32 位 ID（替换 'm${ms}' / 'conv-${ms}' 等）。
  static String next(String prefix) => '$prefix${uuid().replaceAll('-', '')}';

  /// 时间有序 ID：同一微秒内多次调用序号递增，随机后缀防跨进程碰撞。
  static String timeOrdered(String prefix) {
    final t = DateTime.now().microsecondsSinceEpoch;
    _seq = (_seq + 1) & 0xffff;
    return '$prefix${t.toRadixString(36)}_'
        '${_seq.toRadixString(36)}_${uuid().substring(0, 8)}';
  }
}
