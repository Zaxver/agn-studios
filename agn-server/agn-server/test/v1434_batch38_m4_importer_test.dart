// v1.4.34 · 审计 M4：三方迁移导入器（第三十八批）。
//
// 纯 Dart（package:test，非 flutter_test）。
//
// 纯函数层（lib/migration_importer.dart）：
//  T1) Chatbox happy path：sessions[] → {title, messages}，role 归一化；
//  T2) CherryStudio 双字段：chats / conversations 均可解析，title/name 皆可作标题；
//  T3) DeepSeek 两表分组：chat_sessions + chat_messages 按 session_id 分组还原会话；
//  T4) 非法结构抛 FormatException 且消息写明原因（缺数组/缺字段/类型错误）；
//  T5) 字符串 data + detectFormat 自动识别（三种格式 + 无法识别）。
//
// REST 集成层（api_v1428.dart POST /api/import/sessions，Router.call 直调）：
//  I1) Chatbox 数据真实落库：会话+消息全部写进 Store，响应计数正确；
//  I2) FailingStore（第 2 条会话抛错）→ 部分成功，errors 含 index/title/reason，
//      成功会话已落库保留（不静默回滚）；
//  I3) 入参校验：缺 format / 非法 data / 非法 JSON 字符串 → 400。
import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart';
import 'package:test/test.dart';
import 'package:agn_server/api_v1428.dart';
import 'package:agn_server/store.dart';
import 'package:agn_server/migration_importer.dart';

void main() {
  // ================= 纯函数层 =================
  test('T1 Chatbox happy path', () {
    final r = parseChatbox(<dynamic, dynamic>{
      'sessions': <dynamic>[
        <dynamic, dynamic>{
          'id': 's1',
          'topic': 'Kotlin 协程',
          'messages': <dynamic>[
            <dynamic, dynamic>{'role': 'user', 'content': '什么是挂起函数？'},
            <dynamic, dynamic>{'role': 'assistant', 'content': '挂起函数…'},
          ],
        },
        <dynamic, dynamic>{
          'id': 's2',
          'topic': 'Rust 所有权',
          'messages': <dynamic>[
            <dynamic, dynamic>{'role': 'USER', 'content': 'move 语义？'}, // 大写归一
          ],
        },
      ],
    });
    expect(r, hasLength(2));
    expect(r[0]['title'], 'Kotlin 协程');
    final m0 = r[0]['messages'] as List;
    expect(m0, hasLength(2));
    expect((m0[0] as Map)['role'], 'user');
    expect((m0[0] as Map)['content'], '什么是挂起函数？');
    expect((m0[1] as Map)['role'], 'assistant');
    expect((r[1]['messages'] as List)[0] as Map, containsPair('role', 'user'));
  });

  test('T2 CherryStudio 双字段（chats / conversations）+ title/name', () {
    final viaChats = parseCherryStudio(<dynamic, dynamic>{
      'chats': <dynamic>[
        <dynamic, dynamic>{
          'id': 'c1',
          'title': '标题字段',
          'messages': <dynamic>[
            <dynamic, dynamic>{'role': 'user', 'content': '你好'},
          ],
        },
      ],
    });
    expect(viaChats, hasLength(1));
    expect(viaChats[0]['title'], '标题字段');

    final viaConvs = parseCherryStudio(<dynamic, dynamic>{
      'conversations': <dynamic>[
        <dynamic, dynamic>{
          'id': 'c2',
          'name': 'name 字段',
          'messages': <dynamic>[
            <dynamic, dynamic>{'role': 'user', 'content': '你好'},
            <dynamic, dynamic>{'role': 'assistant', 'content': '在'},
          ],
        },
      ],
    });
    expect(viaConvs, hasLength(1));
    expect(viaConvs[0]['title'], 'name 字段');
    expect(viaConvs[0]['messages'] as List, hasLength(2));
  });

  test('T3 DeepSeek 两表按 session_id 分组', () {
    final r = parseDeepSeek(<dynamic, dynamic>{
      'chat_sessions': <dynamic>[
        <dynamic, dynamic>{'id': 'a', 'title': '会话A'},
        <dynamic, dynamic>{'id': 'b', 'title': '会话B'},
      ],
      'chat_messages': <dynamic>[
        <dynamic, dynamic>{'session_id': 'a', 'role': 'user', 'content': 'A1'},
        <dynamic, dynamic>{'session_id': 'b', 'role': 'user', 'content': 'B1'},
        <dynamic, dynamic>{'session_id': 'a', 'role': 'assistant', 'content': 'A2'},
      ],
    });
    expect(r, hasLength(2));
    expect(r[0]['title'], '会话A');
    expect(r[0]['messages'] as List, hasLength(2)); // a: A1 + A2（乱序消息归组）
    expect((r[0]['messages'] as List).map((m) => (m as Map)['content']),
        containsAllInOrder(<String>['A1', 'A2']));
    expect(r[1]['title'], '会话B');
    expect(r[1]['messages'] as List, hasLength(1));
  });

  test('T4 非法结构抛 FormatException 且写明原因', () {
    // 4a 缺 sessions 数组
    expect(
      () => parseChatbox(<dynamic, dynamic>{'foo': <dynamic>[]}),
      throwsA(isA<FormatException>()
          .having((e) => e.message, 'msg', contains('sessions'))),
    );
    // 4b detectFormat 识别失败
    expect(
      () => detectFormat(<dynamic, dynamic>{'foo': 1}),
      throwsA(isA<FormatException>()
          .having((e) => e.message, 'msg', contains('无法识别'))),
    );
    // 4c 消息缺 role
    expect(
      () => parseChatbox(<dynamic, dynamic>{
        'sessions': <dynamic>[
          <dynamic, dynamic>{
            'topic': 't',
            'messages': <dynamic>[
              <dynamic, dynamic>{'content': '只有内容没角色'},
            ],
          },
        ],
      }),
      throwsA(isA<FormatException>()
          .having((e) => e.message, 'msg', allOf(contains('role'), contains('0')))),
    );
    // 4d 消息 content 非字符串
    expect(
      () => parseCherryStudio(<dynamic, dynamic>{
        'chats': <dynamic>[
          <dynamic, dynamic>{
            'title': 't',
            'messages': <dynamic>[
              <dynamic, dynamic>{'role': 'user', 'content': 42},
            ],
          },
        ],
      }),
      throwsA(isA<FormatException>()
          .having((e) => e.message, 'msg', allOf(contains('content'), contains('字符串')))),
    );
    // 4e DeepSeek 消息缺 session_id
    expect(
      () => parseDeepSeek(<dynamic, dynamic>{
        'chat_sessions': <dynamic>[
          <dynamic, dynamic>{'id': 'a', 'title': 'A'},
        ],
        'chat_messages': <dynamic>[
          <dynamic, dynamic>{'role': 'user', 'content': '无归属'},
        ],
      }),
      throwsA(isA<FormatException>()
          .having((e) => e.message, 'msg', contains('session_id'))),
    );
  });

  test('T5 detectFormat 自动识别 + parseSessions auto 分发', () {
    // chatbox：sessions
    expect(
        detectFormat(<dynamic, dynamic>{'sessions': <dynamic>[]}), 'chatbox');
    // cherry_studio：chats / conversations
    expect(detectFormat(<dynamic, dynamic>{'chats': <dynamic>[]}),
        'cherry_studio');
    expect(detectFormat(<dynamic, dynamic>{'conversations': <dynamic>[]}),
        'cherry_studio');
    // deepseek：chat_sessions
    expect(detectFormat(<dynamic, dynamic>{'chat_sessions': <dynamic>[]}),
        'deepseek');
    // parseSessions('auto') 分发正确
    final auto = parseSessions('auto', <dynamic, dynamic>{
      'sessions': <dynamic>[
        <dynamic, dynamic>{
          'topic': 'a',
          'messages': <dynamic>[
            <dynamic, dynamic>{'role': 'user', 'content': 'x'},
          ],
        },
      ],
    });
    expect(auto, hasLength(1));
    expect(auto[0]['title'], 'a');
  });

  // ================= REST 集成层 =================
  Store seedStore() {
    final dir = Directory.systemTemp.createTempSync('agn-m4-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = Store(dir.path)..seed();
    return s;
  }

  Future<Map<String, dynamic>> callImport(
    Store store,
    String format,
    dynamic data,
  ) async {
    final router = Router();
    ApiV1428(store).register(router);
    final resp = await router.call(shelf.Request(
      'POST',
      Uri.parse('http://localhost/api/import/sessions'),
      body: jsonEncode(<String, dynamic>{'format': format, 'data': data}),
    ));
    expect(resp.statusCode, 200);
    return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
  }

  test('I1 Chatbox REST 导入真实落库', () async {
    final s = seedStore();
    final r = await callImport(
      s,
      'chatbox',
      <dynamic, dynamic>{
        'sessions': <dynamic>[
          <dynamic, dynamic>{
            'id': 's1',
            'topic': 'Dart 异步',
            'messages': <dynamic>[
              <dynamic, dynamic>{'role': 'user', 'content': 'Future 与 Stream 区别？'},
              <dynamic, dynamic>{'role': 'assistant', 'content': '一个是单值一个是序列'},
            ],
          },
          <dynamic, dynamic>{
            'id': 's2',
            'topic': '',
            'messages': <dynamic>[
              <dynamic, dynamic>{'role': 'user', 'content': '空标题测试'},
            ],
          },
        ],
      },
    );
    expect(r['ok'], isTrue);
    expect(r['imported'], 2);
    expect(r['skipped'], 0);
    expect(r['errors'], isEmpty);
    // 真实落库读回验证
    expect(s.conversations, hasLength(2));
    final conv = s.conversations.firstWhere((c) => c['title'] == 'Dart 异步');
    final msgs = conv['messages'] as List;
    expect(msgs, hasLength(2));
    expect((msgs[0] as Map)['role'], 'user');
    expect((msgs[0] as Map)['content'], 'Future 与 Stream 区别？');
    expect((msgs[0] as Map)['id'].toString(), startsWith('m'));
    expect((msgs[0] as Map)['timestamp'], isNotNull);
    // 空标题 → 解析层兜底「导入会话 N」（msg 顺序编号，空列表时才用「新会话」兜底）
    final conv2 = s.conversations.firstWhere(
        (c) => (c['title'] as String).startsWith('导入会话'));
    expect(conv2['messages'] as List, hasLength(1));
  });

  test('I2 FailingStore 错误收集不中断 + 成功会话保留', () async {
    final dir = Directory.systemTemp.createTempSync('agn-m4-fail-');
    addTearDown(() => dir.deleteSync(recursive: true));
    // 第 2 条会话建库时抛错（createConversation 抛 → catch → errors）
    final s = _FailingStore(dir.path, failAt: 2)..seed();
    final r = await callImport(
      s,
      'chatbox',
      <dynamic, dynamic>{
        'sessions': <dynamic>[
          <dynamic, dynamic>{
            'topic': '第1条（成功）',
            'messages': <dynamic>[
              <dynamic, dynamic>{'role': 'user', 'content': 'ok'},
            ],
          },
          <dynamic, dynamic>{
            'topic': '第2条（失败）',
            'messages': <dynamic>[
              <dynamic, dynamic>{'role': 'user', 'content': 'x'},
            ],
          },
          <dynamic, dynamic>{
            'topic': '第3条（成功）',
            'messages': <dynamic>[
              <dynamic, dynamic>{'role': 'user', 'content': 'ok3'},
            ],
          },
        ],
      },
    );
    // 部分成功如实上报
    expect(r['ok'], isFalse); // 有错误
    expect(r['imported'], 2);
    expect(r['skipped'], 1);
    expect(r['errors'], hasLength(1));
    final err = (r['errors'] as List).first as Map<String, dynamic>;
    expect(err['index'], 1);
    expect(err['title'], '第2条（失败）');
    expect(err['reason'].toString(), contains('boom'));
    // 成功的会话已落库保留（不静默回滚）
    expect(s.conversations, hasLength(2));
    expect(
        s.conversations.map((c) => c['title']), contains('第1条（成功）'));
    expect(
        s.conversations.map((c) => c['title']), contains('第3条（成功）'));
  });

  test('I3 入参校验 400', () async {
    final s = seedStore();
    // 3a 缺 format
    {
      final router = Router();
      ApiV1428(s).register(router);
      final resp = await router.call(shelf.Request(
        'POST',
        Uri.parse('http://localhost/api/import/sessions'),
        body: jsonEncode(<String, dynamic>{'data': <String, dynamic>{}}),
      ));
      expect(resp.statusCode, 400);
      final r = jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
      expect(r['error'].toString(), contains('format is required'));
    }
    // 3b 非法 data 类型（List → 400）
    {
      final router = Router();
      ApiV1428(s).register(router);
      final resp = await router.call(shelf.Request(
        'POST',
        Uri.parse('http://localhost/api/import/sessions'),
        body: jsonEncode(<String, dynamic>{
          'format': 'chatbox',
          'data': <String>['不是对象'],
        }),
      ));
      expect(resp.statusCode, 400);
      final r = jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
      expect(r['error'].toString(), contains('data'));
    }
    // 3c 非法 JSON 字符串 → 400（不漏 500）
    {
      final router = Router();
      ApiV1428(s).register(router);
      final resp = await router.call(shelf.Request(
        'POST',
        Uri.parse('http://localhost/api/import/sessions'),
        body: jsonEncode(<String, dynamic>{
          'format': 'chatbox',
          'data': '{not json',
        }),
      ));
      expect(resp.statusCode, 400);
      final r = jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
      expect(r['error'].toString(), contains('解析失败'));
    }
  });

  test('I3b 字符串 data（合法 JSON）+ auto 检测', () async {
    final s = seedStore();
    final r = await callImport(
      s,
      'auto',
      jsonEncode(<String, dynamic>{
        'sessions': <dynamic>[
          <dynamic, dynamic>{
            'topic': '字符串入参',
            'messages': <dynamic>[
              <dynamic, dynamic>{'role': 'user', 'content': 'hi'},
            ],
          },
        ],
      }),
    );
    expect(r['ok'], isTrue);
    expect(r['imported'], 1);
    expect(s.conversations, hasLength(1));
    expect(s.conversations.first['title'], '字符串入参');
  });
}

/// 第 [failAt] 次调用 createConversation 时抛错的 Store（错误收集测试用）。
/// 按调用次数计（而非列表长度——失败的会话不会进列表，长度判断会漏判）。
class _FailingStore extends Store {
  _FailingStore(String dataDir, {required this.failAt}) : super(dataDir);
  final int failAt;
  int _calls = 0;
  @override
  Map<String, dynamic> createConversation(String title) {
    _calls++;
    if (_calls == failAt) throw 'boom: $title';
    return super.createConversation(title);
  }
}