// v3 审计报告不完整#24（第六十八批）：QR 扫码导入 Provider。
//
// 对标 RikkaHub QRCode.kt + SettingPage 扫码：扫一扫把码内容
// 填进 API Key 添加流程。AGN 已有 QR「生成」分享（qr_share_sheet），
// 本文件补「扫描」导入链路：
//   image_picker 拍照/相册 → 读字节 b64 → SystemChannel.bridge
//   qr_scan_local（Kotlin MlKitQr 全链反射，MLKit barcode-scanning）
//   → 解析码内容列表 → onPicked 回调（调用方预填表单）。
//
// 如实边界：MLKit 未随构建打包 → qr_unavailable 提示手动粘贴；
// 无码 → 如实报「未发现二维码」；码内容非 JSON → 原文返回。
library;
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../l10n/app_strings.dart';
import '../services/system_channel.dart';

/// 解析 qr_scan_local 桥接 output（JSON 数组 [{value, format, rect}]）。
/// 非法输出返回空列表（调用方如实提示）。
List<String> parseQrScanOutput(String output) {
  try {
    final decoded = jsonDecode(output);
    if (decoded is! List) return const <String>[];
    return decoded
        .whereType<Map>()
        .map((m) => (m['value'] ?? '').toString())
        .where((v) => v.isNotEmpty)
        .toList();
  } catch (_) {
    return const <String>[];
  }
}

/// 扫码导入对话框：拍一拍 / 从相册选 → 本地 MLKit 识别 → 返回码内容。
/// 返回 List<String>（全部识别到的码文本）；用户取消返回 null。
Future<List<String>?> showQrScanSheet(BuildContext context) {
  return showDialog<List<String>>(
    context: context,
    builder: (ctx) => const _QrScanDialog(),
  );
}

class _QrScanDialog extends StatefulWidget {
  const _QrScanDialog();
  @override
  State<_QrScanDialog> createState() => _QrScanDialogState();
}

class _QrScanDialogState extends State<_QrScanDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _scan(ImageSource source) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final x = await ImagePicker().pickImage(source: source, imageQuality: 85);
      if (x == null) {
        // 用户取消：关页回 null。
        if (mounted) Navigator.pop(context);
        return;
      }
      final bytes = await File(x.path).readAsBytes();
      if (bytes.isEmpty) {
        setState(() {
          _busy = false;
          _error = tr('图片为空，无法识别');
        });
        return;
      }
      final b64 = base64Encode(bytes);
      final r = await SystemChannel.bridge(
          'qr_scan_local', <String, dynamic>{'b64': b64});
      if (!mounted) return;
      if (r['success'] != true) {
        setState(() {
          _busy = false;
          _error = (r['output'] ?? '').toString().isEmpty
              ? tr('QR 扫描不可用（当前环境无原生通道）')
              : (r['output'] ?? '').toString();
        });
        return;
      }
      final values = parseQrScanOutput((r['output'] ?? '').toString());
      if (values.isEmpty) {
        setState(() {
          _busy = false;
          _error = tr('图中未发现二维码/条码');
        });
        return;
      }
      if (mounted) Navigator.pop(context, values);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr('扫码导入'), style: const TextStyle(fontSize: 15)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            tr('拍摄或选择含二维码的图片，识别后自动填入'),
            style: const TextStyle(fontSize: 12),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: const TextStyle(fontSize: 12)),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => _scan(ImageSource.camera),
          child: Text(tr('拍照')),
        ),
        TextButton(
          onPressed: _busy ? null : () => _scan(ImageSource.gallery),
          child: Text(tr('从相册选择')),
        ),
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
      ],
    );
  }
}