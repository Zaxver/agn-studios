/// v4 需求清单 13-D（第一百零五批）：聊天背景自定义图片——纯函数/无 UI 层。
///
/// 职责（全部为可独立单测的纯逻辑，不碰 Widget 树）：
/// - 配置键常量（`general.chat_bg_path` / `general.chat_bg_dim`）
/// - 蒙层强度归一化（负数/超界/非法值一律回退默认 0.3）
/// - 背景文件路径解析 + 存在性判定（文件被手动删除 → 视为无背景，零变化）
/// - 蒙层颜色计算（dim → 黑色半透明）
/// - 相册临时文件的落盘命名 + 拷贝（防相册原图被清理后失效）
///
/// 存储约定（与角色卡头像 `dataDirPath/avatars/` 同构）：
///   <dataDirPath>/chat_bg/bg<epochMs>.<ext>
/// 配置里只存相对路径 `chat_bg/bg<epochMs>.<ext>`，渲染时拼 dataDirPath，
/// 这样配置导出到另一台设备后仍然可用（与头像 avatar 字段同口径）。
library;

import 'dart:io';
import 'package:flutter/painting.dart';

class ChatBg {
  ChatBg._();

  /// 配置键：背景图相对路径（空串 = 无背景，恢复默认即写空串）。
  static const String pathKey = 'chat_bg_path';

  /// 配置键：暗化蒙层强度。
  static const String dimKey = 'chat_bg_dim';

  /// 蒙层默认强度：0.3（既能压暗花哨图片，又不至于让背景糊成一片）。
  static const double defaultDim = 0.3;

  /// 蒙层强度允许区间（滑条范围；超出区间的值视为非法 → 回退默认）。
  static const double minDim = 0.0;
  static const double maxDim = 0.8;

  /// 应用持久目录下的背景图子目录名。
  static const String dirName = 'chat_bg';

  /// 蒙层强度归一化。
  ///
  /// 规格要求「负数/超界回退默认」：任何非数字、NaN、无穷、越界值一律返回
  /// [defaultDim]，绝不夹到边界（避免脏配置把背景弄成全黑或全亮）。
  static double clampDim(dynamic raw) {
    final double? v = switch (raw) {
      num n => n.toDouble(),
      String s => double.tryParse(s.trim()),
      _ => null,
    };
    if (v == null || v.isNaN || v.isInfinite) return defaultDim;
    if (v < minDim || v > maxDim) return defaultDim;
    return v;
  }

  /// 蒙层颜色：dim → 黑色半透明（0.0 = 完全透明，0.8 = 重度压暗）。
  static Color dimColor(double dim) =>
      Color.fromRGBO(0, 0, 0, clampDim(dim));

  /// 相对路径归一化：空白/null/含上跳段（`..`）一律视为无效 → null。
  static String? normalizeRelPath(dynamic raw) {
    if (raw is! String) return null;
    final s = raw.trim();
    if (s.isEmpty) return null;
    if (s.split(RegExp(r'[/\\]')).contains('..')) return null;
    return s;
  }

  /// 解析背景图绝对路径对应的 [File]；无有效配置/dataDir 缺失 → null。
  static File? resolveFile(String? dataDir, dynamic rawRel) {
    final rel = normalizeRelPath(rawRel);
    if (rel == null) return null;
    final dir = (dataDir ?? '').trim();
    if (dir.isEmpty) return null;
    // 绝对路径原样使用（兼容用户手工写入的绝对路径配置）。
    final abs = rel.startsWith('/') ? rel : '$dir/$rel';
    return File(abs);
  }

  /// 是否存在可用的背景图（配置非空 + 文件存在 + 非空文件）。
  ///
  /// 文件被手动删除/被清理后返回 false —— 聊天界面按「无背景」渲染，
  /// 与改动前零差异（不会黑屏，也不会报错弹窗）。
  static bool hasBackground(String? dataDir, dynamic rawRel) {
    final f = resolveFile(dataDir, rawRel);
    if (f == null) return false;
    try {
      return f.existsSync() && f.lengthSync() > 0;
    } catch (_) {
      return false;
    }
  }

  /// 从原始文件名/路径推断扩展名（无扩展名 → jpg）。
  static String extensionOf(String? original) {
    final s = (original ?? '').trim();
    final base = s.split(RegExp(r'[/\\]')).last;
    final dot = base.lastIndexOf('.');
    if (dot <= 0 || dot == base.length - 1) return 'jpg';
    final ext = base.substring(dot + 1).toLowerCase();
    return RegExp(r'^[a-z0-9]{1,5}$').hasMatch(ext) ? ext : 'jpg';
  }

  /// 落盘文件名：bg<epochMs>.<ext>（时间戳防覆盖，与头像 pa<ts>.<ext> 同构）。
  static String copyFileName(String? original, {int? epochMs}) =>
      'bg${epochMs ?? DateTime.now().millisecondsSinceEpoch}'
      '.${extensionOf(original)}';

  /// 把相册临时文件拷贝进应用持久目录，返回相对路径（`chat_bg/<name>`）。
  ///
  /// 相册授权得到的临时路径随时可能被系统清理，必须在选中时立刻落盘。
  static Future<String> copyInto(
    File src,
    Directory destDir, {
    int? epochMs,
    String? originalName,
  }) async {
    if (!destDir.existsSync()) destDir.createSync(recursive: true);
    final name = copyFileName(originalName ?? src.path, epochMs: epochMs);
    await src.copy('${destDir.path}/$name');
    return '$dirName/$name';
  }
}
