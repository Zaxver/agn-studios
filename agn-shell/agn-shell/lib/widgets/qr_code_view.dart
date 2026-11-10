// v1.4.28 新增：按后端 Rust QR 引擎返回的 modules 矩阵绘制真实二维码。
// 不引入任何 QR 编码库；矩阵由后端 /api/qr/matrix 提供，前端只负责绘制。
// 空 / 非法矩阵安全：只画白底，绝不伪造二维码图片。
library;

import 'package:flutter/material.dart';

/// 校验 /api/qr/matrix 响应结构：
/// `{ok:true, size:N, modules:[[0/1,...],...]}`，且 size 与矩阵尺寸自洽。
/// 任何不合法（含 ok:false / 非 0|1 值 / 尺寸不符）一律返回 null，
/// 防止绘制错位或越界崩溃；合法时返回归一化后的 `{ok,size,modules}`。
Map<String, dynamic>? validateQrResponse(dynamic json) {
  if (json is! Map) return null;
  if (json['ok'] != true) return null;
  final size = json['size'];
  if (size is! int || size <= 0) return null;
  final modules = json['modules'];
  if (modules is! List || modules.length != size) return null;
  for (final row in modules) {
    if (row is! List || row.length != size) return null;
    for (final v in row) {
      if (v is! int || (v != 0 && v != 1)) return null;
    }
  }
  return <String, dynamic>{
    'ok': true,
    'size': size,
    'modules': modules
        .map<List<int>>((dynamic row) => (row as List).cast<int>())
        .toList(),
  };
}

/// 按 [modules] 画黑色方块（含 [quietZone] 白边）的真实二维码 Painter。
class QrPainter extends CustomPainter {
  QrPainter(this.modules, {this.quietZone = 4});

  final List<List<int>> modules;
  final int quietZone;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
        Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF));
    if (modules.isEmpty) return;
    final n = modules.length;
    final q = quietZone < 0 ? 0 : quietZone;
    final total = n + q * 2;
    if (total <= 0) return;
    final side = size.width < size.height ? size.width : size.height;
    final cell = side / total;
    if (cell <= 0 || !cell.isFinite) return;
    final black = Paint()..color = const Color(0xFF000000);
    final used = cell * total;
    final ox = (size.width - used) / 2;
    final oy = (size.height - used) / 2;
    for (var r = 0; r < n; r++) {
      final row = modules[r];
      final cols = row.length < n ? row.length : n;
      for (var c = 0; c < cols; c++) {
        if (row[c] == 1) {
          canvas.drawRect(
            Rect.fromLTWH(
                ox + (c + q) * cell, oy + (r + q) * cell, cell, cell),
            black,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant QrPainter oldDelegate) =>
      !_sameModules(oldDelegate.modules, modules);

  static bool _sameModules(List<List<int>> a, List<List<int>> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var r = 0; r < a.length; r++) {
      final ra = a[r];
      final rb = b[r];
      if (ra.length != rb.length) return false;
      for (var c = 0; c < ra.length; c++) {
        if (ra[c] != rb[c]) return false;
      }
    }
    return true;
  }
}

/// 真实二维码视图：固定 [size] 方形，内部用 [QrPainter] 绘制 [modules]。
class QrCodeView extends StatelessWidget {
  const QrCodeView({
    super.key,
    required this.modules,
    this.size = 220,
    this.quietZone = 4,
  });

  final List<List<int>> modules;
  final double size;
  final int quietZone;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: QrPainter(modules, quietZone: quietZone),
        child: const SizedBox.expand(),
      ),
    );
  }
}
