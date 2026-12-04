// v5 审计批：P2-9b LM Studio 图标 + P2-9c kimi/ling 正则收窄。
//
// P2-9b：此前无 lmstudio 规则——本地 LM Studio 模型（lmstudio / lm-studio /
// lm studio 前缀）全部落默认图标。本批补规则 + 官方 Simple Icons 资产
// （7 段横条标志，cairosvg 渲染 128×128 PNG）。
// P2-9c：两处过宽正则收窄——
//   kimi 规则的 'k3'：曾匹配任意含 k3 的模型名（如 k3-sd），改词边界
//     \bk3(?:\.\d+)?\b（匹配 k3 / k3.5，不匹配 k3-sd）；
//   ling 规则的 'ring'：曾匹配任意含 ring 的模型名（herring / spring /
//     clustering），移除 'ring'，改词边界 \bling\b + 百灵中文名。
@Timeout(Duration(seconds: 240))
library;
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/model_icon.dart';

void main() {
  group('P2-9b LM Studio 图标', () {
    test('lmstudio / lm-studio / lm studio 均命中（大小写不敏感）', () {
      // 注：含 qwen/llama 等其他品牌词的名字会被更早的规则命中
      // （qwen 第 9 条、meta/llama 在本条之后），故用中性后缀测试。
      for (final n in [
        'lmstudio-chat',
        'lm-studio-7b',
        'lm studio mini',
        'LM Studio local',
        'LmStudio embed',
      ]) {
        expect(ModelIconMatcher.match(n), 'lmstudio.png', reason: n);
      }
    });
    test('非 lmstudio 不命中（lmstudio.png 不串其他模型）', () {
      expect(ModelIconMatcher.match('llama-3'), isNot('lmstudio.png'));
      expect(ModelIconMatcher.match('studio-generic'), isNull);
    });
  });
  group('P2-9c kimi 正则收窄', () {
    test('Kimi 系列命中（kimi / moonshot / 月之暗面 / k3 独立词）', () {
      for (final n in [
        'kimi-k2',
        'kimi-latest',
        'moonshot-v1-8k',
        '月之暗面-kimi',
        'k3.5',
        'k3',
        'k3 preview',
      ]) {
        expect(ModelIconMatcher.match(n), 'kimi-color.png', reason: n);
      }
    });
    test('k3 子串不再误命中（k3-sd 等）', () {
      expect(ModelIconMatcher.match('k3-sd-webui'), isNot('kimi-color.png'));
      expect(ModelIconMatcher.match('ak30-model'), isNot('kimi-color.png'));
      expect(ModelIconMatcher.match('sk3tch'), isNot('kimi-color.png'));
    });
  });
  group('P2-9c ling 正则收窄', () {
    test('百灵系命中（ling 词边界 / 百灵中文名）', () {
      expect(ModelIconMatcher.match('ling-1.6b'), 'ling.png');
      expect(ModelIconMatcher.match('百灵-lg'), 'ling.png');
      expect(ModelIconMatcher.match('ling-lite'), 'ling.png');
    });
    test('ring 子串不再误命中（herring / spring / clustering）', () {
      expect(ModelIconMatcher.match('herring-3b'), isNot('ling.png'));
      expect(ModelIconMatcher.match('spring-model'), isNot('ling.png'));
      expect(ModelIconMatcher.match('clustering-embed'), isNot('ling.png'));
    });
  });
}