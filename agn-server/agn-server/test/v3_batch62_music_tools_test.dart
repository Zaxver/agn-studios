// v3 审计报告（第六十二批）：音乐播放控制工具族（MediaSession）后端侧回归。
//
// 验证：
//   T1) device_tool_schemas 六个 music_* 工具已注册（名称集合 + schema 齐全）；
//   T2) llm.dart 工具循环的桥接分派表含 music_*（_bridgeTool 路径）——
//       通过公开的 schema 列表间接验证注册面完整；
//   T3) music_seek 必填参数校验（position_ms required）。
library;

import 'package:agn_server/device_tool_schemas.dart';
import 'package:test/test.dart';

void main() {
  group('B62 音乐工具注册（schema 面）', () {
    const musicTools = <String>[
      'music_status',
      'music_play',
      'music_pause',
      'music_seek',
      'music_queue',
      'music_volume',
    ];

    test('T1 六个 music_* 全部在设备工具集合中', () {
      for (final t in musicTools) {
        expect(kDeviceToolNames.contains(t), isTrue,
            reason: '$t 必须已注册（否则 Agent 拿不到工具）');
      }
    });

    test('T2 schema 描述齐全（function 声明可被 LLM 消费）', () {
      final decls = deviceToolSchemas()
          .where((d) => musicTools.contains(d['function']['name']))
          .toList();
      expect(decls.length, 6, reason: '六个 music 工具的 schema 声明必须齐全');
      for (final d in decls) {
        final fn = d['function'] as Map<String, dynamic>;
        expect((fn['description'] as String).isNotEmpty, isTrue,
            reason: '${fn['name']} 描述不能为空');
      }
    });

    test('T3 music_seek 必填 position_ms', () {
      final seek = deviceToolSchemas().firstWhere(
          (d) => d['function']['name'] == 'music_seek');
      final required =
          (seek['function']['parameters'] as Map<String, dynamic>)['required']
              as List;
      expect(required.contains('position_ms'), isTrue);
    });
  });
}