// v3 报告不完整#24（第六十八批）：QR 扫码导入 Provider 前端回归。
//
// parseQrScanOutput 是 qr_scan_local 桥接 output → 码文本列表的唯一
// 解析点，纯函数直测（无 UI / 无真实桥接，避免 fake-async 挂起坑）：
//   Kotlin 侧 MainActivity 用 org.json.JSONArray 编码
//   [{value, format, rect:{left,top,right,bottom}}]，此处验证：
//   ① 正常多码全部提取 ② 非法 JSON / 非 List 如实返回空（不抛异常）
//   ③ value 缺失/空串过滤 ④ rect 字段不影响 value 提取。
// 真机扫码链路（MLKit 激活、相机）归 K4 清单核验。
library;
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/widgets/qr_scan_sheet.dart';

void main() {
  test('F1 正常 JSON 数组：多码 value 全部按序提取', () {
    const output =
        '[{"value":"sk-abc123","format":"QR_CODE","rect":{"left":1,"top":2,"right":30,"bottom":30}},'
        '{"value":"https://gitee.com/example","format":"DATA_MATRIX","rect":{"left":5,"top":6,"right":80,"bottom":80}}]';
    final values = parseQrScanOutput(output);
    expect(values, ['sk-abc123', 'https://gitee.com/example']);
  });

  test('F2 非法 JSON 如实返回空列表（不抛异常）', () {
    expect(parseQrScanOutput('not-json'), const <String>[]);
    expect(parseQrScanOutput(''), const <String>[]);
    expect(parseQrScanOutput('[broken'), const <String>[]);
  });

  test('F3 非 List 输出（对象/字符串/数字）如实返回空', () {
    expect(parseQrScanOutput('{"value":"x"}'), const <String>[]);
    expect(parseQrScanOutput('"plain"'), const <String>[]);
    expect(parseQrScanOutput('123'), const <String>[]);
  });

  test('F4 value 缺失或空串被过滤，不产出空条目', () {
    const output =
        '[{"format":"QR_CODE"},{"value":"","format":"QR_CODE"},{"value":"ok","format":"QR_CODE"}]';
    expect(parseQrScanOutput(output), ['ok']);
  });

  test('F5 空数组（Kotlin found=false 不会走此路径，但需健壮）', () {
    expect(parseQrScanOutput('[]'), const <String>[]);
  });
}
