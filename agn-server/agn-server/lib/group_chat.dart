// v1.4.30 · P2 A-8 多角色群聊 / @ 交互 / 独立历史（纯逻辑层）。
// 不联网、不读写真实 data/、不引入任何新依赖；全部行为可离线完整验证。
library;

import 'dart:math' show Random;
import 'version.dart';

/// 提取 @提及：名字由 中文 / 英文字母 / 数字 / 下划线 / 连字符 组成。
/// 按原始字符串精确去重、保序（大小写敏感）；无提及返回空列表。
final RegExp _mentionPattern = RegExp(r'@([-A-Za-z0-9_\u4e00-\u9fff]+)');

List<String> parseMentions(String text) {
  final seen = <String>{};
  final result = <String>[];
  for (final match in _mentionPattern.allMatches(text)) {
    final name = match.group(1);
    if (name == null || name.isEmpty) continue;
    if (seen.add(name)) result.add(name);
  }
  return result;
}

/// 发言者调度策略。
enum TurnPolicy { roundRobin, mentionFirst, random }

class GroupMember {
  const GroupMember({required this.id, required this.name, this.persona = ''});

  final String id;
  final String name;
  final String persona;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'persona': persona,
      };
}

class GroupChatRoom {
  GroupChatRoom({
    required this.id,
    required this.members,
    this.policy = TurnPolicy.roundRobin,
  });

  final String id;
  final List<GroupMember> members;
  TurnPolicy policy;

  /// 轮转游标（累计轮转发言次数）；toJson 暴露为 cursor。
  int _cursor = 0;

  /// 每会话独立历史；每条消息含归一化后的 member_id、seq、timestamp。
  final List<Map<String, dynamic>> history = <Map<String, dynamic>>[];

  /// REST 输入里成员标识可能写作 member_id / memberId / from / speaker 等，
  /// 统一归一到 member_id，保证 historyFor 稳定过滤；原字段一律保留。
  static const List<String> _memberIdKeys = <String>[
    'member_id',
    'memberId',
    'from',
    'speaker',
    'speaker_id',
    'role',
    'author',
  ];

  /// 选下一位发言者 id：成员为空返回 null。
  /// - mentionFirst：优先匹配 lastText 中 @名字（大小写不敏感），无命中回退轮转；
  /// - roundRobin：按成员顺序轮转，跨多轮连续；
  /// - random：可注入 seed（int）保证测试可复现，无 seed 为真随机。
  String? nextSpeaker({String? lastText, int? seed}) {
    if (members.isEmpty) return null;
    return switch (policy) {
      TurnPolicy.mentionFirst => _mentionFirstPick(lastText),
      TurnPolicy.random => _randomPick(seed),
      TurnPolicy.roundRobin => _roundRobinPick(),
    };
  }

  String _mentionFirstPick(String? lastText) {
    final mentions =
        lastText == null ? const <String>[] : parseMentions(lastText);
    for (final mention in mentions) {
      final lower = mention.toLowerCase();
      for (final member in members) {
        if (member.name.toLowerCase() == lower) return member.id;
      }
    }
    return _roundRobinPick();
  }

  String _randomPick(int? seed) {
    final random = seed == null ? Random() : Random(seed);
    return members[random.nextInt(members.length)].id;
  }

  String _roundRobinPick() {
    final picked = members[_cursor % members.length];
    _cursor += 1;
    return picked.id;
  }

  /// v1.4.33 P1-9：@ 触发指定角色（与 policy 无关）。
  /// 名字或 id 大小写不敏感命中即返回该成员 id；无命中返回 null。
  /// 单独抽出，供 REST /turn 在轮转调度之前优先判定，避免只有
  /// mentionFirst 策略才响应 @（报告 §3.4「@ 触发指定角色」）。
  String? mentionedSpeaker(String? lastText) {
    final mentions =
        lastText == null ? const <String>[] : parseMentions(lastText);
    for (final mention in mentions) {
      final lower = mention.toLowerCase();
      for (final member in members) {
        if (member.name.toLowerCase() == lower ||
            member.id.toLowerCase() == lower) {
          return member.id;
        }
      }
    }
    return null;
  }

  void pushMessage(Map<String, dynamic> msg) {
    final entry = <String, dynamic>{...msg};
    var memberId = entry['member_id'];
    if (memberId == null) {
      for (final key in _memberIdKeys) {
        final value = entry[key];
        if (value != null && value.toString().isNotEmpty) {
          memberId = value.toString();
          break;
        }
      }
    }
    entry['member_id'] = memberId;
    entry['seq'] = history.length;
    entry['timestamp'] = DateTime.now().toUtc().toIso8601String();
    history.add(entry);
  }

  /// 按发言成员过滤（每成员独立历史）；过滤键为归一化后的 member_id。
  List<Map<String, dynamic>> historyFor(String memberId) =>
      history.where((m) => m['member_id'] == memberId).toList();

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'members': members.map((m) => m.toJson()).toList(),
        'policy': policy.name,
        'history': history.map((m) => Map<String, dynamic>.from(m)).toList(),
        'cursor': _cursor,
      };
}

class GroupChatRegistry {
  GroupChatRegistry();

  final Map<String, GroupChatRoom> _rooms = <String, GroupChatRoom>{};

  /// 新建房间；同 id 重复创建会覆盖（upsert）；policy 缺省为 roundRobin。
  GroupChatRoom create(String id, List<GroupMember> members,
      {TurnPolicy policy = TurnPolicy.roundRobin}) {
    final room = GroupChatRoom(id: id, members: members, policy: policy);
    _rooms[id] = room;
    return room;
  }

  bool delete(String id) => _rooms.remove(id) != null;

  GroupChatRoom? get(String id) => _rooms[id];

  /// 房间快照，按创建（插入）顺序。
  List<GroupChatRoom> list() => _rooms.values.toList();

  Map<String, dynamic> summary() => <String, dynamic>{
        'ok': true,
        'total': _rooms.length,
        'rooms': _rooms.values.map((r) => r.toJson()).toList(),
        'version': agnSoftwareVersion,
      };
}

/// v1.4.33 P1-9：按 persona + 独立 history + @ 触发构造发言生成消息。
///
/// 纯函数：不联网、不落库。system 注入角色设定与「只以本角色发言」约束；
/// 只读取该成员的独立历史（historyFor），不泄漏其它成员会话；
/// [lastText] 作为本轮用户消息置于末尾。[maxHistory] 夹到 0..50。
List<Map<String, dynamic>> buildGroupTurnMessages({
  required GroupMember speaker,
  required String lastText,
  required List<Map<String, dynamic>> independentHistory,
  List<String> mentions = const <String>[],
  int maxHistory = 12,
}) {
  final persona = speaker.persona.trim();
  final sys = <String>[
    if (persona.isNotEmpty) '【角色设定】$persona',
    '你是群聊成员「${speaker.name}」（id=${speaker.id}）。'
        '请以第一人称发言，保持角色语气；不要替其他成员说话，'
        '不要输出旁白、舞台说明或角色名前缀。',
    if (mentions.isNotEmpty) '本轮被 @ 点名发言：${mentions.join('、')}',
  ].join('\n');
  final msgs = <Map<String, dynamic>>[
    <String, dynamic>{'role': 'system', 'content': sys},
  ];
  final cap = maxHistory.clamp(0, 50).toInt();
  final start = independentHistory.length > cap
      ? independentHistory.length - cap
      : 0;
  for (var i = start; i < independentHistory.length; i++) {
    final h = independentHistory[i];
    final content = (h['content'] ?? '').toString();
    if (content.trim().isEmpty) continue;
    final role = (h['role'] ?? 'user').toString();
    msgs.add(<String, dynamic>{
      'role': role == 'assistant' ? 'assistant' : 'user',
      'content': content,
    });
  }
  if (lastText.trim().isNotEmpty) {
    msgs.add(<String, dynamic>{'role': 'user', 'content': lastText});
  }
  return msgs;
}
