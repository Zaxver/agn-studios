// v1.4.34 审计 B12（第四十六批）：圈选识屏测试。
//
// B1：2 个新工具 schema 注册（deviceToolSchemas 含 screen_pick/screen_ocr）
// B2：描述含权限/用法引导（悬浮窗权限、screen_pick→screen_ocr 配合用法）
// B3：工具名唯一、screen_ 前缀族隔离（screenshot 既有工具不受影响）
library;
import 'package:agn_server/device_tool_schemas.dart';
import 'package:test/test.dart';

void main() {
  final schemas = deviceToolSchemas();

  test('B1 两个新工具 schema 注册', () {
    final names = schemas.map((s) => s['function']['name']).toList();
    expect(names, containsAll(['screen_pick', 'screen_ocr']));
    // screen_pick 全参数可选（无 required）
    final pick = schemas
        .firstWhere((s) => s['function']['name'] == 'screen_pick');
    expect(pick['function']['parameters']['required'], isNull,
        reason: 'screen_pick 无必填参数（timeout_ms 可选）');
    // screen_ocr 全参数可选（区域默认全屏）
    final ocr =
        schemas.firstWhere((s) => s['function']['name'] == 'screen_ocr');
    expect(ocr['function']['parameters']['required'], isNull,
        reason: 'screen_ocr 无必填参数（x/y/w/h/instruction 均可选）');
    expect(
        ocr['function']['parameters']['properties'].containsKey('instruction'),
        isTrue,
        reason: 'instruction 应作为可选参数存在');
  });

  test('B2 工具描述含权限/配合用法引导', () {
    final pick = schemas
        .firstWhere((s) => s['function']['name'] == 'screen_pick');
    final pickDesc = pick['function']['description'] as String;
    expect(pickDesc.contains('悬浮窗权限'), isTrue,
        reason: '应说明悬浮窗权限前提');
    expect(pickDesc.contains('screen_ocr'), isTrue,
        reason: '应引导配合 screen_ocr 使用');

    final ocr =
        schemas.firstWhere((s) => s['function']['name'] == 'screen_ocr');
    final ocrDesc = ocr['function']['description'] as String;
    expect(ocrDesc.contains('screen_pick'), isTrue,
        reason: '应说明典型用法是先 screen_pick 圈选');
    expect(ocrDesc.contains('视觉模型'), isTrue,
        reason: '应说明走视觉模型 OCR');
    expect(ocrDesc.contains('录屏授权'), isTrue,
        reason: '应说明 MediaProjection 权限前提');
  });

  test('B3 工具名唯一 + screen_ 前缀族隔离', () {
    final names = schemas.map((s) => s['function']['name']).toList();
    expect(names.toSet().length, names.length,
        reason: 'deviceToolSchemas 内不重复');
    // screen_ 前缀族恰好 2 个（screenshot 无前缀下划线，不冲突）
    expect(names.where((n) => n.startsWith('screen_')).length, 2);
    expect(names.where((n) => n == 'screenshot').length, 1,
        reason: '既有 screenshot 工具不受影响');
  });
}