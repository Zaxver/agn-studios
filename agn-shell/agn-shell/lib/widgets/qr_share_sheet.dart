// v1.4.27 新增：分享文本面板。
// 项目当前没有 QR 编码库，因此如实提供「可复制文本 + 明确标注」，
// 绝不伪造二维码图片；复制前用 sanitizeShareText 剔除敏感键值。
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_strings.dart' show AgnStrings;
import '../l10n/app_strings_extra.dart' show toolsTr;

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

/// 如实标注的分享面板：不渲染/不伪造二维码图片。
class QrShareSheet extends StatelessWidget {
  const QrShareSheet({
    super.key,
    required this.text,
    this.title,
  });

  final String text;
  final String? title;

  String tr(String key) => toolsTr(key, AgnStrings.locale);

  @override
  Widget build(BuildContext context) {
    final safe = sanitizeShareText(text);
    final filtered = safe != text;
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
            // 明确声明：二维码图像需 QR 编码库，当前只提供可复制文本。
            Text(tr('tools_qr_note'),
                style: TextStyle(fontSize: 12, color: Colors.orange[800])),
            if (filtered) ...<Widget>[
              const SizedBox(height: 4),
              Text(tr('tools_sanitized'),
                  style: TextStyle(fontSize: 12, color: Colors.green[700])),
            ],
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
                safe.isEmpty ? '' : safe,
                style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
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
}
