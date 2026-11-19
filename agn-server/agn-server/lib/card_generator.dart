// v1.4.30 · P2 A-9 角色卡 AI 生成（纯逻辑层：结构化 prompt + 输出解析/校验）。
// 不联网、不调用上游、不伪造任何 AI 生成内容；真上游调用由 api_v1430 负责
// （无 Key 如实 503）。本文件仅提供 prompt 构建与模型输出的解析 / 校验。
library;

import 'dart:convert' show jsonDecode;
import 'version.dart';

const String _version = agnSoftwareVersion;
const int _maxFieldChars = 8000;

const List<String> _requiredFields = <String>[
  'name',
  'description',
  'persona',
  'first_message',
];

const Set<String> _knownFields = <String>{
  'name',
  'description',
  'persona',
  'first_message',
  'tags',
  'scenario',
  'example_dialogue',
};

/// 期望的 JSON 字段说明（JSON-Schema 风格）；每次调用返回新实例。
Map<String, dynamic> _schema() => <String, dynamic>{
      'type': 'object',
      'required': <String>['name', 'description', 'persona', 'first_message'],
      'properties': <String, dynamic>{
        'name': <String, dynamic>{'type': 'string', 'minLength': 1},
        'description': <String, dynamic>{'type': 'string', 'minLength': 1},
        'persona': <String, dynamic>{'type': 'string', 'minLength': 1},
        'first_message': <String, dynamic>{'type': 'string', 'minLength': 1},
        'tags': <String, dynamic>{
          'type': 'array',
          'items': <String, dynamic>{'type': 'string'},
        },
        'scenario': <String, dynamic>{'type': 'string'},
        'example_dialogue': <String, dynamic>{'type': 'string'},
      },
      'maxStringLength': _maxFieldChars,
      'additionalProperties': true,
    };

/// 返回 {system, user, schema, version:agnSoftwareVersion}。
/// lang=='en' 时系统/用户提示用英文，其余（含默认 'zh'）用中文。
Map<String, dynamic> buildCardGenPrompt(String userIdea, {String lang = 'zh'}) {
  final english = lang.toLowerCase() == 'en';
  final system = english
      ? 'You are a character-card design assistant. Output ONLY one JSON object, '
          'with no prose and no code fences. Required non-empty string fields: '
          'name, description, persona, first_message. Optional fields: tags '
          '(array of strings), scenario, example_dialogue. Keep every string '
          'under $_maxFieldChars characters. Do not fabricate upstream content.'
      : '你是一个角色卡设计助手。请仅输出一个 JSON 对象，不要输出多余说明或代码围栏。'
          '必填且非空的字符串字段：name、description、persona、first_message；'
          '可选字段：tags（字符串数组）、scenario、example_dialogue。'
          '每个字符串字段不超过 $_maxFieldChars 字符，不得编造内容。';
  final user = english
      ? 'Generate a character card from this idea:\n$userIdea'
      : '请根据以下创意生成角色卡：\n$userIdea';
  return <String, dynamic>{
    'system': system,
    'user': user,
    'schema': _schema(),
    'version': _version,
  };
}

class _Extracted {
  _Extracted(this.value, this.start, this.end);

  final Map<String, dynamic> value;
  final int start;
  final int end;
}

class _Normalized {
  _Normalized(this.value, this.warnings);

  final Map<String, dynamic> value;
  final List<String> warnings;
}

/// 从 raw 中提取首个可解析为 JSON 对象的子串：
/// 按 '{' 起点逐一做平衡扫描（跳过字符串内的花括号 / 转义引号），
/// 兼容嵌套对象、```json 围栏、前后空白与夹杂说明文字。
_Extracted? _extractObject(String raw) {
  for (var start = 0; start < raw.length; start++) {
    if (raw.codeUnitAt(start) != 0x7B) continue; // '{'
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = start; i < raw.length; i++) {
      final c = raw.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == 0x5C) {
          escaped = true;
        } else if (c == 0x22) {
          inString = false;
        }
        continue;
      }
      if (c == 0x22) {
        inString = true;
      } else if (c == 0x7B) {
        depth += 1;
      } else if (c == 0x7D) {
        depth -= 1;
        if (depth == 0) {
          final candidate = raw.substring(start, i + 1);
          Object? decoded;
          try {
            decoded = jsonDecode(candidate);
          } catch (_) {
            decoded = null;
          }
          if (decoded is Map) {
            return _Extracted(
                Map<String, dynamic>.from(decoded), start, i + 1);
          }
          break; // 该起点不是合法对象，尝试下一个 '{'。
        }
      }
    }
  }
  return null;
}

/// 规范化：已知字符串字段 trim、tags 元素 trim、未知键原样保留并列入 warnings。
/// 不补任何缺失字段、不编造值（不伪造）。
_Normalized _normalizeCard(Map<String, dynamic> raw) {
  final value = <String, dynamic>{};
  final warnings = <String>[];
  raw.forEach((key, v) {
    if (!_knownFields.contains(key)) {
      warnings.add('未知字段已保留: $key');
      value[key] = v;
      return;
    }
    if (key == 'tags') {
      if (v is List) {
        value[key] = v.map((dynamic e) => e is String ? e.trim() : e).toList();
      } else {
        value[key] = v;
      }
      return;
    }
    value[key] = v is String ? v.trim() : v;
  });
  return _Normalized(value, warnings);
}

/// 严格解析模型输出：成功 {ok:true, card:<规范化 Map>, warnings:[...]}，
/// 失败 {ok:false, error}。是否齐备必填字段由 validateCard 负责，此处不做判定。
Map<String, dynamic> parseCardDraft(String raw) {
  if (raw.trim().isEmpty) {
    return <String, dynamic>{'ok': false, 'error': '输入为空'};
  }
  final found = _extractObject(raw);
  if (found == null) {
    return <String, dynamic>{'ok': false, 'error': '未找到合法的 JSON 对象'};
  }
  final normalized = _normalizeCard(found.value);
  final warnings = <String>[...normalized.warnings];
  if (raw.contains('```')) {
    warnings.add('已剥离代码围栏');
  }
  final before = raw.substring(0, found.start);
  final after = raw.substring(found.end);
  final outside =
      (before + after).replaceAll(RegExp(r'```[a-zA-Z]*'), '').trim();
  if (outside.isNotEmpty) {
    warnings.add('已忽略 JSON 对象外的说明文字');
  }
  return <String, dynamic>{
    'ok': true,
    'card': normalized.value,
    'warnings': warnings,
  };
}

/// 校验角色卡：返回 {ok, errors:[...], normalized:<Map>, warnings:[...]}。
/// 必填字段非空字符串、可选字段类型、>8000 字符报错；未知键保留但列入 warnings。
Map<String, dynamic> validateCard(Map<String, dynamic> card) {
  final normalized = _normalizeCard(card);
  final value = normalized.value;
  final errors = <String>[];

  for (final field in _requiredFields) {
    final v = value[field];
    if (v == null) {
      errors.add('缺少必填字段: $field');
    } else if (v is! String || v.isEmpty) {
      errors.add('字段 $field 必须是非空字符串');
    }
  }

  for (final field in const <String>['scenario', 'example_dialogue']) {
    final v = value[field];
    if (v != null && v is! String) {
      errors.add('字段 $field 必须是字符串');
    }
  }

  final tags = value['tags'];
  if (tags != null) {
    if (tags is! List) {
      errors.add('字段 tags 必须是字符串列表');
    } else if (tags.any((dynamic e) => e is! String)) {
      errors.add('字段 tags 必须是字符串列表');
    }
  }

  value.forEach((key, dynamic v) {
    if (v is String && v.length > _maxFieldChars) {
      errors.add('字段 $key 超过 $_maxFieldChars 字符');
    }
  });

  return <String, dynamic>{
    'ok': errors.isEmpty,
    'errors': errors,
    'normalized': value,
    'warnings': normalized.warnings,
  };
}
