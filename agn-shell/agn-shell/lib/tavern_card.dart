/// v1.4.23 角色卡 Tavern JSON / PNG 导入导出 —— 纯 Dart 实现。
///
/// 只依赖 `dart:convert`，不引入第三方包，可在无 widget / 无 Flutter binding
/// 的环境下单独测试。支持 TavernAI / SillyTavern `character_v2`（V2，
/// `{spec, spec_version, data:{...}}`）与旧的 V1 扁平卡。
///
/// PNG 导入：手写 chunk 遍历，读取关键字 `chara` 的 `tEXt` / `iTXt` 文本块
/// （base64 编码的卡片 JSON）。PNG 内嵌导出较复杂，本版只做 `.json` 导出。
library;

import 'dart:convert';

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
  })  : alternateGreetings = alternateGreetings ?? <String>[],
        tags = tags ?? <String>[],
        dataExtras = dataExtras ?? <String, dynamic>{},
        rootExtras = rootExtras ?? <String, dynamic>{};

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
          // 压缩 iTXt（zlib）纯 Dart 无法无依赖解压，给出明确异常
          if (kv.$2) {
            throw TavernCardException(
                'PNG 的 chara 位于压缩 iTXt 块，纯 Dart 实现不支持 zlib 解压');
          }
          chara = kv.$3;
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
}
