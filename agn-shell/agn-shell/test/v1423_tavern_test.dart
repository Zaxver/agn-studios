/// v1.4.23 Agent E2 角色卡回归测试 —— 纯解析逻辑，不依赖 widget / 网络 / 后端。
/// 运行：flutter test test/v1423_tavern_test.dart
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/tavern_card.dart';

// ---------- PNG 构造辅助（纯函数，手写 chunk，不引依赖）----------

const List<int> _pngSig = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
];

/// 构造一个 chunk：4 字节长度(大端) + 4 字节类型 + data + 4 字节 CRC(占位 0)。
/// 被测解析器按规范遍历 chunk、不校验 CRC，故 CRC 填 0 即可。
List<int> _chunk(String type, List<int> data) {
  final len = data.length;
  return <int>[
    (len >> 24) & 0xFF,
    (len >> 16) & 0xFF,
    (len >> 8) & 0xFF,
    len & 0xFF,
    ...type.codeUnits,
    ...data,
    0,
    0,
    0,
    0, // CRC
  ];
}

/// 最小合法 PNG chunk 序列：签名 + tEXt/iTXt(chara) + IEND，内嵌 base64 卡片 JSON。
List<int> _pngWithChara(String jsonText, {bool iTxT = false, bool compressed = false}) {
  final b64 = base64.encode(utf8.encode(jsonText));
  final List<int> textData;
  if (iTxT) {
    // keyword\0 flag method lang\0 translated\0 text(UTF-8)
    textData = <int>[
      ...'chara'.codeUnits,
      0,
      compressed ? 1 : 0,
      0, // compression method
      0, // 空 languageTag 的 \0
      0, // 空 translatedKeyword 的 \0
      ...utf8.encode(b64),
    ];
  } else {
    textData = <int>[...'chara'.codeUnits, 0, ...b64.codeUnits];
  }
  return <int>[
    ..._pngSig,
    ..._chunk(iTxT ? 'iTXt' : 'tEXt', textData),
    ..._chunk('IEND', <int>[]),
  ];
}

TavernCard _sampleCard() => TavernCard(
      name: '测试角色',
      description: '一位冷静的图书管理员',
      personality: '沉稳、博学、略带幽默',
      scenario: '雨夜的旧书店',
      firstMes: '欢迎来到档案馆，需要找什么书？',
      mesExample: '<START>\n用户：你好\n角色：请进。',
      creatorNotes: '作者备注 v1',
      systemPrompt: '始终用敬语回答',
      postHistoryInstructions: '保持角色一致',
      alternateGreetings: <String>['早安，馆长。', '又见面了。'],
      tags: <String>['助手', '写作'],
      spec: 'chara_card_v2',
      specVersion: '2.0',
      dataExtras: <String, dynamic>{
        'creator': 'AGN',
        'character_version': '1.2',
        'extensions': <String, dynamic>{'foo': 42},
      },
      rootExtras: <String, dynamic>{'custom_root': 'keep-me'},
    );

void main() {
  // ───── v1.4.34 审计 N1：ST V3（chara_card_v3）assets 支持 ─────
  group('TavernCard V3（审计 N1）', () {
    test('V1. V3 卡解析：根级 assets 提取 + 回写 round-trip', () {
      final v3 = <String, dynamic>{
        'spec': 'chara_card_v3',
        'spec_version': '3.0',
        'data': <String, dynamic>{
          'name': 'V3 角色',
          'description': 'v3 描述',
          'personality': 'v3 性格',
          'first_mes': 'v3 开场',
          'assets': <String, dynamic>{
            'avatar': <String, dynamic>{
              'id': 'avatar',
              'type': 'icon',
              'uri': 'data:image/png;base64,AAAA',
              'name': '头像',
              'ext': 'png',
            },
            'background': <String, dynamic>{
              'id': 'background',
              'type': 'background',
              'uri': 'asset://background.png',
              'name': '背景图',
              'ext': 'png',
            },
          },
        },
        'assets': <String, dynamic>{
          'avatar': <String, dynamic>{
            'id': 'avatar',
            'type': 'icon',
            'uri': 'data:image/png;base64,AAAA',
            'name': '头像',
            'ext': 'png',
          },
          'background': <String, dynamic>{
            'id': 'background',
            'type': 'background',
            'uri': 'asset://background.png',
            'name': '背景图',
            'ext': 'png',
          },
        },
      };
      final card = TavernCard.fromJson(v3);
      // 根级 assets 提取
      expect(card.spec, 'chara_card_v3');
      expect(card.assets.length, 2);
      expect((card.assets['avatar'] as Map)['type'], 'icon');
      expect((card.assets['background'] as Map)['uri'], 'asset://background.png');
      // data 内同名 assets 不丢（dataExtras 保留）
      expect(card.dataExtras.containsKey('assets'), isTrue);
      // round-trip：根级 assets 回写
      final decoded = jsonDecode(card.toJsonString()) as Map<String, dynamic>;
      expect(decoded['spec'], 'chara_card_v3');
      final outAssets = decoded['assets'] as Map;
      expect(outAssets.length, 2);
      expect((outAssets['avatar'] as Map)['id'], 'avatar');
    });

    test('V2. V2 卡零回归：无 assets 字段 → 空 Map + 输出不含 assets 键', () {
      final card = _sampleCard(); // V2 样例
      expect(card.assets, isEmpty);
      final decoded = jsonDecode(card.toJsonString()) as Map<String, dynamic>;
      expect(decoded.containsKey('assets'), isFalse);
    });
  });

  group('TavernCard JSON', () {
    test('1. V2 JSON round-trip 保留全部字段与未知字段', () {
      final card = _sampleCard();
      final decoded = jsonDecode(card.toJsonString()) as Map<String, dynamic>;
      final back = TavernCard.fromJson(decoded);

      expect(back.name, card.name);
      expect(back.description, card.description);
      expect(back.personality, card.personality);
      expect(back.scenario, card.scenario);
      expect(back.firstMes, card.firstMes);
      expect(back.mesExample, card.mesExample);
      expect(back.creatorNotes, card.creatorNotes);
      expect(back.systemPrompt, card.systemPrompt);
      expect(back.postHistoryInstructions, card.postHistoryInstructions);
      expect(back.alternateGreetings, card.alternateGreetings);
      expect(back.tags, card.tags);
      expect(back.spec, card.spec);
      expect(back.specVersion, card.specVersion);
      // 未知字段不丢
      expect(back.dataExtras['creator'], 'AGN');
      expect(back.dataExtras['character_version'], '1.2');
      expect(back.dataExtras['extensions'], {'foo': 42});
      expect(back.rootExtras['custom_root'], 'keep-me');
      // 再序列化结果完全一致
      expect(back.toJson(), equals(card.toJson()));
    });

    test('2. V1 扁平卡解析字段正确，toJson 输出为 V2', () {
      final v1 = <String, dynamic>{
        'name': 'V1 角色',
        'description': '描述',
        'personality': '性格',
        'scenario': '场景',
        'first_mes': '开场白',
        'mes_example': '示例',
      };
      final card = TavernCard.fromJson(v1);
      expect(card.name, 'V1 角色');
      expect(card.firstMes, '开场白');
      expect(card.spec, 'chara_card_v2');
      expect(card.specVersion, '2.0');
      final out = card.toJson();
      expect(out['data'], isA<Map>());
      expect((out['data'] as Map)['name'], 'V1 角色');
      // V1 → V2 → 再解析，字段不丢
      final back = TavernCard.fromJson(out);
      expect(back.mesExample, '示例');
      expect(back.personality, '性格');
    });

    test('3. toJsonString / toJsonBytes 可被解码', () {
      final card = _sampleCard();
      final fromStr = TavernCard.fromJson(
          jsonDecode(card.toJsonString()) as Map<String, dynamic>);
      final fromBytes = TavernCard.fromJson(
          jsonDecode(utf8.decode(card.toJsonBytes())) as Map<String, dynamic>);
      expect(fromStr.name, card.name);
      expect(fromBytes.name, card.name);
      expect(card.toJsonString(pretty: false), isNot(contains('\n  ')));
    });
  });

  group('TavernCard PNG 导入', () {
    test('4. tEXt chara（base64 JSON）解析成功', () {
      final jsonText = _sampleCard().toJsonString(pretty: false);
      final card = TavernCard.fromPngBytes(_pngWithChara(jsonText));
      expect(card.name, '测试角色');
      expect(card.personality, '沉稳、博学、略带幽默');
      expect(card.alternateGreetings.length, 2);
      expect(card.tags, ['助手', '写作']);
      expect(card.dataExtras['creator'], 'AGN');
    });

    test('5. 未压缩 iTXt chara 解析成功', () {
      final jsonText = _sampleCard().toJsonString(pretty: false);
      final card = TavernCard.fromPngBytes(_pngWithChara(jsonText, iTxT: true));
      expect(card.name, '测试角色');
      expect(card.systemPrompt, '始终用敬语回答');
    });

    test('6. 非法 PNG 签名抛 TavernCardException', () {
      final bad = <int>[0, 1, 2, 3, 4, 5, 6, 7, 8, 9];
      expect(() => TavernCard.fromPngBytes(bad),
          throwsA(isA<TavernCardException>()));
    });

    test('7. 数据过短抛明确异常', () {
      expect(() => TavernCard.fromPngBytes(<int>[0x89, 0x50]),
          throwsA(isA<TavernCardException>()));
    });

    test('8. 合法 PNG 但无 chara 抛明确异常', () {
      final png = <int>[
        ..._pngSig,
        ..._chunk('tEXt', <int>[
          ...'Author'.codeUnits,
          0,
          ...'someone'.codeUnits,
        ]),
        ..._chunk('IEND', <int>[]),
      ];
      expect(() => TavernCard.fromPngBytes(png),
          throwsA(isA<TavernCardException>()));
    });

    test('9. chara base64 非法抛明确异常', () {
      final png = <int>[
        ..._pngSig,
        ..._chunk('tEXt', <int>[
          ...'chara'.codeUnits,
          0,
          ...'!!!not-base64!!!'.codeUnits,
        ]),
        ..._chunk('IEND', <int>[]),
      ];
      expect(() => TavernCard.fromPngBytes(png),
          throwsA(isA<TavernCardException>()));
    });

    test('10. chunk 数据越界抛明确异常', () {
      // 声明长度 100，实际无数据 / CRC
      final png = <int>[
        ..._pngSig,
        0,
        0,
        0,
        100,
        ...'tEXt'.codeUnits,
      ];
      expect(() => TavernCard.fromPngBytes(png),
          throwsA(isA<TavernCardException>()));
    });

    test('11. 压缩 iTXt 抛明确异常（如实标注不支持 zlib）', () {
      final jsonText = _sampleCard().toJsonString(pretty: false);
      expect(
          () => TavernCard.fromPngBytes(
              _pngWithChara(jsonText, iTxT: true, compressed: true)),
          throwsA(isA<TavernCardException>()));
    });
  });

  group('TavernCard ↔ AGN persona 互转', () {
    test('12. Tavern → persona → Tavern 不丢字段', () {
      final card = _sampleCard();
      final pm = card.toPersonaMap();
      final back = TavernCard.fromPersonaMap(pm);

      expect(back.toJson(), equals(card.toJson()));
      expect(back.name, card.name);
      expect(back.creatorNotes, card.creatorNotes);
      expect(back.postHistoryInstructions, card.postHistoryInstructions);
      expect(back.alternateGreetings, card.alternateGreetings);
      expect(back.specVersion, card.specVersion);
      expect(back.dataExtras['extensions'], {'foo': 42});
      expect(back.rootExtras['custom_root'], 'keep-me');
    });

    test('13. persona → Tavern → persona 不丢任何 AGN 字段', () {
      final p = <String, dynamic>{
        'id': 'p123',
        'name': '艾丽',
        'emoji': '🤖',
        'color': 0xFF112233,
        'desc': '一句话描述',
        'prompt': '系统提示词',
        'character_setting': '角色设定',
        'opening_statement': '你好呀',
        'other_content_chat': '附加信息',
        'other_content_voice': '语音附加',
        'advanced_custom_prompt': '高级提示',
        'marks': '测试中',
        'tags': <String>['a', 'b'],
        'avatar': 'pa1.png',
        'is_default': true,
      };
      final card = TavernCard.fromPersonaMap(p);
      final pm2 = card.toPersonaMap();
      for (final k in p.keys) {
        expect(pm2[k], equals(p[k]), reason: '字段 $k 不应丢失');
      }
      expect(pm2[kTavernCardKey], isA<Map>());
    });

    test('14. 文件级：导出 JSON 再导入仍能还原 AGN 原始字段', () {
      final p = <String, dynamic>{
        'name': '导出角色',
        'emoji': '⭐',
        'color': 0xFF445566,
        'desc': '描述',
        'prompt': '提示',
        'opening_statement': '开场',
        'other_content_chat': '示例',
        'advanced_custom_prompt': '高级',
        'marks': '备注',
        'tags': <String>['x'],
        'avatar': 'av.png',
        'is_default': false,
      };
      final jsonText = TavernCard.fromPersonaMap(p).toJsonString();
      // 模拟写文件、重新读取
      final reloaded = TavernCard.fromJson(
          jsonDecode(utf8.decode(utf8.encode(jsonText))) as Map<String, dynamic>);
      final pm = reloaded.toPersonaMap();
      expect(pm['emoji'], '⭐');
      expect(pm['color'], 0xFF445566);
      expect(pm['avatar'], 'av.png');
      expect(pm['is_default'], false);
      expect(pm['advanced_custom_prompt'], '高级');
    });

    test('15. toPersonaMap 映射合理：description/personality/scenario 拼进 prompt', () {
      final card = TavernCard(
        name: '映射角色',
        description: '描述段',
        personality: '性格段',
        scenario: '场景段',
        systemPrompt: '系统段',
        firstMes: '开场段',
      );
      final pm = card.toPersonaMap();
      expect(pm['name'], '映射角色');
      expect(pm['desc'], '描述段');
      expect(pm['prompt'], contains('描述段'));
      expect(pm['prompt'], contains('性格段'));
      expect(pm['prompt'], contains('场景段'));
      expect(pm['prompt'], contains('系统段'));
      expect(pm['character_setting'], contains('描述段'));
      expect(pm['opening_statement'], '开场段');
      expect(pm[kTavernCardKey], isA<Map>());
    });

    test('16. toPersonaMap 含完整 Tavern 快照（含 alternate_greetings/spec）', () {
      final card = _sampleCard();
      final snapshot = card.toPersonaMap()[kTavernCardKey] as Map;
      expect(snapshot['spec'], 'chara_card_v2');
      expect(snapshot['spec_version'], '2.0');
      final data = snapshot['data'] as Map;
      expect(data['alternate_greetings'], ['早安，馆长。', '又见面了。']);
      expect(data['post_history_instructions'], '保持角色一致');
      expect(data['creator_notes'], '作者备注 v1');
    });
  });
}
