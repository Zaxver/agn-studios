// v5 审计批：P1-21 图片支持推导（前端）。
//
// agn_api.dart ModelInfo.supportsImages 此前硬编码 true——纯文本模型
// 在选择器也显示可发图。本批按模型配置推导：
//   input_types 含 'image' 或旧 vision 开关 == true。
@Timeout(Duration(seconds: 240))
library;
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final api = File('lib/services/agn_api.dart').readAsStringSync();

  group('P1-21 supportsImages 推导', () {
    test('不再硬编码 true', () {
      expect(api.contains('supportsImages: true,'), isFalse);
    });
    test('按 input_types / vision 推导', () {
      expect(api.contains(r"?.contains('image')"), isTrue);
      expect(api.contains(r"(m['vision'] == true)"), isTrue);
    });
  });
}