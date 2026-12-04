// v4 需求清单十章（第九十三批）：搜索源前端配置 UI —— 纯函数回归。
//
// 纯 test() 直测（无 UI / 无网络 / 无 widget，避开 fake-async 挂起坑）：
//   T1) provider 显示名映射完整性：19 个源 id 均非空、可在下拉中展示
//   T2) needsKey 前端镜像与后端 buildApiSearchSpec 源码一致性：
//       读 agn-server/lib/search_providers.dart 源文件，断言「在请求规格
//       构造中直接消费 $apiKey（带强制认证头）」的 provider 集合与前端
//       kSearchSourcesNeedingKey 完全一致（源码级断言，后端改动即红）
//   T3) normalize 别名映射：后端 resolveSearchProvider 认的别名
//       （sonar/bigmodel/glm/javascript/script/rikka/rikka-search）
//       全部规范化为对应枚举名；未知/空值如实返回 null
//   T4) buildSearchConfigPatch 键名对齐：输出的键逐字对齐后端
//       search_service.dart 读取的键（provider/api_key/custom_endpoint/
//       max_results），非 key 型源不写 api_key、非端点型源不写
//       custom_endpoint、max_results clamp 1..20
@Timeout(Duration(seconds: 240))
library;

import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:agn_app/services/search_source_config.dart';

void main() {
  group('T1 provider 枚举完整性（19 源）', () {
    test('kSearchSourceIds 恰 22 个且无重复（v5 P0-8：98 批三家补齐）', () {
      expect(kSearchSourceIds.length, 22);
      expect(kSearchSourceIds.toSet().length, 22);
    });
    test('枚举对齐后端 SearchProvider（源码级）', () {
      // 后端枚举声明为裸名（`  tavily,`），非 `SearchProvider.xxx,` 写法。
      // 断言点：searchProviderName 的映射表里有 `SearchProvider.$id: '$id',`
      // v5 P0-8：98 批三家在后端是驼峰名（bingRss/serpApi/bingApi），
      // snake_case 规格 id 由 resolveSearchProvider 别名承载。
      const camelById = <String, String>{
        'bing_rss': 'bingRss',
        'serpapi': 'serpApi',
        'bing_api': 'bingApi',
      };
      final src = _backendSource('search_providers.dart');
      for (final id in kSearchSourceIds) {
        final c = camelById[id] ?? id;
        expect(src, contains("SearchProvider.$c: '$c',"),
            reason: '后端 searchProviderName 映射缺 $c，前端枚举表已漂移');
      }
    });
    test('每个源 id 非空且可显示（下拉项）', () {
      for (final id in kSearchSourceIds) {
        expect(id.trim(), isNotEmpty);
      }
    });
  });

  group('T2 needsKey 镜像与后端源码一致（源码级断言）', () {
    test('后端 buildApiSearchSpec 中带强制 apiKey 认证头的 provider 与'
        '前端 needsKey 集合完全一致', () {
      final src = _backendSource('search_providers.dart');
      // 仅扫描 buildApiSearchSpec 函数体（`ApiSearchSpec? buildApiSearchSpec`
      // 声明起到文件尾），按 case 分支切块：一个 case 到下一个 case 为一块，
      // 块内出现「强制认证头消费 apiKey」即判需要 Key。ddg/bing/custom/js
      // 四个 case return null，天然不含认证头。
      final specStart = src.indexOf('buildApiSearchSpec(');
      expect(specStart, greaterThan(0), reason: '后端源码缺 buildApiSearchSpec');
      final lines = src
          .substring(specStart)
          .split('\n');
      final caseBlocks = <String, List<String>>{};
      String? currentCase;
      for (final line in lines) {
        // 函数体结束：列 0 的 `}` 是 buildApiSearchSpec 的收尾（后续
        // parseSearchResults 等 case 块不属于本函数，一并截断）。
        if (line == '}') break;
        final m = RegExp(r'^\s*case SearchProvider\.(\w+):')
            .firstMatch(line);
        if (m != null) {
          currentCase = m.group(1);
          caseBlocks.putIfAbsent(currentCase!, () => <String>[]);
          continue;
        }
        if (currentCase != null) caseBlocks[currentCase]!.add(line);
      }
      final backendNeedsKey = <String>{};
      caseBlocks.forEach((provider, blockLines) {
        final block = blockLines.join('\n');
        // 条件式认证头（jina：if (apiKey.isNotEmpty) 'Authorization': ...）
        // 属「可选 Key」——该行不计入强制集合。
        final mandatory = block
            .split('\n')
            .where((l) => !l.contains('if (apiKey.isNotEmpty)'))
            .join('\n');
        if (mandatory.contains(r"'Bearer $apiKey'") ||
            mandatory.contains(r"'X-Subscription-Token': apiKey") ||
            mandatory.contains(r"'x-api-key': apiKey") ||
            mandatory.contains(r"'X-API-KEY': apiKey") ||
            mandatory.contains(r"'X-API-Key': apiKey") ||
            // v5 P0-8：bingApi 认证头（微软官方口径）。
            mandatory.contains(r"'Ocp-Apim-Subscription-Key': apiKey") ||
            // serpapi 的 Key 走 Query 参数（api_key=...），非 header。
            mandatory.contains('api_key=')) {
          backendNeedsKey.add(provider);
        }
      });
      // v5 P0-8：后端 case 名是驼峰（serpApi/bingApi），前端集合是
      // snake_case——先归一为 snake 再比对（大小写差异不构成漂移）。
      // serpApi 特判：前端规范 id 是 serpapi（专有名词，P 前不插下划线）。
      final snake = <String>{};
      for (final p in backendNeedsKey) {
        if (p == 'serpApi') {
          snake.add('serpapi');
          continue;
        }
        snake.add(p
            .replaceAllMapped(
                RegExp('[A-Z]'), (m) => '_${m.group(0)!.toLowerCase()}')
            .toLowerCase());
      }
      expect(snake, equals(kSearchSourcesNeedingKey),
          reason: '前后端 needsKey 集合漂移：后端=$snake '
              '前端=$kSearchSourcesNeedingKey');
    });

    test('ddg/bing/custom/js/searxng 判为无需 Key；jina 为可选 Key'
        '（needsKey=false 但仍展示输入框）', () {
      // searxng 公共实例不带 Key 亦可工作（后端请求头无认证字段）；
      // jina 的 Bearer 头带 if (apiKey.isNotEmpty) 条件——匿名可用、
      // 填 Key 提额，UI 展示输入框但如实标注「可选」。
      expect(searchSourceNeedsKey('ddg'), isFalse);
      expect(searchSourceNeedsKey('bing'), isFalse);
      expect(searchSourceNeedsKey('custom'), isFalse);
      expect(searchSourceNeedsKey('js'), isFalse);
      expect(searchSourceNeedsKey('searxng'), isFalse);
      expect(searchSourceNeedsKey('jina'), isFalse);
      // UI 展示判定：强制 + 可选都展示输入框，纯免 Key 源不展示。
      expect(searchSourceShowsKeyInput('jina'), isTrue);
      expect(searchSourceShowsKeyInput('tavily'), isTrue);
      expect(searchSourceShowsKeyInput('ddg'), isFalse);
      expect(searchSourceShowsKeyInput('searxng'), isFalse);
    });

    test('可选 Key 集合与后端源码一致（jina 的条件式认证头）', () {
      final src = _backendSource('search_providers.dart');
      // 后端 jina 分支：if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey'
      expect(src, contains("if (apiKey.isNotEmpty) 'Authorization'"),
          reason: '后端条件式认证头写法变化，jina 可选 Key 判定需复核');
      expect(kSearchSourcesOptionalKey, equals(<String>{'jina'}));
      // 可选 Key 集合不得与强制 Key 集合重叠
      expect(
          kSearchSourcesNeedingKey
              .intersection(kSearchSourcesOptionalKey)
              .isEmpty,
          isTrue);
    });

    test('13 家 API 型源判为需要 Key（逐项断言）', () {
      for (final p in const [
        'tavily', 'exa', 'brave', 'firecrawl', 'perplexity', 'linkup',
        'zhipu', 'bocha', 'metaso', 'serper', 'ollama', 'tinyfish',
        'rikkahub',
      ]) {
        expect(searchSourceNeedsKey(p), isTrue, reason: '$p 应判需要 Key');
      }
    });

    test('needsKey 输入大小写不敏感 + 空白容错', () {
      expect(searchSourceNeedsKey(' TAVILY '), isTrue);
      expect(searchSourceNeedsKey('Tavily'), isTrue);
      expect(searchSourceNeedsKey('DDG'), isFalse);
    });
  });

  group('T3 normalize 别名映射（镜像后端 resolveSearchProvider）', () {
    test('后端认的 7 个别名全部规范化为对应枚举名', () {
      expect(normalizeSearchSourceId('sonar'), 'perplexity');
      expect(normalizeSearchSourceId('bigmodel'), 'zhipu');
      expect(normalizeSearchSourceId('glm'), 'zhipu');
      expect(normalizeSearchSourceId('javascript'), 'js');
      expect(normalizeSearchSourceId('script'), 'js');
      expect(normalizeSearchSourceId('rikka'), 'rikkahub');
      expect(normalizeSearchSourceId('rikka-search'), 'rikkahub');
    });
    test('别名表与后端 resolveSearchProvider 源码一致（源码级）', () {
      final src = _backendSource('search_providers.dart');
      kSearchSourceAliases.forEach((alias, canonical) {
        expect(src, contains("case '$alias':"),
            reason: '后端 resolveSearchProvider 不认别名 $alias');
        expect(kSearchSourceIds, contains(canonical));
      });
    });
    test('未知/空值如实返回 null（不替用户猜源）', () {
      expect(normalizeSearchSourceId(''), isNull);
      expect(normalizeSearchSourceId(null), isNull);
      expect(normalizeSearchSourceId('google'), isNull);
      expect(normalizeSearchSourceId('ddg'), 'ddg');
    });
  });

  group('T4 buildSearchConfigPatch 键名对齐后端', () {
    test('输出键逐字对齐后端 search_service 读取的键', () {
      final patch = buildSearchConfigPatch(
        providerId: 'tavily',
        keyShown: true,
        apiKey: ' sk-123 ',
        maxResults: 8,
      );
      expect(patch.keys, containsAll(<String>['provider', 'api_key',
        'max_results']));
      expect(patch['api_key'], 'sk-123');
      expect(patch['provider'], 'tavily');
      // 非 custom/searxng 源不写 custom_endpoint
      expect(patch.containsKey('custom_endpoint'), isFalse);
    });
    test('非 key 型源不写 api_key（不覆盖/不伪造）', () {
      final patch = buildSearchConfigPatch(
        providerId: 'ddg',
        keyShown: false,
        apiKey: 'should-not-appear',
      );
      expect(patch.containsKey('api_key'), isFalse);
      expect(patch['provider'], 'ddg');
    });
    test('custom 源写 custom_endpoint，ddg 源不写', () {
      final custom = buildSearchConfigPatch(
          providerId: 'custom', customEndpoint: ' https://x/s?q={q} ');
      expect(custom['custom_endpoint'], 'https://x/s?q={q}');
      final ddg = buildSearchConfigPatch(providerId: 'ddg');
      expect(ddg.containsKey('custom_endpoint'), isFalse);
    });
    test('max_results clamp 1..20（镜像后端 _maxResults）', () {
      expect(buildSearchConfigPatch(providerId: 'ddg', maxResults: 0)
          ['max_results'], 1);
      expect(buildSearchConfigPatch(providerId: 'ddg', maxResults: 99)
          ['max_results'], 20);
      expect(buildSearchConfigPatch(providerId: 'ddg', maxResults: null)
          .containsKey('max_results'), isFalse);
    });
    test('未知源 id 回落 bing_rss（v5 P1-11 与后端默认一致）', () {
      expect(buildSearchConfigPatch(providerId: 'nope')['provider'], 'bing_rss');
      expect(buildSearchConfigPatch(providerId: 'glm')['provider'], 'zhipu');
      expect(buildSearchConfigPatch(providerId: 'ddg')['provider'], 'ddg');
    });
  });
}

/// 读后端源文件（worktree 根到 agn-server/agn-server/lib/ 的相对路径）。
String _backendSource(String name) {
  final dir = Directory.current.path;
  for (final candidate in [
    '$dir/../../agn-server/agn-server/lib/$name',
    '$dir/../../../agn-server/agn-server/lib/$name',
  ]) {
    final f = File(candidate);
    if (f.existsSync()) return f.readAsStringSync();
  }
  fail('找不到后端源文件 $name（cwd=$dir）——需在 agn-shell/agn-shell 下执行');
}