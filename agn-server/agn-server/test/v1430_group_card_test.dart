// v1.4.30 · P2 A-8 多角色群聊 / @ 交互 / 独立历史 + P2 A-9 角色卡生成
// 纯逻辑层离线回归：不联网、不读写真实 data/、不伪造 AI 生成内容。
import 'dart:convert' show jsonEncode;
import 'package:agn_server/version.dart' show agnSoftwareVersion;

import 'package:agn_server/card_generator.dart';
import 'package:agn_server/group_chat.dart';
import 'package:test/test.dart';

// ---------------- 测试辅助 ----------------

const List<GroupMember> _threeMembers = <GroupMember>[
  GroupMember(id: 'm0', name: 'Alice'),
  GroupMember(id: 'm1', name: 'Bob'),
  GroupMember(id: 'm2', name: '小明'),
];

GroupChatRoom _room({TurnPolicy policy = TurnPolicy.roundRobin}) =>
    GroupChatRoom(id: 'r1', members: _threeMembers, policy: policy);

GroupChatRoom _emptyRoom(TurnPolicy policy) =>
    GroupChatRoom(id: 'empty', members: const <GroupMember>[], policy: policy);

List<GroupMember> _members(int n) => List<GroupMember>.generate(
      n, (i) => GroupMember(id: 'm$i', name: 'N$i'));

Map<String, dynamic> _validCard() => <String, dynamic>{
      'name': '艾莉丝',
      'description': '一位来自北境的旅法师',
      'persona': '冷静、好奇、略带讽刺',
      'first_message': '你终于来了，我等了很久。',
      'tags': <String>['奇幻', '法师'],
      'scenario': '雪夜的驿站',
      'example_dialogue': '用户: 你好\n角色: 嗯，坐吧。',
    };

bool _hasText(dynamic items, String sub) =>
    items is List && items.any((e) => e.toString().contains(sub));

void main() {
  // ==================== parseMentions：@ 解析 ====================
  group('parseMentions @ 解析', () {
    test('中文名字', () {
      expect(parseMentions('@小明 你好 @小红'), equals(<String>['小明', '小红']));
    });

    test('英文 / 数字 / 下划线 / 连字符', () {
      expect(
        parseMentions('@Alice @bot_2 @my-bot @007'),
        equals(<String>['Alice', 'bot_2', 'my-bot', '007']),
      );
    });

    test('去重保序', () {
      expect(parseMentions('@a @b @a @c @b'), equals(<String>['a', 'b', 'c']));
    });

    test('无提及 → 空列表', () {
      expect(parseMentions('hello world 你好'), isEmpty);
    });

    test('空字符串 → 空列表', () {
      expect(parseMentions(''), isEmpty);
    });

    test('单独 / 结尾 @ 不匹配', () {
      expect(parseMentions('@ hi @'), isEmpty);
    });

    test('相邻符号（@@ / 逗号 / 感叹号 / 括号）', () {
      expect(
        parseMentions('@@alice, @bob! (@carol)'),
        equals(<String>['alice', 'bob', 'carol']),
      );
    });

    test('中英混排与前后边界', () {
      expect(
        parseMentions('前缀@小明_2 中间@a-b 尾@z'),
        equals(<String>['小明_2', 'a-b', 'z']),
      );
    });

    test('去重按原始字符串精确匹配（大小写敏感）', () {
      expect(parseMentions('@Alice @alice'), equals(<String>['Alice', 'alice']));
    });

    test('连字符可作名字组成字符（含开头/结尾）', () {
      expect(parseMentions('@-x @y-'), equals(<String>['-x', 'y-']));
    });
  });

  // ==================== nextSpeaker：三种调度策略 ====================
  group('nextSpeaker 三种调度策略', () {
    test('roundRobin 空成员返回 null', () {
      expect(_emptyRoom(TurnPolicy.roundRobin).nextSpeaker(), isNull);
    });

    test('mentionFirst 空成员返回 null', () {
      expect(
        _emptyRoom(TurnPolicy.mentionFirst).nextSpeaker(lastText: '@Alice'),
        isNull,
      );
    });

    test('random 空成员返回 null', () {
      expect(_emptyRoom(TurnPolicy.random).nextSpeaker(seed: 1), isNull);
    });

    test('roundRobin 轮转跨多轮', () {
      final r = _room();
      final seq = List<String?>.generate(7, (_) => r.nextSpeaker());
      expect(seq,
          equals(<String>['m0', 'm1', 'm2', 'm0', 'm1', 'm2', 'm0']));
    });

    test('roundRobin cursor 随轮转递增', () {
      final r = _room();
      r.nextSpeaker();
      r.nextSpeaker();
      r.nextSpeaker();
      expect(r.toJson()['cursor'], 3);
    });

    test('roundRobin 单成员恒定', () {
      final r = GroupChatRoom(id: 's', members: _members(1));
      expect(List<String?>.generate(3, (_) => r.nextSpeaker()),
          equals(<String>['m0', 'm0', 'm0']));
    });

    test('mentionFirst 命中（大小写不敏感）', () {
      expect(_room(policy: TurnPolicy.mentionFirst)
          .nextSpeaker(lastText: '@aLiCe 请回答'), 'm0');
    });

    test('mentionFirst 命中中文名字', () {
      expect(_room(policy: TurnPolicy.mentionFirst)
          .nextSpeaker(lastText: '轮到 @小明 说说'), 'm2');
    });

    test('mentionFirst 首个 mention 不匹配、第二个匹配', () {
      expect(_room(policy: TurnPolicy.mentionFirst)
          .nextSpeaker(lastText: '@nobody 然后 @BOB'), 'm1');
    });

    test('mentionFirst 无 lastText → 回退轮转', () {
      final r = _room(policy: TurnPolicy.mentionFirst);
      expect(r.nextSpeaker(), 'm0');
      expect(r.nextSpeaker(), 'm1');
    });

    test('mentionFirst 有 mention 但无匹配成员 → 回退轮转', () {
      final r = _room(policy: TurnPolicy.mentionFirst);
      expect(r.nextSpeaker(lastText: '@nobody 请讲'), 'm0');
      expect(r.nextSpeaker(lastText: '@ghost'), 'm1');
    });

    test('random 相同 seed 可复现（同实例 / 跨实例）', () {
      final r = _room(policy: TurnPolicy.random);
      final first = r.nextSpeaker(seed: 42);
      expect(r.nextSpeaker(seed: 42), first);
      expect(_room(policy: TurnPolicy.random).nextSpeaker(seed: 42), first);
    });

    test('random seed 结果落在成员集合内', () {
      expect(<String>['m0', 'm1', 'm2'],
          contains(_room(policy: TurnPolicy.random).nextSpeaker(seed: 7)));
    });

    test('random 无 seed 结果落在成员集合内', () {
      expect(<String>['m0', 'm1', 'm2'],
          contains(_room(policy: TurnPolicy.random).nextSpeaker()));
    });

    test('random 命中不推进轮转游标', () {
      final r = _room(policy: TurnPolicy.random);
      r.nextSpeaker(seed: 5);
      expect(r.toJson()['cursor'], 0);
    });

    test('policy 可在运行时修改并生效', () {
      final r = _room();
      expect(r.nextSpeaker(), 'm0');
      r.policy = TurnPolicy.random;
      expect(r.toJson()['policy'], 'random');
      expect(<String>['m0', 'm1', 'm2'], contains(r.nextSpeaker(seed: 3)));
    });
  });

  // ==================== pushMessage / historyFor：独立历史 ====================
  group('pushMessage / historyFor 独立历史', () {
    test('pushMessage 补 seq 与 timestamp', () {
      final r = _room();
      r.pushMessage(<String, dynamic>{'member_id': 'm0', 'text': 'hi'});
      expect(r.history[0]['seq'], 0);
      expect(r.history[0]['timestamp'], isA<String>());
    });

    test('pushMessage seq 递增', () {
      final r = _room();
      for (var i = 0; i < 3; i++) {
        r.pushMessage(<String, dynamic>{'member_id': 'm0', 'text': '$i'});
      }
      expect(r.history.map((m) => m['seq']).toList(), equals(<int>[0, 1, 2]));
    });

    test('pushMessage 归一成员别名（from）到 member_id', () {
      final r = _room();
      r.pushMessage(<String, dynamic>{'from': 'm1', 'text': 'yo'});
      expect(r.history[0]['member_id'], 'm1');
      expect(r.historyFor('m1'), hasLength(1));
    });

    test('pushMessage 不修改传入的 msg 对象', () {
      final r = _room();
      final msg = <String, dynamic>{'member_id': 'm0', 'text': 'hi'};
      r.pushMessage(msg);
      expect(msg.containsKey('seq'), isFalse);
      expect(msg.containsKey('timestamp'), isFalse);
    });

    test('historyFor 按成员过滤', () {
      final r = _room();
      r.pushMessage(<String, dynamic>{'member_id': 'm0', 'text': 'a'});
      r.pushMessage(<String, dynamic>{'member_id': 'm1', 'text': 'b'});
      r.pushMessage(<String, dynamic>{'member_id': 'm0', 'text': 'c'});
      expect(r.historyFor('m0'), hasLength(2));
      expect(r.historyFor('m1'), hasLength(1));
    });

    test('两个成员历史彼此独立不重叠', () {
      final r = _room();
      r.pushMessage(<String, dynamic>{'member_id': 'm0', 'text': 'A1'});
      r.pushMessage(<String, dynamic>{'member_id': 'm1', 'text': 'B1'});
      r.pushMessage(<String, dynamic>{'member_id': 'm0', 'text': 'A2'});
      expect(r.historyFor('m0').map((m) => m['text']).toList(),
          equals(<String>['A1', 'A2']));
      expect(r.historyFor('m1').map((m) => m['text']).toList(),
          equals(<String>['B1']));
    });

    test('historyFor 未知成员返回空', () {
      final r = _room();
      r.pushMessage(<String, dynamic>{'member_id': 'm0', 'text': 'a'});
      expect(r.historyFor('nobody'), isEmpty);
    });

    test('historyFor 保序', () {
      final r = _room();
      for (var i = 0; i < 4; i++) {
        r.pushMessage(<String, dynamic>{'member_id': 'm0', 'text': '$i'});
      }
      expect(r.historyFor('m0').map((m) => m['seq']).toList(),
          equals(<int>[0, 1, 2, 3]));
    });

    test('toJson 含 id/members/policy/history/cursor', () {
      final r = _room(policy: TurnPolicy.mentionFirst);
      r.pushMessage(<String, dynamic>{'member_id': 'm0', 'text': 'a'});
      r.nextSpeaker(lastText: '@Bob');
      final j = r.toJson();
      expect(j['id'], 'r1');
      expect(j['members'], hasLength(3));
      expect(j['policy'], 'mentionFirst');
      expect(j['history'], hasLength(1));
      expect(j['cursor'], 0);
    });

    test('toJson history 是快照（后续 push 不影响旧结果）', () {
      final r = _room();
      r.pushMessage(<String, dynamic>{'member_id': 'm0', 'text': 'a'});
      final snap = r.toJson();
      r.pushMessage(<String, dynamic>{'member_id': 'm0', 'text': 'b'});
      expect(snap['history'] as List, hasLength(1));
      expect(r.toJson()['history'] as List, hasLength(2));
    });
  });

  // ==================== GroupChatRegistry：CRUD ====================
  group('GroupChatRegistry CRUD', () {
    test('create + get', () {
      final reg = GroupChatRegistry();
      final r = reg.create('r1', _threeMembers);
      expect(reg.get('r1'), same(r));
      expect(reg.get('r1')!.id, 'r1');
    });

    test('create 默认 policy=roundRobin / 可指定', () {
      final reg = GroupChatRegistry();
      reg.create('a', _threeMembers);
      reg.create('b', _threeMembers, policy: TurnPolicy.random);
      expect(reg.get('a')!.policy, TurnPolicy.roundRobin);
      expect(reg.get('b')!.policy, TurnPolicy.random);
      expect(reg.get('b')!.toJson()['policy'], 'random');
    });

    test('get 未知返回 null', () {
      expect(GroupChatRegistry().get('nope'), isNull);
    });

    test('list 顺序与长度（按创建顺序）', () {
      final reg = GroupChatRegistry();
      reg.create('x', _members(1));
      reg.create('y', _members(1));
      reg.create('z', _members(1));
      expect(reg.list().map((r) => r.id).toList(),
          equals(<String>['x', 'y', 'z']));
    });

    test('delete 存在 / 不存在返回 bool', () {
      final reg = GroupChatRegistry();
      reg.create('r1', _members(1));
      expect(reg.delete('r1'), isTrue);
      expect(reg.get('r1'), isNull);
      expect(reg.delete('r1'), isFalse);
    });

    test('summary 结构含 ok/total/rooms/version', () {
      final reg = GroupChatRegistry();
      reg.create('a', _members(1));
      reg.create('b', _members(1));
      final s = reg.summary();
      expect(s['ok'], isTrue);
      expect(s['total'], 2);
      expect(s['version'], agnSoftwareVersion);
      expect(s['rooms'], isA<List>());
      expect(s['rooms'] as List, hasLength(2));
    });

    test('summary rooms 为 toJson 列表', () {
      final reg = GroupChatRegistry();
      reg.create('a', _members(1));
      final rooms = reg.summary()['rooms'] as List;
      expect((rooms.first as Map)['id'], 'a');
    });

    test('create 同 id 覆盖（upsert）', () {
      final reg = GroupChatRegistry();
      reg.create('r1', _members(1));
      reg.create('r1', _members(3));
      expect(reg.get('r1')!.members, hasLength(3));
      expect(reg.summary()['total'], 1);
    });

    test('list 是快照（后续 create 不影响旧结果）', () {
      final reg = GroupChatRegistry();
      reg.create('a', _members(1));
      final snap = reg.list();
      reg.create('b', _members(1));
      expect(snap, hasLength(1));
      expect(reg.list(), hasLength(2));
    });
  });

  // ==================== buildCardGenPrompt：prompt 结构 ====================
  group('buildCardGenPrompt 结构', () {
    test('返回四键 system/user/schema/version', () {
      final p = buildCardGenPrompt('一只会写诗的猫');
      expect(p.keys.toSet(),
          equals(<String>{'system', 'user', 'schema', 'version'}));
      expect(p['version'], agnSoftwareVersion);
      expect(p['system'], isA<String>());
      expect(p['user'], isA<String>());
      expect(p['schema'], isA<Map>());
    });

    test('user 内含 userIdea', () {
      expect(buildCardGenPrompt('一只会写诗的猫')['user'] as String,
          contains('一只会写诗的猫'));
    });

    test('system 含必填字段说明', () {
      final s = buildCardGenPrompt('x')['system'] as String;
      expect(s, contains('name'));
      expect(s, contains('first_message'));
    });

    test('schema.required 为四个必填字段', () {
      final p = buildCardGenPrompt('x');
      final schema = p['schema'] as Map<String, dynamic>;
      expect(schema['type'], 'object');
      expect(
        schema['required'],
        equals(<String>['name', 'description', 'persona', 'first_message']),
      );
    });

    test('lang=en 切换英文提示', () {
      final zh = buildCardGenPrompt('idea');
      final en = buildCardGenPrompt('idea', lang: 'en');
      expect(en['system'] as String, contains('You are'));
      expect(zh['system'] as String, isNot(contains('You are')));
      expect(en['user'] as String, contains('Generate a character card'));
      expect(en['version'], agnSoftwareVersion);
    });

    test('空 idea 不报错', () {
      final p = buildCardGenPrompt('');
      expect(p['version'], agnSoftwareVersion);
      expect(p['user'], isA<String>());
    });

    test('schema 每次返回独立实例', () {
      final a = buildCardGenPrompt('x');
      final b = buildCardGenPrompt('x');
      (a['schema'] as Map<String, dynamic>)['type'] = 'mutated';
      expect((b['schema'] as Map<String, dynamic>)['type'], 'object');
    });
  });

  // ==================== parseCardDraft：解析 ====================
  group('parseCardDraft 解析', () {
    test('纯合法 JSON 对象', () {
      final r = parseCardDraft(jsonEncode(_validCard()));
      expect(r['ok'], isTrue);
      expect((r['card'] as Map<String, dynamic>)['name'], '艾莉丝');
      expect(r['warnings'] as List, isEmpty);
    });

    test('```json 代码围栏', () {
      final raw = '```json\n${jsonEncode(_validCard())}\n```';
      final r = parseCardDraft(raw);
      expect(r['ok'], isTrue);
      expect(_hasText(r['warnings'], '围栏'), isTrue);
    });

    test('裸 ``` 围栏', () {
      final raw = '```\n${jsonEncode(_validCard())}\n```';
      expect(parseCardDraft(raw)['ok'], isTrue);
    });

    test('前后空白不产生说明文字告警', () {
      final raw = '\n \t${jsonEncode(_validCard())}  \n';
      final r = parseCardDraft(raw);
      expect(r['ok'], isTrue);
      expect(r['warnings'] as List, isEmpty);
    });

    test('夹杂说明文字（前后）→ 提取并对齐告警', () {
      final raw = '好的，这是角色卡：\n${jsonEncode(_validCard())}\n希望喜欢';
      final r = parseCardDraft(raw);
      expect(r['ok'], isTrue);
      expect((r['card'] as Map<String, dynamic>)['name'], '艾莉丝');
      expect(_hasText(r['warnings'], '说明文字'), isTrue);
    });

    test('嵌套对象 / 字符串内花括号与转义引号', () {
      final card = _validCard();
      card['persona'] = '他说 {你好} 然后 "离开"，又写了 {"x": 1}';
      card['example_dialogue'] = '用户: 第一行\n角色: 第二行 "引用"';
      final r = parseCardDraft(jsonEncode(card));
      expect(r['ok'], isTrue);
      expect((r['card'] as Map<String, dynamic>)['persona'], card['persona']);
      expect((r['card'] as Map<String, dynamic>)['example_dialogue'],
          card['example_dialogue']);
    });

    test('多个对象取首个', () {
      final r = parseCardDraft('{"name":"第一"} 和 {"name":"第二"}');
      expect(r['ok'], isTrue);
      expect((r['card'] as Map<String, dynamic>)['name'], '第一');
    });

    test('首个非法对象后接合法对象 → 跳过并取合法者', () {
      final r = parseCardDraft('坏 {x:1} 然后 {"name":"ok"}');
      expect(r['ok'], isTrue);
      expect((r['card'] as Map<String, dynamic>)['name'], 'ok');
    });

    test('非法 JSON → ok:false + error', () {
      final r = parseCardDraft('{name: x}');
      expect(r['ok'], isFalse);
      expect(r['error'], isA<String>());
    });

    test('空输入 / 纯空白 → ok:false', () {
      expect(parseCardDraft('')['ok'], isFalse);
      expect(parseCardDraft('   \n  ')['ok'], isFalse);
    });

    test('无 JSON 的纯文字 → ok:false', () {
      expect(parseCardDraft('这是一段说明，里面没有任何对象')['ok'], isFalse);
    });

    test('成功返回结构：card 为 Map、warnings 为 List', () {
      final r = parseCardDraft(jsonEncode(_validCard()));
      expect(r['card'], isA<Map<String, dynamic>>());
      expect(r['warnings'], isA<List>());
    });

    test('未知键 → warnings 提示且原样保留', () {
      final card = _validCard()..['foo'] = 'bar';
      final r = parseCardDraft(jsonEncode(card));
      expect(r['ok'], isTrue);
      expect((r['card'] as Map<String, dynamic>)['foo'], 'bar');
      expect(_hasText(r['warnings'], '未知字段'), isTrue);
    });

    test('空对象 {} 解析成功（校验交由 validateCard）', () {
      final r = parseCardDraft('{}');
      expect(r['ok'], isTrue);
      expect((r['card'] as Map), isEmpty);
    });
  });

  // ==================== validateCard：校验 ====================
  group('validateCard 校验', () {
    test('合法完整卡片 → ok:true', () {
      final r = validateCard(_validCard());
      expect(r['ok'], isTrue);
      expect(r['errors'] as List, isEmpty);
      expect((r['normalized'] as Map<String, dynamic>)['name'], '艾莉丝');
    });

    test('缺 name → ok:false', () {
      final card = _validCard()..remove('name');
      final r = validateCard(card);
      expect(r['ok'], isFalse);
      expect(_hasText(r['errors'], 'name'), isTrue);
    });

    test('必填字段为空串 / 纯空白 → ok:false（trim 后判空）', () {
      final a = _validCard()..['persona'] = '';
      final b = _validCard()..['first_message'] = '   \n ';
      expect(validateCard(a)['ok'], isFalse);
      expect(validateCard(b)['ok'], isFalse);
    });

    test('必填字段类型错误（非字符串）→ ok:false', () {
      final card = _validCard()..['name'] = 123;
      expect(validateCard(card)['ok'], isFalse);
    });

    test('字段 >8000 字符 → 报错', () {
      final card = _validCard()..['persona'] = 'x' * 8001;
      final r = validateCard(card);
      expect(r['ok'], isFalse);
      expect(_hasText(r['errors'], '8000'), isTrue);
    });

    test('字段恰好 8000 字符 → 不报错（边界）', () {
      final card = _validCard()..['persona'] = 'x' * 8000;
      expect(validateCard(card)['ok'], isTrue);
    });

    test('tags 非列表 → ok:false', () {
      final card = _validCard()..['tags'] = 'a,b';
      final r = validateCard(card);
      expect(r['ok'], isFalse);
      expect(_hasText(r['errors'], 'tags'), isTrue);
    });

    test('tags 含非字符串元素 → ok:false', () {
      final card = _validCard()
        ..['tags'] = <dynamic>['a', 3];
      expect(validateCard(card)['ok'], isFalse);
    });

    test('可选字符串字段类型错误 → ok:false', () {
      final card = _validCard()..['scenario'] = 42;
      expect(validateCard(card)['ok'], isFalse);
    });

    test('未知键保留并列入 warnings（不伪造）', () {
      final card = _validCard()..['custom_field'] = 'keep-me';
      final r = validateCard(card);
      expect(r['ok'], isTrue);
      expect((r['normalized'] as Map<String, dynamic>)['custom_field'],
          'keep-me');
      expect(_hasText(r['warnings'], '未知字段'), isTrue);
    });

    test('normalized 对字符串字段做 trim', () {
      final card = _validCard()..['name'] = '  艾莉丝  ';
      final r = validateCard(card);
      expect((r['normalized'] as Map<String, dynamic>)['name'], '艾莉丝');
    });

    test('返回结构含 ok/errors/normalized/warnings', () {
      final r = validateCard(_validCard());
      expect(r.keys.toSet(),
          equals(<String>{'ok', 'errors', 'normalized', 'warnings'}));
      expect(r['errors'], isA<List>());
      expect(r['warnings'], isA<List>());
      expect(r['normalized'], isA<Map<String, dynamic>>());
    });

    test('空 Map → 四个必填错误累计', () {
      final r = validateCard(<String, dynamic>{});
      expect(r['ok'], isFalse);
      expect(r['errors'] as List, hasLength(4));
    });
  });

  // ==================== round-trip / 空输入 / 类型错误 ====================
  group('parse→validate round-trip / 空输入 / 类型错误', () {
    test('合法卡片 round-trip：parse → validate 全绿', () {
      final card = _validCard();
      final parsed = parseCardDraft(jsonEncode(card));
      expect(parsed['ok'], isTrue);
      final validated = validateCard(parsed['card'] as Map<String, dynamic>);
      expect(validated['ok'], isTrue);
      final norm = validated['normalized'] as Map<String, dynamic>;
      expect(norm['name'], card['name']);
      expect(norm['description'], card['description']);
      expect(norm['persona'], card['persona']);
      expect(norm['first_message'], card['first_message']);
    });

    test('含未知键 round-trip：parse / validate 均列 warning', () {
      final card = _validCard()..['ext'] = <String, dynamic>{'k': 'v'};
      final parsed = parseCardDraft(jsonEncode(card));
      expect(_hasText(parsed['warnings'], '未知字段'), isTrue);
      final validated = validateCard(parsed['card'] as Map<String, dynamic>);
      expect(validated['ok'], isTrue);
      expect(_hasText(validated['warnings'], '未知字段'), isTrue);
      expect((validated['normalized'] as Map<String, dynamic>)['ext'],
          isA<Map>());
    });

    test('parse("{}") 成功但 validate 失败（职责分离）', () {
      final parsed = parseCardDraft('{}');
      expect(parsed['ok'], isTrue);
      expect(validateCard(parsed['card'] as Map<String, dynamic>)['ok'], isFalse);
    });

    test('围栏 + 夹杂文字 round-trip 仍可校验通过', () {
      final raw = '说明：\n```json\n${jsonEncode(_validCard())}\n```\n以上';
      final parsed = parseCardDraft(raw);
      expect(parsed['ok'], isTrue);
      expect(validateCard(parsed['card'] as Map<String, dynamic>)['ok'], isTrue);
    });

    test('必填字段为 null（类型错误）→ ok:false', () {
      final card = _validCard()..['first_message'] = null;
      expect(validateCard(card)['ok'], isFalse);
    });

    test('非法 JSON 不误判为成功', () {
      final r = parseCardDraft('{ 残缺');
      expect(r['ok'], isFalse);
      expect(r.containsKey('card'), isFalse);
    });
  });
}
