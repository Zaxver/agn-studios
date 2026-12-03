/// v1.4.13：模型品牌图标匹配（移植自上游开源图标匹配器 / lobehub icons）。
///
/// 图标资源来自上游开源项目 `assets/icons/`（54 个，已统一转为 PNG），
/// 按模型 id / 提供商名称的关键词首个命中匹配；未命中回退首字母方块，
/// 不再一律显示机器人图标。
library;

import 'package:flutter/material.dart';

class _IconRule {
  final RegExp re;
  final String asset;
  const _IconRule(this.re, this.asset);
}

class ModelIconMatcher {
  ModelIconMatcher._();

  // 顺序与上游 computeAIIconByName 一致（grok 先于 xai、
  // gemini 先于 google、qwen 先于 aliyun 等，避免被泛化规则抢先命中）
  static final List<_IconRule> _rules = [
    _IconRule(RegExp(r'(gpt|openai|o\d)'), 'openai.png'),
    _IconRule(RegExp(r'(gemini|nano-banana)'), 'gemini-color.png'),
    _IconRule(RegExp(r'google'), 'google-color.png'),
    _IconRule(RegExp(r'claude'), 'claude-color.png'),
    _IconRule(RegExp(r'anthropic'), 'anthropic.png'),
    _IconRule(RegExp(r'deepseek'), 'deepseek-color.png'),
    _IconRule(RegExp(r'grok'), 'xai.png'),
    _IconRule(RegExp(r'qwen|qwq|qvq'), 'qwen-color.png'),
    _IconRule(RegExp(r'doubao|豆包|火山'), 'doubao-color.png'),
    _IconRule(RegExp(r'openrouter'), 'openrouter.png'),
    // v4 第 89 批：z.ai 官方 Z 字图标接线——补 provider 名（z.ai / zai /
    // bigmodel）与智谱系模型（codegeex / cogview / cogvideox，名字不含 glm）
    _IconRule(
        RegExp(r'zhipu|z\.ai|zai|bigmodel|智谱|glm|codegeex|cogview|cogvideox'),
        'zhipu-color.png'),
    _IconRule(RegExp(r'mistral'), 'mistral-color.png'),
    // v5 审计 P2-9b：LM Studio 本地模型图标（此前无规则——lmstudio /
    // lm-studio / lm studio 的模型全部落默认图标）。规则置于 meta/llama
    // 之前：lmstudio-llama 这类名字必须先命中 lmstudio，否则会被
    // meta 规则的 'llama' 抢先。资产为 Simple Icons 官方 7 段横条标志。
    _IconRule(RegExp(r'lm[-_ ]?studio'), 'lmstudio.png'),
    _IconRule(RegExp(r'meta\b|llama|muse'), 'meta-color.png'),
    _IconRule(RegExp(r'hunyuan|tencent|\bhy(\b|\d)'), 'hunyuan-color.png'),
    _IconRule(RegExp(r'gemma'), 'gemma-color.png'),
    _IconRule(RegExp(r'perplexity'), 'perplexity-color.png'),
    _IconRule(RegExp(r'aliyun|阿里云|百炼'), 'alibabacloud-color.png'),
    _IconRule(RegExp(r'bytedance'), 'bytedance-color.png'),
    _IconRule(RegExp(r'silicon|硅基'), 'siliconflow.png'),
    _IconRule(RegExp(r'aihubmix'), 'aihubmix-color.png'),
    _IconRule(RegExp(r'ollama'), 'ollama.png'),
    _IconRule(RegExp(r'github'), 'github.png'),
    _IconRule(RegExp(r'cloudflare'), 'cloudflare-color.png'),
    _IconRule(RegExp(r'minimax'), 'minimax-color.png'),
    _IconRule(RegExp(r'xai'), 'xai.png'),
    _IconRule(RegExp(r'juhenext'), 'juhenext.png'),
    // v4 第 89 批：Kimi K 字官方图标接线——月之暗面品牌统一为 Kimi，
    // 原 moonshot 规则并入本条（moonshot.png 资产保留未删）。
    // v5 审计 P2-9c：收窄 k3 误命中——k3 曾匹配任意含 'k3' 的模型名
    // （如 k3-sd），改为 k3 后必须紧跟版本号（k3.5）、结尾或空白
    // （(?=[.\d\s]|$)），k3-sd 这类连字后缀不命中。
    _IconRule(
        RegExp(r'kimi|moonshot|月之暗面|\bk3(?=[.\d\s]|$)'),
        'kimi-color.png'),
    _IconRule(RegExp(r'302'), '302ai.png'),
    _IconRule(RegExp(r'step|阶跃'), 'stepfun-color.png'),
    _IconRule(RegExp(r'intern|书生'), 'internlm-color.png'),
    _IconRule(RegExp(r'cohere|command-.+'), 'cohere-color.png'),
    _IconRule(RegExp(r'tavern'), 'tavern.png'),
    _IconRule(RegExp(r'cerebras'), 'cerebras-color.png'),
    _IconRule(RegExp(r'nvidia'), 'nvidia-color.png'),
    _IconRule(RegExp(r'ppio|派欧'), 'ppio-color.png'),
    _IconRule(RegExp(r'vercel'), 'vercel.png'),
    _IconRule(RegExp(r'groq'), 'groq.png'),
    _IconRule(RegExp(r'tokenpony|小马算力'), 'tokenpony.png'),
    // v5 审计 P2-9c：ling 误命中（ring/herring 等含 'ling' 子串）收窄——
    // 词边界 + 百灵中文名；'ring' 从规则中移除（与百灵模型无关，曾把
    // 任意含 ring 的模型名误匹配为百灵）。
    _IconRule(RegExp(r'\bling\b|百灵'), 'ling.png'),
    _IconRule(RegExp(r'mimo|xiaomi|小米'), 'xiaomimimo.png'),
    _IconRule(RegExp(r'longcat'), 'longcat-color.png'),
    _IconRule(RegExp(r'elevenlabs'), 'elevenlabs.png'),
    _IconRule(RegExp(r'fish.?audio|fishaudio'), 'fish-audio.png'),
    _IconRule(RegExp(r'rikka|auto'), 'brand_rikka.png'),
    _IconRule(RegExp(r'linkup'), 'linkup.png'),
    _IconRule(RegExp(r'bing'), 'bing.png'),
    _IconRule(RegExp(r'tavily'), 'tavily.png'),
    _IconRule(RegExp(r'exa'), 'exa.png'),
    _IconRule(RegExp(r'brave'), 'brave.png'),
    _IconRule(RegExp(r'metaso|秘塔'), 'metaso.png'),
    _IconRule(RegExp(r'firecrawl'), 'firecrawl.png'),
    _IconRule(RegExp(r'jina'), 'jina.png'),
    _IconRule(RegExp(r'searxng'), 'searxng.png'),
  ];

  static final Map<String, String?> _cache = {};

  /// 返回 assets/icons/ 下的文件名，未命中返回 null。
  static String? match(String? rawName) {
    if (rawName == null || rawName.isEmpty) return null;
    if (_cache.containsKey(rawName)) return _cache[rawName];
    final n = rawName.toLowerCase();
    String? hit;
    for (final r in _rules) {
      if (r.re.hasMatch(n)) {
        hit = r.asset;
        break;
      }
    }
    _cache[rawName] = hit;
    return hit;
  }
}

/// 模型/提供商头像：命中品牌图标显示 PNG，未命中显示首字母方块。
class ModelIcon extends StatelessWidget {
  final String name;
  final double size;
  final double radius;
  const ModelIcon({super.key, required this.name, this.size = 28, this.radius = 8});

  @override
  Widget build(BuildContext context) {
    final asset = ModelIconMatcher.match(name);
    if (asset != null) {
      return Container(
        width: size,
        height: size,
        padding: EdgeInsets.all(size * 0.08),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.06),
          borderRadius: BorderRadius.circular(radius),
        ),
        child: Image.asset(
          'assets/icons/$asset',
          width: size * 0.84,
          height: size * 0.84,
          fit: BoxFit.contain,
          errorBuilder: (_, __, ___) => _fallback(),
        ),
      );
    }
    return _fallback();
  }

  Widget _fallback() {
    final n = name.trim();
    final ch = n.isEmpty ? 63 : n.codeUnitAt(0);
    final letter = String.fromCharCode(ch).toUpperCase();
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: Color(0xFF2A2A32),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: Colors.white.withOpacity(0.12), width: 0.8),
      ),
      alignment: Alignment.center,
      child: Text(
        letter,
        style: TextStyle(
            fontSize: size * 0.46,
            fontWeight: FontWeight.w700,
            color: Colors.white.withOpacity(0.8)),
      ),
    );
  }
}
