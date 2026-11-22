/// v1.4.34 审计 A2b：额度查询模板（第三十九批，对标 Operit balance_template）。
///
/// 余额没有统一 API：各家中转站/厂商端点与响应结构五花八门（one-api 系
/// /dashboard/billing/subscription、DeepSeek /user/balance、SiliconFlow
/// /v1/user/info……），硬编码无法穷举。本模块提供「模板查任意供应商 Key
/// 余额」的纯函数层：
/// - [jsonPath]：轻量 JSONPath 求值（点分路径 / 数组下标 / 引号键；
///   任何非法输入返回 null，绝不抛异常）；
/// - [buildBalanceRequest]：模板变量替换（url / headers 值 / body 均支持
///   {key} {model} 占位符；url 完整地址优先，缺省时 baseUrl + path 相对拼接）；
/// - [parseBalanceResponse]：jsonDecode + JSONPath 取值（非法 JSON /
///   路径无值 → null，不抛异常）。
///
/// 模板结构（Key 级优先于 Provider 级，均为可选配置，零配置零回归）：
///   {
///     'url':      'https://api.example.com/v1/balance'（完整地址，优先；
///                 不依赖 provider.base，可指向任意独立中转站），
///     'path':     '/v1/xxx'（相对 provider.base 的路径，url 缺省时使用），
///     'method':   'GET'|'POST'（默认 GET），
///     'headers':  {'x-api-key': '{key}'}（默认 Authorization: Bearer {key}
///                 之上追加，同名覆盖），
///     'body':     {'model': '{model}'}（POST 时发送；Map 深插值或字符串），
///     'jsonpath': {
///       'total': '$.data.quota_limit'（总额度路径，必填），
///       'used':  '$.data.quota_used'（已用路径，可选，缺省 0），
///       'unit':  'USD'（字面量）或 '$.data.unit'（取值路径），缺省 USD
///     }
///   }
library;
import 'dart:convert';

/// 轻量 JSONPath 求值。支持：
/// - `$.a.b.c` 点分路径；`$.a[0].b` 数组下标；`$[0].x` 根数组；
/// - `$['a']['b-c']` 单引号键 / `$["a"]["b.c"]` 双引号键（键名含 `-`、`.`
///   等特殊字符时必须用引号形态）。
/// 语义约定：`''`（空路径）→ null；`'$'` → 根对象本身；纯字面量（无任何
/// 定位符，如 `'USD'`）→ null。任何非法输入（类型不匹配 / 数组越界 /
/// 路径不存在 / 解析异常）一律返回 null，**绝不抛异常**。
dynamic jsonPath(dynamic root, String path) {
  try {
    if (path.isEmpty) return null;
    final norm = path.startsWith(r'$') ? path.substring(1) : path;
    if (norm.isEmpty) return root; // '$' → 根
    final tokens = <dynamic>[];
    final re = RegExp(
        '\\.([A-Za-z_][A-Za-z0-9_]*)|\\[(\\d+)\\]|\\[\'([^\']*)\'\\]|\\["([^"]*)"\\]');
    for (final m in re.allMatches(norm)) {
      if (m.group(1) != null) {
        tokens.add(m.group(1)!); // 点键
      } else if (m.group(2) != null) {
        tokens.add(int.parse(m.group(2)!)); // 数组下标
      } else if (m.group(3) != null) {
        tokens.add(m.group(3)!); // 单引号键
      } else if (m.group(4) != null) {
        tokens.add(m.group(4)!); // 双引号键
      }
    }
    if (tokens.isEmpty) return null; // 纯字面量（无定位符）
    dynamic cur = root;
    for (final t in tokens) {
      if (cur == null) return null;
      if (t is int) {
        if (cur is List && t >= 0 && t < cur.length) {
          cur = cur[t];
        } else {
          return null;
        }
      } else if (cur is Map) {
        cur = cur[t];
      } else {
        return null;
      }
    }
    return cur;
  } catch (_) {
    return null;
  }
}

/// 构建余额查询请求（模板变量替换）。返回：
///   {
///     'method':  'GET'|'POST'（大写），
///     'url':     完整地址（已插值；url 完整地址优先，缺省时 baseUrl+path），
///     'headers': 已含默认 Authorization（key 非空时）+ 模板头（同名覆盖），
///     'body':    POST 时已编码的请求体字符串（缺省 ''），GET 时为 null
///   }
///
/// [template]：balance_template 配置（url/path/method/headers/body）。
/// [key]：明文 API Key，{key} 占位符替换源；非空时默认
///        `Authorization: Bearer <key>`。
/// [model]：模型 id，{model} 占位符替换源（可选，缺省空串）。
/// [baseUrl]：provider.base，path 相对拼接源（url 完整地址时忽略，
///            尾斜杠归一）。
Map<String, dynamic> buildBalanceRequest(
  Map template, {
  String key = '',
  String model = '',
  String baseUrl = '',
}) {
  String subst(String v) =>
      v.replaceAll('{key}', key).replaceAll('{model}', model);
  // url 完整地址优先；缺省时 baseUrl + path 相对拼接（batch13 兼容形态）
  final urlTpl = (template['url'] ?? '').toString();
  final pathTpl = (template['path'] ?? '').toString();
  final base = baseUrl.replaceAll(RegExp(r'/$'), '');
  final String url;
  if (urlTpl.isNotEmpty) {
    url = subst(urlTpl);
  } else {
    url = '$base${subst(pathTpl)}';
  }
  final method = (template['method'] ?? 'GET').toString().toUpperCase();
  // 头：默认 Bearer（key 非空时）+ 模板头（同名覆盖）
  final headers = <String, String>{};
  if (key.isNotEmpty) headers['authorization'] = 'Bearer $key';
  final hdrs = template['headers'];
  if (hdrs is Map) {
    hdrs.forEach((k, v) => headers[k.toString()] = subst(v.toString()));
  }
  // 体：POST 时 Map 深插值 → jsonEncode；字符串 → 插值；缺省空串
  String? body;
  if (method == 'POST') {
    final b = template['body'];
    if (b is Map) {
      dynamic deep(dynamic v) {
        if (v is String) return subst(v);
        if (v is Map) {
          return v.map((k, v2) => MapEntry(k.toString(), deep(v2)));
        }
        if (v is List) return v.map(deep).toList();
        return v;
      }
      body = jsonEncode(deep(b));
    } else if (b != null) {
      body = subst(b.toString());
    } else {
      body = '';
    }
  }
  return {'method': method, 'url': url, 'headers': headers, 'body': body};
}

/// 解析余额查询响应：jsonDecode + JSONPath 取值。
/// 非法 JSON / 根为标量 / jsonpath 为空 / 路径无值 → null（不抛异常）。
dynamic parseBalanceResponse(String body, String jsonpath) {
  try {
    if (jsonpath.isEmpty) return null;
    final decoded = jsonDecode(body);
    if (decoded is! Map && decoded is! List) return null;
    return jsonPath(decoded, jsonpath);
  } catch (_) {
    return null;
  }
}
