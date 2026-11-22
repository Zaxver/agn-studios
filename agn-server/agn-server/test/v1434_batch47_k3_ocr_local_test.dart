// v1.4.34 审计 K3（第四十七批）：本地 OCR 引擎测试。
//
// K1：ocr_local schema 注册（required=[name]，描述含 MLKit/回退引导）
// K2：工具名唯一、与 ocr_image/screen_ocr 无冲突
// K3（W6）：ocr_local 成功路径真下发桥接（uploads 图片存在时 b64 透传）
library;
import 'dart:io';
import 'package:agn_server/device_tool_schemas.dart';
import 'package:agn_server/llm.dart';
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  final schemas = deviceToolSchemas();

  Store seedStore() {
    final dir = Directory.systemTemp.createTempSync('agn-k3-ocr-');
    addTearDown(() => dir.deleteSync(recursive: true));
    return Store(dir.path)..seed();
  }

  test('K1 ocr_local schema 注册与描述引导', () {
    final names = schemas.map((s) => s['function']['name']).toList();
    expect(names, contains('ocr_local'));
    final ocr =
        schemas.firstWhere((s) => s['function']['name'] == 'ocr_local');
    expect(ocr['function']['parameters']['required'], ['name'],
        reason: 'name 应为唯一必填参数');
    final desc = ocr['function']['description'] as String;
    expect(desc.contains('MLKit'), isTrue, reason: '应说明本地引擎');
    expect(desc.contains('ocr_image'), isTrue, reason: '应引导失败回退视觉模型');
    expect(desc.contains('零网络'), isTrue, reason: '应说明零网络零 Key 优势');
  });

  test('K2 工具名唯一 + OCR 工具族隔离', () {
    final names = schemas.map((s) => s['function']['name']).toList();
    expect(names.toSet().length, names.length,
        reason: 'deviceToolSchemas 内不重复');
    // OCR 工具族在 deviceToolSchemas 内 2 个：ocr_local（MLKit 本地）/
    // screen_ocr（圈选截图+视觉模型）；ocr_image 是 llm.dart fn 独立注册
    // （与 terminal 同模式），不在 deviceToolSchemas，命名空间天然隔离。
    expect(
        names
            .where((n) => n.startsWith('ocr_') || n == 'screen_ocr')
            .length,
        2);
    expect(names.where((n) => n == 'ocr_image').length, 0,
        reason: 'ocr_image 不在 deviceToolSchemas（llm.dart 独立注册）');
  });

  test('K3(W6) ocr_local 成功路径真下发桥接（b64 透传）', () async {
    final llm = LlmService(seedStore());
    final ws = llm.workspaceDir;
    Directory('$ws/uploads').createSync(recursive: true);
    // 1x1 PNG（合法图片字节，内容不参与本地识别——mock 桥直接返回文本）
    final png = <int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG 魔数
    ];
    File('$ws/uploads/k3_probe.png').writeAsBytesSync(png);
    String? gotTool;
    Map<String, dynamic>? gotArgs;
    llm.bridge = (tool, args) async {
      gotTool = tool;
      gotArgs = args;
      return <String, dynamic>{'success': true, 'output': '本地识别文本'};
    };
    final r = await llm.runToolForTest('ocr_local',
        <String, dynamic>{'name': 'k3_probe.png'});
    expect(gotTool, 'ocr_local', reason: '应真下发到桥接');
    expect((gotArgs?['b64'] ?? '').toString().isNotEmpty, isTrue,
        reason: 'b64 应透传到桥接');
    expect(r['success'], true, reason: '本地 OCR 应成功');
    expect((r['output'] ?? '').toString().contains('本地识别文本'), isTrue);
  });
}