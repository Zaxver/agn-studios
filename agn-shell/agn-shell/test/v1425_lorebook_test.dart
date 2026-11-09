/// v1.4.25 角色卡能力扩展回归测试 —— PNG 内嵌导出 / 压缩 iTXt / 世界书 /
/// 正则输出过滤 / 角色绑定。不重复 v1423_tavern_test.dart 的既有断言。
library;

import 'dart:convert';
import 'dart:io' show ZLibCodec;
import 'dart:typed_data' show Uint8List;

import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/tavern_card.dart';
import 'package:agn_app/lorebook.dart';

// ---------- PNG 辅助（独立于被测实现）----------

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

/// 构造带占位 CRC(=0) 的 chunk，仅用于拼装**输入** PNG；
/// 被测导出函数按长度遍历且只校验签名/IEND，不校验已有 CRC。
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
    0,
  ];
}

/// 逐位实现的 CRC-32（与被测的查表实现相互独立），用于校验产出 CRC。
int _crc32Bitwise(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final b in data) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) == 1 ? (0xEDB88320 ^ (crc >>> 1)) : (crc >>> 1);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

class _PngChunk {
  final String type;
  final List<int> data;
  final int crc;
  _PngChunk(this.type, this.data, this.crc);
}

/// 按 PNG chunk 结构解析出 type / data / CRC。
List<_PngChunk> _readChunks(List<int> bytes) {
  final out = <_PngChunk>[];
  var o = 8;
  while (o + 12 <= bytes.length) {
    final len = (bytes[o] << 24) |
        (bytes[o + 1] << 16) |
        (bytes[o + 2] << 8) |
        bytes[o + 3];
    final type = String.fromCharCodes(bytes.sublist(o + 4, o + 8));
    final data = bytes.sublist(o + 8, o + 8 + len);
    final crcPos = o + 8 + len;
    final crc = (bytes[crcPos] << 24) |
        (bytes[crcPos + 1] << 16) |
        (bytes[crcPos + 2] << 8) |
        bytes[crcPos + 3];
    out.add(_PngChunk(type, data, crc));
    o = crcPos + 4;
    if (type == 'IEND') break;
  }
  return out;
}

void _expectValidCrc(_PngChunk c) {
  final input = <int>[...utf8.encode(c.type), ...c.data];
  expect(c.crc, _crc32Bitwise(input), reason: '${c.type} chunk 的 CRC32 应有效');
}

TavernCard _card([String name = '导出角色']) => TavernCard(
      name: name,
      description: '一位图书管理员',
      personality: '沉稳',
      tags: <String>['助手'],
      dataExtras: <String, dynamic>{'creator': 'AGN'},
    );

void main() {
  group('v1.4.25 PNG 内嵌导出 exportTavernPng', () {
    test('1. 无 basePng 产出合法 PNG：签名、tEXt/chara、CRC 有效', () {
      final card = _card();
      final png = exportTavernPng(card);

      expect(png, isA<Uint8List>());
      expect(png.sublist(0, 8).toList(), _pngSig);

      final chunks = _readChunks(png);
      expect(chunks.map((c) => c.type).toList(),
          <String>['IHDR', 'IDAT', 'tEXt', 'IEND']);

      final text = String.fromCharCodes(
          chunks.firstWhere((c) => c.type == 'tEXt').data);
      expect(text, contains('chara'));
      expect(text, startsWith('chara\x00'));

      // chara 的 text 是 base64(V2 JSON)，可被解回卡片数据
      final b64 = text.split('\x00').last;
      final decoded =
          jsonDecode(utf8.decode(base64.decode(b64))) as Map<String, dynamic>;
      expect(decoded['spec'], 'chara_card_v2');
      expect((decoded['data'] as Map)['name'], card.name);

      // 每个 chunk 的 CRC 都有效；IEND CRC 是 PNG 规范固定常量
      for (final c in chunks) {
        _expectValidCrc(c);
      }
      expect(chunks.last.crc, 0xAE426082);
    });

    test('2. 导出 PNG 能被 fromPngBytes 完整读回', () {
      final card = _card('回读角色');
      final back = TavernCard.fromPngBytes(exportTavernPng(card));

      expect(back.name, '回读角色');
      expect(back.description, card.description);
      expect(back.personality, card.personality);
      expect(back.tags, <String>['助手']);
      expect(back.dataExtras['creator'], 'AGN');
      expect(back.toJson(), equals(card.toJson()));
    });

    test('3. 传入 basePng 时不破坏原图结构，tEXt 插在 IEND 之前', () {
      final base = <int>[
        ..._pngSig,
        ..._chunk('IHDR', <int>[0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0]),
        ..._chunk('IDAT', <int>[1, 2, 3]),
        ..._chunk('tEXt', <int>[...'Author'.codeUnits, 0, ...'AGN'.codeUnits]),
        ..._chunk('IEND', <int>[]),
      ];
      final png = exportTavernPng(_card('带底图'), basePng: base);
      final chunks = _readChunks(png);

      // 原有 chunk 顺序完整保留，新 chara 插在 IEND 前
      expect(chunks.map((c) => c.type).toList(),
          <String>['IHDR', 'IDAT', 'tEXt', 'tEXt', 'IEND']);
      expect(String.fromCharCodes(chunks[2].data), 'Author\x00AGN');
      expect(String.fromCharCodes(chunks[3].data), startsWith('chara\x00'));

      // 新写入的 chunk CRC 有效，且整图仍可回读
      _expectValidCrc(chunks[3]);
      expect(TavernCard.fromPngBytes(png).name, '带底图');
    });

    test('4. 非法 basePng 兜底返回最小 1x1 PNG，绝不抛', () {
      final png = exportTavernPng(_card(), basePng: <int>[1, 2, 3]);
      expect(png.sublist(0, 8).toList(), _pngSig);
      final chunks = _readChunks(png);
      expect(chunks.map((c) => c.type).toList(),
          <String>['IHDR', 'IDAT', 'IEND']);
      for (final c in chunks) {
        _expectValidCrc(c);
      }
      expect(chunks.last.crc, 0xAE426082);
    });
  });

  group('v1.4.25 压缩 iTXt 导入', () {
    test('5. 真 zlib 压缩 iTXt 可解压并解析', () {
      final card = _card('压缩角色');
      final b64 = base64.encode(utf8.encode(card.toJsonString(pretty: false)));
      // 压缩的是 iTXt 的 text（base64 文本），符合 SillyTavern 约定
      final compressed = ZLibCodec().encode(utf8.encode(b64));
      final textData = <int>[
        ...'chara'.codeUnits,
        0,
        1, // compression flag = 1
        0, // compression method
        0, // 空 languageTag 的 \0
        0, // 空 translatedKeyword 的 \0
        ...compressed,
      ];
      final png = <int>[
        ..._pngSig,
        ..._chunk('iTXt', textData),
        ..._chunk('IEND', <int>[]),
      ];

      final back = TavernCard.fromPngBytes(png);
      expect(back.name, '压缩角色');
      expect(back.description, card.description);
      expect(back.dataExtras['creator'], 'AGN');
    });
  });

  group('v1.4.25 卡片世界书与角色绑定', () {
    test('6. parseLorebookFromCard 空卡返回空 entries', () {
      final lb = parseLorebookFromCard(_card());
      expect(lb, isA<Map<String, dynamic>>());
      expect(lb['entries'], isA<List>());
      expect((lb['entries'] as List).isEmpty, isTrue);
    });

    test('7. parseLorebookFromCard 有 character_book 时规范化 entries', () {
      final card = TavernCard.fromJson(<String, dynamic>{
        'spec': 'chara_card_v2',
        'spec_version': '2.0',
        'data': <String, dynamic>{
          'name': '世界书角色',
          'character_book': <String, dynamic>{
            'entries': <dynamic>[
              <String, dynamic>{
                'keys': <String>['龙', 'dragon'],
                'content': '龙族设定',
                'order': 2,
              },
              <String, dynamic>{
                'keys': '魔法, spell',
                'content': '魔法体系',
                'order': 1,
                'enabled': false,
              },
            ],
          },
        },
      });
      final lb = parseLorebookFromCard(card);
      final entries = lb['entries'] as List;
      expect(entries.length, 2);

      final first = entries[0] as Map<String, dynamic>;
      expect(first['keys'], isA<List<String>>());
      expect(first['keys'], <String>['龙', 'dragon']);
      expect(first['content'], '龙族设定');
      expect(first['order'], 2);
      expect(first['enabled'], isTrue); // 缺省 true
      expect(first['constant'], isFalse);

      final second = entries[1] as Map<String, dynamic>;
      expect(second['keys'], <String>['魔法', 'spell']); // 逗号字符串 → List
      expect(second['enabled'], isFalse);

      // 统一结构可直接喂给 lorebook.parseLorebook（disabled 被过滤）
      final parsed = parseLorebook(lb);
      expect(parsed.length, 1);
      expect(parsed.first.content, '龙族设定');
    });

    test('8. characterBindingsOf 缺省给空值/默认', () {
      final b = characterBindingsOf(_card());
      expect(b['model'], '');
      expect(b['memory_space'], '');
      expect(b['tool_pack'], '');
      expect(b['skills'], isEmpty);
      expect(b['mcp_servers'], isEmpty);
      expect(b['temperature'], isNull);
    });

    test('9. characterBindingsOf 从 extensions.agn_bindings 读取', () {
      final card = TavernCard(dataExtras: <String, dynamic>{
        'extensions': <String, dynamic>{
          'agn_bindings': <String, dynamic>{
            'model': 'gpt-x',
            'memory_space': 'space-1',
            'tool_pack': 'pack-a',
            'skills': <String>['search', 'calc'],
            'mcp_servers': <String>['srv1'],
            'temperature': 0.5,
          },
        },
      });
      final b = characterBindingsOf(card);
      expect(b['model'], 'gpt-x');
      expect(b['memory_space'], 'space-1');
      expect(b['tool_pack'], 'pack-a');
      expect(b['skills'], <String>['search', 'calc']);
      expect(b['mcp_servers'], <String>['srv1']);
      expect(b['temperature'], 0.5);
    });

    test('10. withBindings 不改原卡且可回读绑定', () {
      final card = TavernCard(
        name: '绑定角色',
        dataExtras: <String, dynamic>{
          'creator': 'AGN',
          'extensions': <String, dynamic>{'foo': 42},
        },
      );
      final originalExt =
          Map<String, dynamic>.from(card.dataExtras['extensions'] as Map);
      final originalJson = card.toJson();

      final bound = withBindings(card, <String, dynamic>{
        'model': 'm1',
        'memory_space': 'mem',
        'tool_pack': 'tp',
        'skills': <String>['s1', 's2'],
        'mcp_servers': <String>['srv'],
        'temperature': 0.8,
      });

      expect(bound, isNot(same(card)));
      // 原卡完全未改
      expect(card.dataExtras['extensions'], originalExt);
      expect(card.dataExtras.containsKey('model'), isFalse);
      expect(card.toJson(), equals(originalJson));
      // 原有字段不丢
      expect(bound.name, '绑定角色');
      expect(bound.dataExtras['creator'], 'AGN');
      expect((bound.dataExtras['extensions'] as Map)['foo'], 42);

      final b = characterBindingsOf(bound);
      expect(b['model'], 'm1');
      expect(b['memory_space'], 'mem');
      expect(b['tool_pack'], 'tp');
      expect(b['skills'], <String>['s1', 's2']);
      expect(b['mcp_servers'], <String>['srv']);
      expect(b['temperature'], 0.8);
    });
  });

  group('v1.4.25 Lorebook 核心', () {
    test('11. LorebookEntry.fromMap 容错（keys/字符串/缺省）', () {
      final a = LorebookEntry.fromMap(<String, dynamic>{
        'content': 'A',
        'keys': 'x, y ,z',
      });
      expect(a.content, 'A');
      expect(a.keys, <String>['x', 'y', 'z']);
      expect(a.order, 0);
      expect(a.enabled, isTrue);
      expect(a.constant, isFalse);

      final b = LorebookEntry.fromMap(<String, dynamic>{
        'content': 'B',
        'keys': <String>['p', 'q'],
        'order': '7',
        'enabled': false,
        'constant': 1,
      });
      expect(b.keys, <String>['p', 'q']);
      expect(b.order, 7);
      expect(b.enabled, isFalse);
      expect(b.constant, isTrue);
      expect(LorebookEntry.fromMap(b.toMap()).content, 'B');

      final c = LorebookEntry.fromMap(
          <String, dynamic>{'content': 'C', 'enabled': 'false'});
      expect(c.enabled, isFalse);
      expect(c.keys, isEmpty);
    });

    test('12. parseLorebook 排序（order 升序、同 order 长度降序）与 disabled 过滤',
        () {
      final list = parseLorebook(<String, dynamic>{
        'entries': <dynamic>[
          <String, dynamic>{'content': 'BBBB', 'order': 2, 'keys': <String>['b']},
          <String, dynamic>{'content': 'A', 'order': 1, 'keys': <String>['a']},
          <String, dynamic>{'content': 'CC', 'order': 2, 'keys': <String>['c']},
          <String, dynamic>{'content': 'OFF', 'order': 0, 'enabled': false},
          <String, dynamic>{
            'content': 'ZZ',
            'order': 0,
            'keys': 'z',
            'enabled': 'true',
          },
        ],
      });
      expect(list.map((e) => e.content).toList(),
          <String>['ZZ', 'A', 'BBBB', 'CC']);

      expect(parseLorebook(null), isEmpty);
      expect(parseLorebook(<dynamic>[
        <String, dynamic>{'content': 'x'},
      ]).length, 1);
      expect(parseLorebook(<String, dynamic>{'entries': '不是列表'}), isEmpty);
    });

    test('13. matchLorebook 关键词命中 / constant 恒命中 / 按 order 排序', () {
      final entries = <LorebookEntry>[
        const LorebookEntry(content: '龙族设定', keys: <String>['龙', 'dragon'], order: 1),
        const LorebookEntry(content: '常驻世界观', constant: true, order: 0),
        const LorebookEntry(content: '魔法体系', keys: <String>['魔法', 'magic'], order: 2),
        const LorebookEntry(content: '无关条目', keys: <String>['飞船'], order: 3),
      ];
      final hits = matchLorebook(entries, '这里有一条龙和 MAGIC');
      expect(hits.length, 3);
      expect(hits.map((e) => e.content).toList(),
          <String>['常驻世界观', '龙族设定', '魔法体系']);
      // constant 即使无关键词也命中
      expect(matchLorebook(entries, '').map((e) => e.content).toList(),
          <String>['常驻世界观']);
    });

    test('14. matchLorebook 受 maxEntries / maxChars 上限约束', () {
      final many = List<LorebookEntry>.generate(
          10, (i) => LorebookEntry(content: 'C$i', keys: <String>['x'], order: i));
      expect(matchLorebook(many, 'x', maxEntries: 3).length, 3);

      final sized = <LorebookEntry>[
        LorebookEntry(content: 'X' * 10, keys: <String>['k'], order: 0),
        LorebookEntry(content: 'Y' * 10, keys: <String>['k'], order: 1),
        const LorebookEntry(content: 'Z', keys: <String>['k'], order: 2),
      ];
      final limited = matchLorebook(sized, 'k', maxChars: 11);
      expect(limited.map((e) => e.content).toList(),
          <String>['X' * 10, 'Z']);
      expect(limited.fold<int>(0, (s, e) => s + e.content.length), 11);
    });

    test('15. renderLorebook 空/非空', () {
      expect(renderLorebook(<LorebookEntry>[]), '');
      expect(
        renderLorebook(<LorebookEntry>[
          const LorebookEntry(content: '第一条'),
          const LorebookEntry(content: '第二条'),
        ]),
        '【世界书 / Lorebook】\n- 第一条\n- 第二条',
      );
    });
  });

  group('v1.4.25 正则输出过滤', () {
    test('16. applyRegexFilters 基本替换与 flags i/m', () {
      expect(
        applyRegexFilters('hello 123 world', <Map<String, dynamic>>[
          <String, dynamic>{
            'pattern': r'\d+',
            'replacement': 'NUM',
            'enabled': true,
          },
        ]),
        'hello NUM world',
      );
      expect(
        applyRegexFilters('ABC', <Map<String, dynamic>>[
          <String, dynamic>{
            'pattern': 'abc',
            'replacement': 'X',
            'flags': 'i',
          },
        ]),
        'X',
      );
      expect(
        applyRegexFilters('a\nb', <Map<String, dynamic>>[
          <String, dynamic>{
            'pattern': '^b',
            'replacement': 'B',
            'flags': 'm',
          },
        ]),
        'a\nB',
      );
      // enabled 缺省视为启用
      expect(
        applyRegexFilters('abc', <Map<String, dynamic>>[
          <String, dynamic>{'pattern': 'a', 'replacement': 'X'},
        ]),
        'Xbc',
      );
    });

    test('17. applyRegexFilters 非法正则跳过 / enabled=false 跳过', () {
      expect(
        applyRegexFilters('abc', <Map<String, dynamic>>[
          <String, dynamic>{
            'pattern': '[',
            'replacement': 'X',
            'enabled': true,
          },
          <String, dynamic>{
            'pattern': 'b',
            'replacement': 'B',
            'enabled': true,
          },
        ]),
        'aBc',
      );
      expect(
        applyRegexFilters('abc', <Map<String, dynamic>>[
          <String, dynamic>{
            'pattern': 'a',
            'replacement': 'X',
            'enabled': false,
          },
        ]),
        'abc',
      );
      expect(applyRegexFilters('abc', <Map<String, dynamic>>[]), 'abc');
    });

    test('18. applyRegexFilters 支持 \$1..\$9 / \$0 反向引用与 \$\$ 转义', () {
      expect(
        applyRegexFilters('John Smith', <Map<String, dynamic>>[
          <String, dynamic>{
            'pattern': r'(\w+) (\w+)',
            'replacement': r'$2, $1',
            'enabled': true,
          },
        ]),
        'Smith, John',
      );
      expect(
        applyRegexFilters('abc123', <Map<String, dynamic>>[
          <String, dynamic>{
            'pattern': r'([a-z]+)(\d+)',
            'replacement': r'[$1|$2|$0]',
            'enabled': true,
          },
        ]),
        '[abc|123|abc123]',
      );
      expect(
        applyRegexFilters('x', <Map<String, dynamic>>[
          <String, dynamic>{
            'pattern': 'x',
            'replacement': r'$$1',
            'enabled': true,
          },
        ]),
        r'$1',
      );
    });

    test('19. OutputPipeline.process 依次应用多条规则', () {
      const pipeline = OutputPipeline(regexRules: <Map<String, dynamic>>[
        <String, dynamic>{'pattern': 'foo', 'replacement': 'bar'},
        <String, dynamic>{'pattern': r'(\d+)', 'replacement': r'[$1]'},
      ]);
      expect(pipeline.process('foo 42'), 'bar [42]');
      expect(pipeline.unused, isNull);
      expect(const OutputPipeline().process('unchanged'), 'unchanged');
    });
  });
}
