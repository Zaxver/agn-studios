// v1.4.28：把「仅可复制文本」升级为后端 Rust QR 引擎生成的真实二维码。
// 二维码矩阵来自 /api/qr/matrix（通过注入的 getter 获取，不自己发 HTTP）；
// API 失败 / 无网络 / 返回非法矩阵时如实降级为可复制文本，绝不伪造二维码图片。
// 保留 sanitizeShareText 纯函数（签名 / 行为不变，已有测试依赖）。
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_strings.dart' show AgnStrings;
import '../l10n/app_strings_extra.dart' show toolsTr;
import 'qr_code_view.dart';

/// 归一化键名后判断是否命中敏感词（大小写不敏感，忽略 _ - . 与空格）。
bool _isSensitiveKey(String raw) {
  final k = raw.toLowerCase().replaceAll(RegExp(r'[_\-.\s]'), '');
  if (k.isEmpty) return false;
  for (final token in const <String>[
    'apikey',
    'token',
    'password',
    'passwd',
    'pwd',
    'secret',
    'credential',
    'authorization',
    'bearer',
    'privatekey',
    'accesskey',
  ]) {
    if (k.contains(token)) return true;
  }
  return false;
}

/// 扫描文本中是否存在「敏感键 = 值」或「敏感键 : 值」形态。
bool _containsSensitive(String raw) {
  // 允许键名被引号包围（JSON 的 "api_key": 形态）或裸写（API_KEY= 形态）。
  final re = RegExp(r'''["']?([\w.\-]+)["']?\s*[=:]\s*\S''',
      caseSensitive: false);
  for (final m in re.allMatches(raw)) {
    if (_isSensitiveKey(m.group(1)!)) return true;
  }
  return false;
}

/// 递归剔除 Map / List 中命中敏感词的键（值一并移除）。
dynamic _stripSecrets(dynamic value) {
  if (value is Map) {
    final out = <String, dynamic>{};
    value.forEach((dynamic k, dynamic v) {
      final key = k.toString();
      if (_isSensitiveKey(key)) return;
      out[key] = _stripSecrets(v);
    });
    return out;
  }
  if (value is List) return value.map(_stripSecrets).toList();
  return value;
}

/// 剔除 `api_key` / `token` / `password` / `secret` 等敏感键值（大小写不敏感）。
///
/// - 合法 JSON 对象/数组：递归删除敏感键，保留其余字段；
/// - `KEY=VALUE` / `KEY: VALUE` 行：整行替换为 `[REDACTED]`（键与值都不残留）；
/// - 无敏感字段时原样返回，不改写文本；
/// - 全程不抛异常，非法 JSON 退化成逐行处理。
String sanitizeShareText(String raw) {
  if (raw.isEmpty || !_containsSensitive(raw)) return raw;
  final trimmed = raw.trim();
  if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
      (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
    try {
      return jsonEncode(_stripSecrets(jsonDecode(trimmed)));
    } catch (_) {
      // 退化到逐行处理，下面继续。
    }
  }
  final out = <String>[];
  for (final line in raw.split(RegExp(r'\r\n|\n|\r'))) {
    out.add(_containsSensitive(line) ? '[REDACTED]' : line);
  }
  return out.join('\n').trimRight();
}

// v1.4.28 新增的诚实标注（不引入 / 不改动 l10n 字典）。
const String _kQrScopeNote =
    '二维码由后端 Rust QR 引擎生成；接口不可用或返回非法矩阵时，如实降级为可复制文本，绝不伪造二维码图片';
const String _kQrLoading = '二维码不可用：正在获取二维码矩阵…';
const String _kQrFailed =
    '二维码不可用：二维码矩阵接口不可用或未返回合法数据，已降级为可复制文本';

/// 通过注入的 [getter] 请求 `/api/qr/matrix?text=<urlEncoded>`，并用
/// [validateQrResponse] 校验；任何失败（含 getter 抛异常、ok:false、结构非法）
/// 一律返回 null，绝不抛异常、绝不伪造矩阵。
Future<Map<String, dynamic>?> fetchQrMatrix(
  String text, {
  required Future<Map<String, dynamic>> Function(String path) getter,
}) async {
  try {
    final path = '/api/qr/matrix?text=${Uri.encodeQueryComponent(text)}';
    final json = await getter(path);
    return validateQrResponse(json);
  } catch (_) {
    return null;
  }
}

/// 分享面板：成功时显示真实 [QrCodeView]，失败 / 加载中明确标注「二维码不可用」，
/// 并始终保留「复制文本」按钮；敏感字段先经 [sanitizeShareText] 过滤。
/// 绝不显示假二维码。
class QrShareSheet extends StatelessWidget {
  const QrShareSheet({
    super.key,
    required this.text,
    required this.getter,
    this.title,
  });

  final String text;
  final Future<Map<String, dynamic>> Function(String path) getter;
  final String? title;

  String tr(String key) => toolsTr(key, AgnStrings.locale);

  @override
  Widget build(BuildContext context) {
    final safe = sanitizeShareText(text);
    final filtered = safe != text;
    final future = fetchQrMatrix(safe, getter: getter);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(title ?? tr('tools_share_title'),
                style: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text(_kQrScopeNote,
                style: TextStyle(fontSize: 12, color: Colors.orange[800])),
            if (filtered) ...<Widget>[
              const SizedBox(height: 4),
              Text(tr('tools_sanitized'),
                  style: TextStyle(fontSize: 12, color: Colors.green[700])),
            ],
            const SizedBox(height: 12),
            FutureBuilder<Map<String, dynamic>?>(
              future: future,
              builder: (BuildContext context,
                  AsyncSnapshot<Map<String, dynamic>?> snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return _unavailable(_kQrLoading);
                }
                final data = snapshot.data;
                if (snapshot.hasError || data == null) {
                  return _unavailable(_kQrFailed);
                }
                final raw = data['modules'];
                if (raw is! List) return _unavailable(_kQrFailed);
                final modules = raw
                    .map<List<int>>((dynamic row) => (row as List).cast<int>())
                    .toList();
                return Center(child: QrCodeView(modules: modules));
              },
            ),
            const SizedBox(height: 12),
            Text(tr('tools_share_text'),
                style: const TextStyle(
                    fontSize: 12, fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                border: Border.all(color: Colors.grey),
                borderRadius: BorderRadius.circular(6),
              ),
              child: SelectableText(
                safe,
                style: const TextStyle(
                    fontSize: 12, fontFamily: 'monospace'),
              ),
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: () async {
                // 在 await 之前取 messenger，避免跨异步间隙使用 BuildContext。
                final messenger = ScaffoldMessenger.of(context);
                await Clipboard.setData(ClipboardData(text: safe));
                messenger.showSnackBar(
                  SnackBar(content: Text(tr('tools_copied'))),
                );
              },
              icon: const Icon(Icons.copy),
              label: Text(tr('tools_copy')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _unavailable(String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.orange),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(message,
          style: TextStyle(fontSize: 12, color: Colors.orange[800])),
    );
  }
}
