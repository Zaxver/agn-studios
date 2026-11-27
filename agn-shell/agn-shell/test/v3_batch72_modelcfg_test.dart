// v3 审计报告 7.4（第七十二批）：模型级配置 + 新对话默认模型策略——前端纯函数回归。
//
// 纯函数直测（无 UI / 无网络，避开 fake-async 挂起坑）：
//   F1) AgnApi.validateModelConfig：max_output 边界 / input_types 合法集 /
//       thinking_level 四档；null = 合法
//   F2) AgnApi.resolveNewChatModel：'last'/''/null → null；'default:<id>' → id；
//       'default:' / 未知值 → null
//   F3) AgnApi.serializeNewChatModel：'last' | 'default:<id>' 序列化；
//       default + 空 id → 'last'
//   F4) 设置解析联动：raw → mode/fixedId（settings_screen 展示逻辑镜像）
library;
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/agn_api.dart';

void main() {
  group('F1 validateModelConfig 模型配置校验', () {
    test('合法值 → null', () {
      expect(AgnApi.validateModelConfig(maxOutput: 4096), isNull);
      expect(
          AgnApi.validateModelConfig(inputTypes: ['text', 'image']), isNull);
      expect(AgnApi.validateModelConfig(inputTypes: ['text']), isNull);
      expect(AgnApi.validateModelConfig(thinkingLevel: 'off'), isNull);
      expect(AgnApi.validateModelConfig(thinkingLevel: 'high'), isNull);
      expect(
          AgnApi.validateModelConfig(
              maxOutput: 1000000,
              inputTypes: ['text'],
              thinkingLevel: 'medium'),
          isNull);
      // 全缺席 → 合法（零破坏旧调用）
      expect(AgnApi.validateModelConfig(), isNull);
    });
    test('非法值 → 错误文案', () {
      expect(AgnApi.validateModelConfig(maxOutput: 0), isNotNull);
      expect(AgnApi.validateModelConfig(maxOutput: -1), isNotNull);
      expect(AgnApi.validateModelConfig(maxOutput: 1000001), isNotNull);
      expect(AgnApi.validateModelConfig(inputTypes: []), isNotNull);
      expect(AgnApi.validateModelConfig(inputTypes: ['audio']), isNotNull);
      expect(
          AgnApi.validateModelConfig(inputTypes: ['text', 'video']),
          isNotNull);
      expect(AgnApi.validateModelConfig(thinkingLevel: 'extreme'), isNotNull);
    });
  });

  group('F2 resolveNewChatModel 新对话默认策略解析', () {
    test("'last' / 空 / null → null（沿用上次）", () {
      expect(AgnApi.resolveNewChatModel('last'), isNull);
      expect(AgnApi.resolveNewChatModel(''), isNull);
      expect(AgnApi.resolveNewChatModel(null), isNull);
      expect(AgnApi.resolveNewChatModel('  last  '), isNull);
    });
    test("'default:<id>' → 固定模型 id", () {
      expect(AgnApi.resolveNewChatModel('default:gpt-x'), 'gpt-x');
      expect(AgnApi.resolveNewChatModel('default:deepseek-chat'), 'deepseek-chat');
    });
    test('边缘值 → null（沿用上次）', () {
      expect(AgnApi.resolveNewChatModel('default:'), isNull);
      expect(AgnApi.resolveNewChatModel('default:   '), isNull);
      expect(AgnApi.resolveNewChatModel('乱写'), isNull);
      expect(AgnApi.resolveNewChatModel('defaults:gpt'), isNull);
    });
  });

  group('F3 serializeNewChatModel 序列化', () {
    test('last / default 往返一致', () {
      expect(AgnApi.serializeNewChatModel('last'), 'last');
      expect(AgnApi.serializeNewChatModel('default', 'm1'), 'default:m1');
      // round-trip
      expect(
          AgnApi.resolveNewChatModel(
              AgnApi.serializeNewChatModel('default', 'deepseek-chat')),
          'deepseek-chat');
      expect(
          AgnApi.resolveNewChatModel(AgnApi.serializeNewChatModel('last')),
          isNull);
    });
    test('default + 空 id → last（不产出空固定值）', () {
      expect(AgnApi.serializeNewChatModel('default', ''), 'last');
      expect(AgnApi.serializeNewChatModel('default', '   '), 'last');
    });
  });

  group('F4 设置页展示解析（raw → mode / fixedId）', () {
    // 镜像 settings_screen Builder 内的解析逻辑
    (String, String) parse(String raw, String fallbackModel) {
      final mode =
          raw.startsWith('default:') && raw.length > 8 ? 'default' : 'last';
      final fixedId = mode == 'default' ? raw.substring(8) : fallbackModel;
      return (mode, fixedId);
    }

    test('缺省 / last → last 模式（fixedId 回落默认模型）', () {
      expect(parse('last', 'fallback'), ('last', 'fallback'));
      expect(parse('', 'fallback'), ('last', 'fallback'));
      expect(parse('default:bad', 'fallback'), ('default', 'bad')); // >8 长度
      expect(parse('default:', 'fallback'), ('last', 'fallback')); // 恰 8 → last
      expect(parse('default:a', 'fallback'), ('default', 'a'));
    });
  });
}