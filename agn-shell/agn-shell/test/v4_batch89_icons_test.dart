// v4 审计批（第 89 批）：Kimi K 字 + z.ai Z 字官方图标接线测试。
//
// T1：Kimi 系模型（kimi-k2 / kimi-k2-thinking / kimi-latest）→ kimi-color.png
// T2：Moonshot 旧命名模型（moonshot-v1-8k）与 provider 名（moonshot / 月之暗面）→ kimi-color.png（品牌统一为 Kimi）
// T3：智谱 GLM 模型（glm-4 / glm-4.5 / glm-4-plus）→ zhipu-color.png
// T4：z.ai provider 名（z.ai / zai / bigmodel）→ zhipu-color.png
// T5：智谱系其他模型（codegeex / cogview / cogvideox）→ zhipu-color.png
// T6：其他常见模型不受影响（gpt-4o / claude-3-5 / deepseek-chat / qwen-max 各归其位）
// T7：未命中返回 null（随机串 / 空名）
// T8：大小写不敏感（GLM-4.5 / Kimi-K2 大写同样命中）
// T9：ModelIcon Widget 树静态结构（命中显示 PNG 容器，未命中回退首字母方块）
// T10：命中规则指向的资产文件真实存在于仓库
@Timeout(Duration(seconds: 240))
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/model_icon.dart';

void main() {
  test('T1: kimi 系模型命中 kimi-color.png', () {
    expect(ModelIconMatcher.match('kimi-k2'), 'kimi-color.png');
    expect(ModelIconMatcher.match('kimi-k2-thinking'), 'kimi-color.png');
    expect(ModelIconMatcher.match('kimi-latest'), 'kimi-color.png');
  });

  test('T2: moonshot 旧命名与 provider 名命中 kimi-color.png（品牌统一为 Kimi）', () {
    expect(ModelIconMatcher.match('moonshot-v1-8k'), 'kimi-color.png');
    expect(ModelIconMatcher.match('moonshot'), 'kimi-color.png');
    expect(ModelIconMatcher.match('月之暗面'), 'kimi-color.png');
  });

  test('T3: glm 系模型命中 zhipu-color.png', () {
    expect(ModelIconMatcher.match('glm-4'), 'zhipu-color.png');
    expect(ModelIconMatcher.match('glm-4.5'), 'zhipu-color.png');
    expect(ModelIconMatcher.match('glm-4-plus'), 'zhipu-color.png');
  });

  test('T4: z.ai provider 名命中 zhipu-color.png', () {
    expect(ModelIconMatcher.match('z.ai'), 'zhipu-color.png');
    expect(ModelIconMatcher.match('zai'), 'zhipu-color.png');
    expect(ModelIconMatcher.match('bigmodel'), 'zhipu-color.png');
  });

  test('T5: 智谱系其他模型命中 zhipu-color.png', () {
    expect(ModelIconMatcher.match('codegeex-4'), 'zhipu-color.png');
    expect(ModelIconMatcher.match('cogview-3'), 'zhipu-color.png');
    expect(ModelIconMatcher.match('cogvideox-2'), 'zhipu-color.png');
  });

  test('T6: 其他常见模型不受影响', () {
    expect(ModelIconMatcher.match('gpt-4o'), 'openai.png');
    expect(ModelIconMatcher.match('claude-3-5-sonnet'), 'claude-color.png');
    expect(ModelIconMatcher.match('deepseek-chat'), 'deepseek-color.png');
    expect(ModelIconMatcher.match('qwen-max'), 'qwen-color.png');
    expect(ModelIconMatcher.match('grok-3'), 'xai.png');
  });

  test('T7: 未命中返回 null（行为不变）', () {
    expect(ModelIconMatcher.match('random-model-xyz'), isNull);
    expect(ModelIconMatcher.match(''), isNull);
    expect(ModelIconMatcher.match(null), isNull);
  });

  test('T8: 大小写不敏感', () {
    expect(ModelIconMatcher.match('GLM-4.5'), 'zhipu-color.png');
    expect(ModelIconMatcher.match('Kimi-K2'), 'kimi-color.png');
    expect(ModelIconMatcher.match('Z.AI'), 'zhipu-color.png');
  });

  test('T9: ModelIcon 命中时显示 PNG 容器、未命中回退首字母方块', () {
    // ModelIcon.build 未使用 context，用 noSuchMethod 假 context 动态调用
    final ctx = _FakeCtx();
    // 命中：Widget 子树含 Image.asset('assets/icons/kimi-color.png')
    const hit = ModelIcon(name: 'kimi-k2', size: 28);
    final hitBuilt = hit.build(ctx);
    final hitImg = _findDescendant<Image>(hitBuilt);
    expect(hitImg, isNotNull);
    expect((hitImg!.image as AssetImage).assetName, 'assets/icons/kimi-color.png');
    // 未命中：回退首字母方块（子树无 Image，含首字母文本 'R'）
    const miss = ModelIcon(name: 'random-model-xyz', size: 28);
    final missBuilt = miss.build(ctx);
    expect(_findDescendant<Image>(missBuilt), isNull);
    final missText = _findDescendant<Text>(missBuilt);
    expect(missText, isNotNull);
    expect(missText!.data, 'R');
  });

  test('T10: 命中规则指向的资产文件真实存在', () {
    for (final f in ['kimi-color.png', 'zhipu-color.png', 'moonshot.png']) {
      expect(File('assets/icons/$f').existsSync(), isTrue,
          reason: 'assets/icons/$f 应存在于仓库');
    }
  });
}

/// noSuchMethod 假 BuildContext：ModelIcon.build 未使用 context，安全。
class _FakeCtx implements BuildContext {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// 深度优先在 Widget 树中查找首个指定类型的后代。
T? _findDescendant<T extends Widget>(Widget w) {
  if (w is T) return w;
  dynamic child;
  if (w is Padding) {
    child = w.child;
  } else if (w is Container) {
    child = w.child;
  } else if (w is DecoratedBox) {
    child = w.child;
  }
  if (child is Widget) {
    return _findDescendant<T>(child);
  }
  return null;
}
