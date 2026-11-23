// v1.4.34 审计 C1 部分（第五十一批）：后台 Shell 交互式 stdin 测试。
//
// C1A：shell_input schema 注册（required=[id, text]，描述含会话式用法引导）
// C1B：工具名唯一 + shell 族计数（background/input/output/kill 共 4 个）
// C1C：成功路径真下发桥接（id/text 参数原样透传）
// C1D：纯透传语义（缺参校验在 Kotlin 侧，空参数也原样下发）
library;

import 'dart:io';

import 'package:agn_server/device_tool_schemas.dart';
import 'package:agn_server/llm.dart';
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  final schemas = deviceToolSchemas();

  Store seedStore() {
    final dir = Directory.systemTemp.createTempSync('agn-b51-shell-');
    addTearDown(() => dir.deleteSync(recursive: true));
    return Store(dir.path)..seed();
  }

  test('C1A shell_input schema 注册与描述引导', () {
    final names = schemas.map((s) => s['function']['name']).toList();
    expect(names, contains('shell_input'));
    final fn = schemas
        .firstWhere((s) => s['function']['name'] == 'shell_input');
    expect(fn['function']['parameters']['required'], ['id', 'text'],
        reason: 'id + text 均必填');
    final desc = fn['function']['description'] as String;
    expect(desc.contains('stdin'), isTrue,
        reason: '应说明 stdin 写入语义');
    expect(desc.contains('shell_background'), isTrue,
        reason: '应引导先启动会话');
    expect(desc.contains('shell_output'), isTrue,
        reason: '应引导轮询输出');
  });

  test('C1B 工具名唯一 + shell 族计数', () {
    final names = schemas.map((s) => s['function']['name']).toList();
    expect(names.toSet().length, names.length,
        reason: 'deviceToolSchemas 内不重复');
    expect(
        names
            .where((n) => n.startsWith('shell_'))
            .toSet()
            .containsAll(['shell_background', 'shell_input', 'shell_output',
                'shell_kill']),
        isTrue,
        reason: 'shell 族 4 件套齐全');
    expect(names.where((n) => n.startsWith('shell_')).length, 4,
        reason: 'shell 族恰好 4 个');
  });

  test('C1C 成功路径真下发桥接（id/text 原样透传）', () async {
    final llm = LlmService(seedStore());
    String? gotTool;
    Map<String, dynamic>? gotArgs;
    llm.bridge = (tool, args) async {
      gotTool = tool;
      gotArgs = args;
      return <String, dynamic>{'success': true, 'output': '已写入 stdin'};
    };
    final r = await llm.runToolForTest('shell_input',
        <String, dynamic>{'id': 'b51-0001', 'text': 'print(1+1)'});
    expect(gotTool, 'shell_input', reason: '应真下发到桥接');
    expect(gotArgs?['id'], 'b51-0001', reason: 'id 应原样透传');
    expect(gotArgs?['text'], 'print(1+1)', reason: 'text 应原样透传');
    expect(r['success'], isTrue, reason: '桥接成功应整体成功');
    expect((r['output'] ?? '').toString().contains('已写入 stdin'), isTrue);
  });

  test('C1D 纯透传语义：空参数也原样下发（缺参校验在 Kotlin 侧）', () async {
    // shell_input 是 bridged map 纯桥接分派（与 shell_background 同族）：
    // 后端 Dart 不做 required 校验，id/text 缺失由 MainActivity.runBridgeTool
    // 的 case 层校验并如实返回「缺少 id / text」（缺参校验归 Kotlin 层）。
    final llm = LlmService(seedStore());
    String? gotTool;
    Map<String, dynamic>? gotArgs;
    llm.bridge = (tool, args) async {
      gotTool = tool;
      gotArgs = args;
      return <String, dynamic>{'success': true, 'output': 'ok'};
    };
    final r = await llm.runToolForTest('shell_input', <String, dynamic>{});
    expect(gotTool, 'shell_input', reason: '纯透传：空参数也应真下发桥接');
    expect(gotArgs, isNotNull, reason: 'args 原样透传（不增不删）');
    expect(r['success'], isTrue, reason: '桥接成功应整体成功');
  });
}
