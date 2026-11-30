// v4 · 三章：预设提供商补齐 5 家至 17 家基准（第八十八批）。
//
// 差集补齐（v4 三章 LineCode 17 家基准）：Mimo（小米）/ Mimo Token 计划 /
// Together AI / MiniMax / Codex（openai_responses，对照现有 OpenAI Responses）。
//
// 验证（纯本地，无网络）：
//   T1) 17 家基准清单逐家在位（name + base URL 精确断言）；
//   T2) 全列表 name 无重复（唯一性）；
//   T3) 5 家新预设 protocol 字符串与 protocolName 输出一致；
//   T4) Ollama / LM Studio 本机 localhost 预设不受影响（http 明文 +
//       shouldBypassProxy 回环白名单回归断言）；
//   T5) 新增预设 models 非空且字段完整（toJson 四键齐全）。
library;
import 'package:agn_server/http_proxy.dart'
    show ProxyConfig, shouldBypassProxy;
import 'package:agn_server/model_registry.dart';
import 'package:agn_server/provider_spec.dart'
    show UpstreamProtocol, protocolName, resolveProtocol;
import 'package:test/test.dart';

@Timeout(Duration(seconds: 240))
void main() {
  group('T1. 17 家基准清单逐家在位', () {
    test('name → preset 映射覆盖 17 家', () {
      expect(builtinProviderPresets.length, 18,
          reason: 'v4 三章 17 行基准全覆盖 = 13 家存量（12 行对应 + '
              '存量 OpenAI Responses 多一家）+ 5 家差集');
      final byName = <String, ProviderPreset>{
        for (final p in builtinProviderPresets) p.name: p,
      };
      expect(byName.length, builtinProviderPresets.length,
          reason: 'name 必须无重复');
      // v4 三章 3.1 表（17 行）逐行对照 → AGN 预设名 + 预填 Base URL 精确断言。
      // 说明：基准行名与 AGN 预设名存在本地化差异（Kimi→Moonshot、Qwen→阿里通义、
      // Claude→Anthropic、GLM→智谱 GLM 等），对齐的是覆盖面；存量行 base 保持
      // AGN 既定值（Gemini 用原生协议、Ollama/LM Studio 用 localhost），本批不动。
      const baseExpect = <String, String>{
        'OpenAI': 'https://api.openai.com/v1',
        'OpenAI Responses': 'https://api.openai.com/v1',
        'Anthropic': 'https://api.anthropic.com',
        'Google Gemini': 'https://generativelanguage.googleapis.com',
        'DeepSeek': 'https://api.deepseek.com/v1',
        'Moonshot': 'https://api.moonshot.cn/v1',
        'Groq': 'https://api.groq.com/openai/v1',
        'OpenRouter': 'https://openrouter.ai/api/v1',
        'Ollama': 'http://localhost:11434/v1',
        'LM Studio': 'http://localhost:1234/v1',
        '硅基流动 SiliconFlow': 'https://api.siliconflow.cn/v1',
        '智谱 GLM': 'https://open.bigmodel.cn/api/paas/v4',
        '阿里通义': 'https://dashscope.aliyuncs.com/compatible-mode/v1',
        'Mimo（小米）': 'https://api.xiaomimimo.com/v1',
        'Mimo Token 计划': 'https://token-plan-cn.xiaomimimo.com/v1',
        'Together AI': 'https://api.together.xyz/v1',
        'MiniMax': 'https://api.minimax.chat/v1',
        'Codex': 'https://api.openai.com/v1',
      };
      for (final e in baseExpect.entries) {
        expect(byName.containsKey(e.key), isTrue,
            reason: '缺预设：${e.key}');
        expect(byName[e.key]!.base, e.value,
            reason: '${e.key} 的 base URL 必须精确匹配');
      }
    });
  });

  group('T2. name 唯一性', () {
    test('全列表无重复 name', () {
      final names =
          builtinProviderPresets.map((p) => p.name).toList();
      expect(names.toSet().length, names.length,
          reason: '预设 name 是唯一标识（无独立 id 字段），必须唯一');
    });
  });

  group('T3. 5 家新预设协议字符串', () {
    test('与 protocolName 输出一致', () {
      const openaiChatName = 'openai_chat';
      expect(openaiChatName, protocolName(UpstreamProtocol.openaiChat),
          reason: '基准自检：protocolName(openaiChat)');
      const openaiResponsesName = 'openai_responses';
      expect(openaiResponsesName,
          protocolName(UpstreamProtocol.openaiResponses),
          reason: '基准自检：protocolName(openaiResponses)');
      final byName = <String, ProviderPreset>{
        for (final p in builtinProviderPresets) p.name: p,
      };
      for (final entry in <String, String>{
        'Mimo（小米）': 'openai_chat',
        'Mimo Token 计划': 'openai_chat',
        'Together AI': 'openai_chat',
        'MiniMax': 'openai_chat',
        'Codex': 'openai_responses',
      }.entries) {
        final p = byName[entry.key];
        expect(p, isNotNull, reason: '缺新预设：${entry.key}');
        expect(p!.protocol, entry.value,
            reason: '${entry.key} 协议必须为 ${entry.value}');
        // 协议字符串必须能被 resolveProtocol 往返解析（配置持久化兼容）。
        expect(resolveProtocol(p.protocol), 
            entry.value == 'openai_chat'
                ? UpstreamProtocol.openaiChat
                : UpstreamProtocol.openaiResponses,
            reason: '${entry.key} 协议字符串可解析');
      }
    });
  });

  group('T4. 本机 localhost 预设不受影响', () {
    test('Ollama / LM Studio http 明文 + 回环直连护栏回归', () {
      final byName = <String, ProviderPreset>{
        for (final p in builtinProviderPresets) p.name: p,
      };
      final ollama = byName['Ollama']!;
      final lmStudio = byName['LM Studio']!;
      // http 明文 localhost（与 v4 三章「本机预设 localhost 明文 HTTP 允许」一致）。
      expect(ollama.base, 'http://localhost:11434/v1');
      expect(lmStudio.base, 'http://localhost:1234/v1');
      expect(ollama.base.startsWith('http://'), isTrue,
          reason: '本机预设保持明文 http');
      expect(lmStudio.base.startsWith('http://'), isTrue);
      // localhost 白名单护栏：即便代理开启，回环地址强制直连。
      final cfg = ProxyConfig(host: 'proxy.example.com', port: 7890);
      expect(shouldBypassProxy(cfg, 'localhost'), isTrue);
      expect(shouldBypassProxy(cfg, '127.0.0.1'), isTrue);
      // Ollama / LM Studio base 的 host 必须落在直连白名单内。
      final ollamaHost = Uri.parse(ollama.base).host;
      final lmHost = Uri.parse(lmStudio.base).host;
      expect(shouldBypassProxy(cfg, ollamaHost), isTrue,
          reason: 'Ollama 本机 host 必须直连');
      expect(shouldBypassProxy(cfg, lmHost), isTrue,
          reason: 'LM Studio 本机 host 必须直连');
    });
  });

  group('T5. 新增预设结构完整', () {
    test('models 非空 + toJson 四键齐全', () {
      final newNames = <String>{
        'Mimo（小米）',
        'Mimo Token 计划',
        'Together AI',
        'MiniMax',
        'Codex',
      };
      final byName = <String, ProviderPreset>{
        for (final p in builtinProviderPresets) p.name: p,
      };
      for (final n in newNames) {
        final p = byName[n];
        expect(p, isNotNull, reason: '缺新预设：$n');
        expect(p!.models, isNotEmpty, reason: '$n models 不能为空');
        expect(p.models.every((m) => m.isNotEmpty), isTrue,
            reason: '$n 模型名不能为空串');
        final j = p.toJson();
        expect(j.keys, containsAll(<String>['name', 'base', 'protocol', 'models']));
        expect(j['name'], n);
        expect(j['base'], p.base);
        expect(j['protocol'], p.protocol);
      }
    });
  });
}
