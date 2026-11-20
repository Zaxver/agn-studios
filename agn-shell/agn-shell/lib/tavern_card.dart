/// v1.4.23 角色卡 Tavern JSON / PNG 导入导出 —— 纯 Dart 实现。
///
/// 只依赖 Dart SDK（`dart:convert` / `dart:io` / `dart:typed_data`），不引入
/// 第三方包，可在无 widget / 无 Flutter binding 的环境下单独测试。支持
/// TavernAI / SillyTavern `character_v2`（V2，`{spec, spec_version, data:{...}}`）
/// 与旧的 V1 扁平卡。
///
/// PNG 导入：手写 chunk 遍历，读取关键字 `chara` 的 `tEXt` / `iTXt` 文本块
/// （base64 编码的卡片 JSON），含压缩 iTXt（zlib）解压。
/// PNG 内嵌导出：v1.4.25 起支持 [exportTavernPng]（IEND 前插入 tEXt）。
library;

import 'dart:convert';
import 'dart:io' show ZLibCodec;
import 'dart:typed_data' show Uint8List;

/// 角色卡解析 / 导入异常（非法 PNG、缺 chara、base64 / JSON 错误等）。
class TavernCardException implements Exception {
  final String message;
  TavernCardException(this.message);

  @override
  String toString() => 'TavernCardException: $message';
}

/// 在 AGN persona Map 中保存完整 Tavern 卡快照的键名。
/// 后端 `PATCH /api/personas` 的 `_mergeInto` 会保留任意字段，故可安全补存。
const String kTavernCardKey = 'tavern_card';

/// Tavern `data` 下用于保存 AGN persona 原始字段的扩展命名空间，
/// 保证 persona ↔ TavernCard 互转（含导出文件再导入）不丢信息。
const String _kAgnExtrasKey = 'agn';

class TavernCard {
  TavernCard({
    this.name = '',
    this.description = '',
    this.personality = '',
    this.scenario = '',
    this.firstMes = '',
    this.mesExample = '',
    this.creatorNotes = '',
    this.systemPrompt = '',
    this.postHistoryInstructions = '',
    List<String>? alternateGreetings,
    List<String>? tags,
    this.spec = 'chara_card_v2',
    this.specVersion = '2.0',
    Map<String, dynamic>? dataExtras,
    Map<String, dynamic>? rootExtras,
    Map<String, dynamic>? assets,
  })  : alternateGreetings = alternateGreetings ?? <String>[],
        tags = tags ?? <String>[],
        dataExtras = dataExtras ?? <String, dynamic>{},
        rootExtras = rootExtras ?? <String, dynamic>{},
        assets = assets ?? <String, dynamic>{};

  String name;
  String description;
  String personality;
  String scenario;
  String firstMes;
  String mesExample;
  String creatorNotes;
  String systemPrompt;
  String postHistoryInstructions;
  List<String> alternateGreetings;
  List<String> tags;
  String spec;
  String specVersion;

  /// Tavern `data` 下的未知字段（含互转快照 `agn`），toJson 原样回写，不丢信息。
  Map<String, dynamic> dataExtras;
  /// Tavern 根级未知字段，toJson 原样回写。
  Map<String, dynamic> rootExtras;
  /// v1.4.34 审计 N1（ST V3 chara_card_v3）：根级 assets 映射。
  /// V3 spec 把头像/背景图等二进制资源放根级 `assets`（{id, type, uri, name, ext}），
  /// 与卡 JSON 一起引用。此处保存解析出的条目（uri 为 data: URL 或相对引用），
  /// V2 卡无此层 → 恒空 Map，行为零回归。
  Map<String, dynamic> assets;

  static const Set<String> _knownDataKeys = <String>{
    'name',
    'description',
    'personality',
    'scenario',
    'first_mes',
    'mes_example',
    'creator_notes',
    'system_prompt',
    'post_history_instructions',
    'alternate_greetings',
    'tags',
    kTavernCardKey, // 兜底：避免误把 persona 快照当成普通 Tavern 字段
  };

  static String _str(Map<String, dynamic> m, String k) =>
      (m[k] ?? '').toString();

  static List<String> _strList(dynamic v) => v is List
      ? v.map((e) => e.toString()).toList()
      : <String>[];

  /// 解析 Tavern V2（`{spec, spec_version, data:{...}}`）或 V1（扁平）JSON。
  factory TavernCard.fromJson(Map<dynamic, dynamic> raw) {
    final json = Map<String, dynamic>.from(raw);
    final bool isV2 = json['data'] is Map;
    final data = isV2
        ? Map<String, dynamic>.from(json['data'] as Map)
        : json;

    final card = TavernCard(
      name: _str(data, 'name'),
      description: _str(data, 'description'),
      personality: _str(data, 'personality'),
      scenario: _str(data, 'scenario'),
      firstMes: _str(data, 'first_mes'),
      mesExample: _str(data, 'mes_example'),
      creatorNotes: _str(data, 'creator_notes'),
      systemPrompt: _str(data, 'system_prompt'),
      postHistoryInstructions: _str(data, 'post_history_instructions'),
      alternateGreetings: _strList(data['alternate_greetings']),
      tags: _strList(data['tags']),
      spec: (json['spec'] ?? 'chara_card_v2').toString(),
      specVersion: (json['spec_version'] ?? '2.0').toString(),
    );

    // 保留 data 下的未知字段（extensions / creator / character_version / agn ...）
    data.forEach((k, v) {
      if (!_knownDataKeys.contains(k)) {
        card.dataExtras[k.toString()] = v;
      }
    });
    // 仅 V2 才有独立根层；V1 的字段已全在 data 中，避免重复收集
    if (isV2) {
      json.forEach((k, v) {
        if (k != 'spec' && k != 'spec_version' && k != 'data') {
          card.rootExtras[k.toString()] = v;
        }
      });
    }
    // v1.4.34 审计 N1：chara_card_v3 根级 assets（头像/背景图资源映射）。
    // V3 卡 `{spec: 'chara_card_v3', data: {...}, assets: {...}}`；V2/V1 无 →
    // 保持空 Map，既有行为零回归。assets 不入 rootExtras（toJson 独立回写）。
    final rawAssets = json['assets'];
    if (rawAssets is Map) {
      rawAssets.forEach((k, v) {
        card.assets[k.toString()] = v;
      });
    }
    return card;
  }

  /// 输出为 Tavern V2 结构；未知字段原样回写（放前、已知字段放后，
  /// 确保已知字段不会被意外覆盖）。
  Map<String, dynamic> toJson() {
    final data = <String, dynamic>{
      ...dataExtras,
      'name': name,
      'description': description,
      'personality': personality,
      'scenario': scenario,
      'first_mes': firstMes,
      'mes_example': mesExample,
      'creator_notes': creatorNotes,
      'system_prompt': systemPrompt,
      'post_history_instructions': postHistoryInstructions,
      'alternate_greetings': List<String>.from(alternateGreetings),
      'tags': List<String>.from(tags),
    };
    return <String, dynamic>{
      ...rootExtras,
      'spec': spec,
      'spec_version': specVersion,
      'data': data,
      // v1.4.34 审计 N1：V3 assets 原样回写（V2 空时省略，不改变 V2 输出结构）。
      if (assets.isNotEmpty) 'assets': assets,
    };
  }

  /// `.json` 导出内容（默认带缩进）。
  String toJsonString({bool pretty = true}) => pretty
      ? const JsonEncoder.withIndent('  ').convert(toJson())
      : jsonEncode(toJson());

  List<int> toJsonBytes() => utf8.encode(toJsonString());

  /// 把 description / personality / scenario / system_prompt /
  /// post_history_instructions / mes_example / creator_notes 拼成 AGN 系统提示词。
  String buildSystemPrompt() {
    final buf = StringBuffer();
    void add(String title, String v) {
      if (v.trim().isEmpty) return;
      if (buf.isNotEmpty) buf.writeln();
      buf.writeln('【$title】');
      buf.writeln(v.trim());
    }

    add('角色描述', description);
    add('性格', personality);
    add('场景', scenario);
    add('系统提示', systemPrompt);
    add('历史后指令', postHistoryInstructions);
    add('对话示例', mesExample);
    add('创作者备注', creatorNotes);
    return buf.toString().trim();
  }

  String _buildCharacterSetting() {
    final buf = StringBuffer();
    void add(String title, String v) {
      if (v.trim().isEmpty) return;
      if (buf.isNotEmpty) buf.writeln();
      buf.writeln('【$title】');
      buf.writeln(v.trim());
    }

    add('角色描述', description);
    add('性格', personality);
    add('场景', scenario);
    return buf.toString().trim();
  }

  /// Tavern → AGN persona Map。
  /// - 恢复 AGN 原始字段（dataExtras['agn']，若存在）
  /// - 填充映射字段（仅当尚未存在，避免覆盖原始值）
  /// - 保存完整 Tavern 快照到 [kTavernCardKey]，保证信息不丢
  Map<String, dynamic> toPersonaMap() {
    final pm = <String, dynamic>{};
    final agn = dataExtras[_kAgnExtrasKey];
    if (agn is Map) {
      pm.addAll(Map<String, dynamic>.from(agn));
    }
    void put(String k, Object? v) {
      if (!pm.containsKey(k)) pm[k] = v;
    }

    put('name', name);
    put('desc', description);
    put('prompt', buildSystemPrompt());
    put('character_setting', _buildCharacterSetting());
    put('opening_statement', firstMes);
    put('other_content_chat', mesExample);
    put('advanced_custom_prompt', systemPrompt);
    put('marks', creatorNotes);
    put('tags', List<String>.from(tags));
    pm[kTavernCardKey] = toJson();
    return pm;
  }

  /// AGN persona → TavernCard。
  /// - 若 persona 含 [kTavernCardKey] 快照：完整还原（零信息丢失）
  /// - 否则按字段映射构造，并把整个原始 persona 存入 dataExtras['agn']，
  ///   以便回转（及导出文件再导入）时不丢任何 AGN 字段
  factory TavernCard.fromPersonaMap(Map<dynamic, dynamic> raw) {
    final p = Map<String, dynamic>.from(raw);
    if (p[kTavernCardKey] is Map) {
      return TavernCard.fromJson(
          Map<String, dynamic>.from(p[kTavernCardKey] as Map));
    }
    final card = TavernCard(
      name: _str(p, 'name'),
      description: _str(p, 'desc'),
      firstMes: _str(p, 'opening_statement'),
      mesExample: _str(p, 'other_content_chat'),
      creatorNotes: _str(p, 'marks'),
      systemPrompt: _str(p, 'prompt').isNotEmpty
          ? _str(p, 'prompt')
          : _str(p, 'advanced_custom_prompt'),
      tags: _strList(p['tags']),
    );
    card.dataExtras[_kAgnExtrasKey] = Map<String, dynamic>.from(p);
    return card;
  }

  // ---------------- PNG tEXt / iTXt(chara) 解析 ----------------

  static const List<int> _pngSig = <int>[
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
  ];

  static int _u32(List<int> b, int o) =>
      (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

  static String _type4(List<int> b, int o) =>
      String.fromCharCodes(<int>[b[o], b[o + 1], b[o + 2], b[o + 3]]);

  /// Latin-1：字节到码点一一映射（keyword / base64 文本均为 ASCII）。
  static String _latin1(List<int> b) => String.fromCharCodes(b);

  /// 手写 PNG chunk 遍历，提取关键字 `chara` 的 tEXt / iTXt 文本（base64 JSON）。
  /// 非法 PNG、无 chara、base64 / JSON 错误均抛 [TavernCardException]。
  static TavernCard fromPngBytes(List<int> bytes) {
    if (bytes.length < 8) {
      throw TavernCardException('非法 PNG：数据不足 8 字节（无法读取签名）');
    }
    for (var i = 0; i < 8; i++) {
      if (bytes[i] != _pngSig[i]) {
        throw TavernCardException('非法 PNG：文件签名不匹配');
      }
    }

    var offset = 8;
    String? chara;
    while (offset + 8 <= bytes.length) {
      final len = _u32(bytes, offset);
      final type = _type4(bytes, offset + 4);
      final dataStart = offset + 8;
      final dataEnd = dataStart + len;
      if (dataEnd + 4 > bytes.length) {
        throw TavernCardException('非法 PNG：$type chunk 数据越界');
      }
      final chunk = bytes.sublist(dataStart, dataEnd);
      if (type == 'tEXt') {
        final kv = _parseText(chunk);
        if (kv.$1 == 'chara') chara = kv.$2;
      } else if (type == 'iTXt') {
        final kv = _parseITxt(chunk);
        if (kv.$1 == 'chara') {
          if (kv.$2) {
            // 压缩 iTXt：text 段是 zlib 压缩后的 base64 文本。取原始字节解压后
            // 交给后续 base64 / JSON 解析；数据并非合法 zlib 流时（解压失败）
            // 仍抛 TavernCardException，未压缩路径与 JSON 路径行为不变。
            try {
              final raw = _iTxtTextBytes(chunk);
              final plain = ZLibCodec().decode(raw);
              chara = utf8.decode(plain);
            } catch (e) {
              throw TavernCardException('压缩 iTXt 的 chara 解压失败：$e');
            }
          } else {
            chara = kv.$3;
          }
        }
      } else if (type == 'IEND') {
        break;
      }
      offset = dataEnd + 4; // 跳过 4 字节 CRC
    }

    if (chara == null) {
      throw TavernCardException('PNG 中未找到 chara 文本块（tEXt / iTXt）');
    }
    final b64 = chara.replaceAll(RegExp(r'\s'), '');
    final String jsonText;
    try {
      jsonText = utf8.decode(base64.decode(b64));
    } catch (e) {
      throw TavernCardException('chara base64 解码失败：$e');
    }
    try {
      final decoded = jsonDecode(jsonText);
      if (decoded is! Map) {
        throw TavernCardException('chara JSON 顶层不是对象');
      }
      return TavernCard.fromJson(Map<String, dynamic>.from(decoded));
    } on TavernCardException {
      rethrow;
    } catch (e) {
      throw TavernCardException('chara JSON 解析失败：$e');
    }
  }

  /// tEXt: `keyword\0text`（Latin-1）。返回 (keyword, text)。
  static (String, String) _parseText(List<int> data) {
    final nul = data.indexOf(0);
    if (nul < 0) return ('', '');
    return (
      _latin1(data.sublist(0, nul)),
      _latin1(data.sublist(nul + 1)),
    );
  }

  /// iTXt: `keyword\0 flag method lang\0 translated\0 text`（UTF-8）。
  /// 返回 (keyword, compressed, text)。
  static (String, bool, String) _parseITxt(List<int> data) {
    final n1 = data.indexOf(0);
    if (n1 < 0) return ('', false, '');
    final keyword = _latin1(data.sublist(0, n1));
    var p = n1 + 1;
    if (p + 2 > data.length) return (keyword, false, '');
    final compressed = data[p] == 1;
    p += 2; // flag + method
    final n2 = data.indexOf(0, p);
    if (n2 < 0) return (keyword, compressed, '');
    p = n2 + 1; // 跳过 languageTag
    final n3 = data.indexOf(0, p);
    if (n3 < 0) return (keyword, compressed, '');
    p = n3 + 1; // 跳过 translatedKeyword
    final text = utf8.decode(data.sublist(p), allowMalformed: true);
    return (keyword, compressed, text);
  }

  /// iTXt 压缩分支专用：返回 text 段的**原始字节**（不做 UTF-8 解码，以免
  /// 二进制 zlib 流被替换字符破坏）。字段布局与 [_parseITxt] 一致。
  static List<int> _iTxtTextBytes(List<int> data) {
    final n1 = data.indexOf(0);
    if (n1 < 0) return <int>[];
    var p = n1 + 1;
    if (p + 2 > data.length) return <int>[];
    p += 2; // compression flag + method
    final n2 = data.indexOf(0, p);
    if (n2 < 0) return <int>[];
    p = n2 + 1; // 跳过 languageTag
    final n3 = data.indexOf(0, p);
    if (n3 < 0) return <int>[];
    p = n3 + 1; // 跳过 translatedKeyword
    return data.sublist(p);
  }
}

// ---------------- v1.4.25 角色卡能力扩展 ----------------

/// 卡内保存 AGN 角色绑定的命名空间键（位于 `data.extensions` 下）。
const String _kBindingsKey = 'agn_bindings';

/// 标准 CRC-32（IEEE 802.3 / 多项式 0xEDB88320），返回 32 位无符号整数。
/// 查表在首次使用时惰性生成。
final List<int> _crc32Table = _buildCrc32Table();

List<int> _buildCrc32Table() {
  final table = List<int>.filled(256, 0);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) == 1 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table[n] = c & 0xFFFFFFFF;
  }
  return table;
}

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final b in bytes) {
    crc = (crc >>> 8) ^ _crc32Table[(crc ^ b) & 0xFF];
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

/// 构造一个完整 PNG chunk：4 字节长度(大端) + 4 字节类型 + data +
/// 4 字节 CRC32（CRC 对 type + data 计算）。
List<int> _pngChunk(String type, List<int> data) {
  final typeBytes = utf8.encode(type);
  final len = data.length;
  final crc = _crc32(<int>[...typeBytes, ...data]);
  return <int>[
    (len >>> 24) & 0xFF,
    (len >>> 16) & 0xFF,
    (len >>> 8) & 0xFF,
    len & 0xFF,
    ...typeBytes,
    ...data,
    (crc >>> 24) & 0xFF,
    (crc >>> 16) & 0xFF,
    (crc >>> 8) & 0xFF,
    crc & 0xFF,
  ];
}

/// 最小合法 1x1 全透明 RGBA PNG：签名 + IHDR + IDAT + IEND，各 chunk CRC 正确。
/// 用作 `exportTavernPng` 的默认底图与异常兜底。
List<int> _minimalPng() {
  final ihdr = <int>[
    0, 0, 0, 1, // width = 1
    0, 0, 0, 1, // height = 1
    8, // bit depth
    6, // color type = RGBA
    0, // compression
    0, // filter
    0, // interlace
  ];
  // 单行像素：filter byte(0) + RGBA(0,0,0,0)，zlib 压缩后作为 IDAT 数据。
  final idatData = ZLibCodec().encode(<int>[0, 0, 0, 0, 0]);
  return <int>[
    ...TavernCard._pngSig,
    ..._pngChunk('IHDR', ihdr),
    ..._pngChunk('IDAT', idatData),
    ..._pngChunk('IEND', <int>[]),
  ];
}

/// 返回 IEND chunk 的起始偏移（用于在其之前插入 tEXt）；签名不匹配、
/// chunk 越界或找不到 IEND 时返回 -1。
int _iendOffset(List<int> bytes) {
  if (bytes.length < 8) return -1;
  for (var i = 0; i < 8; i++) {
    if (bytes[i] != TavernCard._pngSig[i]) return -1;
  }
  var offset = 8;
  while (offset + 8 <= bytes.length) {
    final len = TavernCard._u32(bytes, offset);
    final type = TavernCard._type4(bytes, offset + 4);
    if (type == 'IEND') return offset;
    final next = offset + 8 + len + 4;
    if (next > bytes.length) return -1;
    offset = next;
  }
  return -1;
}

/// 把角色卡内嵌进 PNG：在 IEND 之前插入一个 `tEXt` chunk，keyword = 'chara'，
/// text = base64(utf8(json(card)))。这里用 `TavernCard.toJson()` 输出 V2 结构，
/// 即等价于 `toTavernV2Map()`（本类未定义该方法）。
///
/// [basePng] 为 null 时生成最小合法 1x1 透明 PNG；非 null 时保留原图全部
/// chunk 顺序，仅在 IEND 前插入 tEXt。任何异常 / 无合法 IEND 都兜底返回
/// 最小 1x1 PNG，绝不抛。
Uint8List exportTavernPng(TavernCard card, {List<int>? basePng}) {
  try {
    final jsonText = jsonEncode(card.toJson());
    final b64 = base64Encode(utf8.encode(jsonText));
    final textData = <int>[
      ...utf8.encode('chara'),
      0,
      ...utf8.encode(b64),
    ];
    final charaChunk = _pngChunk('tEXt', textData);

    final base = basePng == null ? _minimalPng() : List<int>.from(basePng);
    final insertAt = _iendOffset(base);
    if (insertAt < 0) {
      return Uint8List.fromList(_minimalPng());
    }
    return Uint8List.fromList(<int>[
      ...base.sublist(0, insertAt),
      ...charaChunk,
      ...base.sublist(insertAt),
    ]);
  } catch (_) {
    return Uint8List.fromList(_minimalPng());
  }
}

/// 读取卡片里的世界书，统一成 `{'entries': [...]}`。
/// 支持 Tavern 的 `character_book` 与自定义 `lorebook`（data 或根层、直接
/// 字段或 entries 列表），每个 entry 规范为含 keys(List) / content / order /
/// enabled 的 Map 并保留其余字段。字段缺失或类型异常返回 `{'entries': []}`，绝不抛。
Map<String, dynamic> parseLorebookFromCard(TavernCard card) {
  try {
    final json = card.toJson();
    final data = json['data'] is Map
        ? Map<String, dynamic>.from(json['data'] as Map)
        : <String, dynamic>{};

    dynamic raw;
    for (final candidate in <dynamic>[
      data['character_book'],
      data['lorebook'],
      json['character_book'],
      json['lorebook'],
      card.dataExtras['character_book'],
      card.dataExtras['lorebook'],
      card.rootExtras['character_book'],
      card.rootExtras['lorebook'],
    ]) {
      if (candidate != null) {
        raw = candidate;
        break;
      }
    }

    final List<dynamic> source;
    if (raw is Map) {
      source = raw['entries'] is List
          ? List<dynamic>.from(raw['entries'] as List)
          : <dynamic>[];
    } else if (raw is List) {
      source = List<dynamic>.from(raw);
    } else {
      return <String, dynamic>{'entries': <Map<String, dynamic>>[]};
    }

    return <String, dynamic>{
      'entries': source.map(_normalizeLoreEntry).toList(),
    };
  } catch (_) {
    return <String, dynamic>{'entries': <Map<String, dynamic>>[]};
  }
}

Map<String, dynamic> _normalizeLoreEntry(dynamic e) {
  final m = e is Map
      ? Map<String, dynamic>.from(e)
      : <String, dynamic>{};
  final keyRaw = m['keys'];
  final List<String> keys;
  if (keyRaw is List) {
    keys = keyRaw.map((k) => k.toString()).toList();
  } else if (keyRaw is String) {
    keys = keyRaw
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  } else {
    keys = <String>[];
  }
  return <String, dynamic>{
    ...m,
    'keys': keys,
    'content': (m['content'] ?? '').toString(),
    'order': _asInt(m['order']),
    'enabled': _asBool(m['enabled'], fallback: true),
    'constant': _asBool(m['constant'], fallback: false),
  };
}

int _asInt(dynamic v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? 0;
  return 0;
}

bool _asBool(dynamic v, {required bool fallback}) {
  if (v == null) return fallback;
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.toLowerCase().trim();
    if (s == 'true' || s == '1' || s == 'yes') return true;
    if (s == 'false' || s == '0' || s == 'no' || s.isEmpty) return false;
  }
  return fallback;
}

/// 返回卡片绑定的模型 / 记忆空间 / 工具包 / Skills / MCP / temperature。
/// 依次从 `extensions.agn_bindings`、`bindings`、`character_bindings`、
/// `extensions` 及 data / root 自定义字段读取；缺项给空值（字符串 ''、列表
/// []、temperature null）。绝不抛。
Map<String, dynamic> characterBindingsOf(TavernCard card) {
  try {
    final dataExtras = card.dataExtras;
    final rootExtras = card.rootExtras;
    final ext = dataExtras['extensions'];
    final rext = rootExtras['extensions'];

    final sources = <Map<String, dynamic>>[];
    if (ext is Map) sources.add(Map<String, dynamic>.from(ext));
    if (rext is Map) sources.add(Map<String, dynamic>.from(rext));
    sources.add(Map<String, dynamic>.from(dataExtras));
    sources.add(Map<String, dynamic>.from(rootExtras));

    // 嵌套绑定容器优先级最高。
    final ordered = <Map<String, dynamic>>[];
    for (final s in sources) {
      for (final k in <String>[
        'agn_bindings',
        'bindings',
        'character_bindings',
      ]) {
        final v = s[k];
        if (v is Map) ordered.add(Map<String, dynamic>.from(v));
      }
    }
    ordered.addAll(sources);

    String pickString(String key) {
      for (final s in ordered) {
        final v = s[key];
        if (v != null) return v.toString();
      }
      return '';
    }

    List<String> pickList(String key) {
      for (final s in ordered) {
        final v = s[key];
        if (v is List) return v.map((e) => e.toString()).toList();
        if (v is String && v.trim().isNotEmpty) {
          return v
              .split(',')
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();
        }
      }
      return <String>[];
    }

    double? pickNum(String key) {
      for (final s in ordered) {
        final v = s[key];
        if (v is num) return v.toDouble();
        if (v is String) {
          final d = double.tryParse(v.trim());
          if (d != null) return d;
        }
      }
      return null;
    }

    return <String, dynamic>{
      'model': pickString('model'),
      'memory_space': pickString('memory_space'),
      'tool_pack': pickString('tool_pack'),
      'skills': pickList('skills'),
      'mcp_servers': pickList('mcp_servers'),
      'temperature': pickNum('temperature'),
    };
  } catch (_) {
    return <String, dynamic>{
      'model': '',
      'memory_space': '',
      'tool_pack': '',
      'skills': <String>[],
      'mcp_servers': <String>[],
      'temperature': null,
    };
  }
}

/// 返回带绑定字段的新卡（不改原卡）。通过 `fromJson(toJson())` 克隆，
/// 再在新的 `extensions.agn_bindings` 命名空间写入绑定，避免触碰原卡对象。
TavernCard withBindings(TavernCard card, Map<String, dynamic> bindings) {
  final clone = TavernCard.fromJson(card.toJson());
  final b = <String, dynamic>{
    'model': (bindings['model'] ?? '').toString(),
    'memory_space': (bindings['memory_space'] ?? '').toString(),
    'tool_pack': (bindings['tool_pack'] ?? '').toString(),
    'skills': bindings['skills'] is List
        ? (bindings['skills'] as List).map((e) => e.toString()).toList()
        : <String>[],
    'mcp_servers': bindings['mcp_servers'] is List
        ? (bindings['mcp_servers'] as List).map((e) => e.toString()).toList()
        : <String>[],
    'temperature': bindings['temperature'],
  };
  final existing = clone.dataExtras['extensions'];
  final next = existing is Map
      ? Map<String, dynamic>.from(existing)
      : <String, dynamic>{};
  next[_kBindingsKey] = b;
  clone.dataExtras['extensions'] = next;
  return clone;
}
