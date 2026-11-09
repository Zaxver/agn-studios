/// AGN Server —— v1.4.11 内置技能仓库与扩展插件注册表
///
/// - [SkillRepo.items]  内置技能仓库（中性技能，用户在 Skills 页按需安装；
///   安装后默认关闭，开启才注入 system 提示词）。
/// - [SkillRepo.plugins] 内置扩展插件 = 后端工具组开关化，关闭后对应工具
///   返回"插件未启用"。开关持久化在 config.plugins，默认开启（与历史行为
///   一致，避免升级后工具突然全部失效）。
library;

import 'dart:io';

import 'skill_md.dart';
import 'store.dart';

/// 本地文件 / 历史 store.skills 加载出的技能（渐进加载用）。
/// [fromFile] 区分来源：同名去重时文件版优先于历史 store 条目。
class LoadedSkill {
  final String name;
  final String desc;
  final String prompt;
  final String path;
  final bool fromFile;

  const LoadedSkill({
    required this.name,
    required this.desc,
    required this.prompt,
    required this.path,
    required this.fromFile,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'desc': desc,
        'prompt': prompt,
        'path': path,
        'fromFile': fromFile,
      };
}

class SkillRepo {
  SkillRepo._();

  /// 内置技能仓库条目：{name, desc, prompt}
  static const List<Map<String, String>> items = [
    {
      'name': '翻译助手',
      'desc': '中英互译，保留原意与语气，术语准确',
      'prompt': '【翻译任务要求】\n'
          '1. 中译英、英译中时保留原文语气与格式；\n'
          '2. 专有名词首次出现时在括号内保留原文；\n'
          '3. 歧义句给出多个候选译法并说明差异；\n'
          '4. 不要添加原文没有的解释。',
    },
    {
      'name': '代码审查',
      'desc': '逐条指出问题：缺陷、安全、性能、可读性，按严重度排序',
      'prompt': '【代码审查要求】\n'
          '1. 按严重度排序：崩溃缺陷 → 安全漏洞 → 性能问题 → 可读性；\n'
          '2. 每条给出：位置、问题、为什么错、修复建议（附代码）；\n'
          '3. 不确定的问题明确标注"待确认"，不要臆断；\n'
          '4. 最后用一行总结整体风险等级（低/中/高）。',
    },
    {
      'name': '文案润色',
      'desc': '优化表达，不改变原意与篇幅量级',
      'prompt': '【润色要求】\n'
          '1. 保持原意与信息量，不添加新事实；\n'
          '2. 修正病句、错别字与标点；\n'
          '3. 让行文更流畅自然，避免堆砌辞藻；\n'
          '4. 输出润色后的全文即可，无需逐条解释改动。',
    },
  ];

  /// 内置扩展插件（工具组）。tools 内的工具受开关门控。
  static const List<Map<String, dynamic>> _defs = [
    {
      'id': 'web',
      'name': '联网请求',
      'desc': 'AI 可使用 http_request 抓取网页与调用接口',
      'tools': ['http_request'],
    },
    {
      'id': 'terminal',
      'name': '终端执行',
      'desc': 'AI 可执行 shell 命令（终端/工作区联动）',
      'tools': ['execute_shell', 'terminal', 'sleep'],
    },
    {
      'id': 'files',
      'name': '文件读写',
      'desc': 'AI 可读写工作区文件（创建/编辑/搜索/压缩等）',
      'tools': [
        'create_file', 'write_file', 'apply_file', 'edit_file', 'read_file',
        'read_file_part', 'delete_file', 'copy_file', 'move_file', 'list_dir',
        'list_files', 'find_files', 'grep_code', 'grep_search', 'grep_context',
        'file_exists', 'file_info', 'make_directory', 'zip_files',
        'unzip_files', 'download_file',
      ],
    },
    {
      'id': 'memory',
      'name': '记忆库',
      'desc': 'AI 可读写长期记忆（跨会话持久化）',
      'tools': [
        'create_memory', 'save_memory', 'query_memory',
        'get_memory_by_title', 'update_memory', 'delete_memory',
      ],
    },
    {
      'id': 'chats',
      'name': '会话管理',
      'desc': 'AI 可列举/搜索/切换会话（list_chats、switch_chat 等）',
      'tools': [
        'list_chats', 'find_chat', 'get_chat_messages',
        'create_new_chat', 'update_chat_title', 'switch_chat',
      ],
    },
    {
      'id': 'cards',
      'name': '角色卡管理',
      'desc': 'AI 可查看与切换角色卡',
      'tools': [
        'list_character_cards', 'get_character_card',
        'set_active_character_card', 'clear_active_character_card',
      ],
    },
    {
      'id': 'calc',
      'name': '计算器',
      'desc': 'AI 可调用精确计算工具',
      'tools': ['calculate'],
    },
  ];

  static final Map<String, String> _toolToPlugin = {
    for (final p in _defs)
      for (final t in (p['tools'] as List)) t as String: p['id'] as String,
  };

  /// 工具名 → 所属插件 id（未登记的工具返回 null，不受门控）
  static String? pluginOfTool(String tool) => _toolToPlugin[tool];

  /// 插件是否启用（config.plugins.<id>，默认 true 与历史行为一致）
  static bool pluginEnabled(Store store, String id) {
    final cfg = store.config['plugins'];
    if (cfg is Map && cfg[id] != null) return cfg[id] == true;
    return true;
  }

  static String nameOf(String id) =>
      _defs.where((p) => p['id'] == id).firstOrNull?['name'] ?? id;

  /// 插件列表（含实时 enabled 状态，供 GET /api/plugins）
  static List<Map<String, dynamic>> plugins(Store store) => _defs
      .map((p) => {
            'id': p['id'],
            'name': p['name'],
            'desc': p['desc'],
            'enabled': pluginEnabled(store, p['id'] as String),
          })
      .toList();

  // ============ v1.4.24：本地 Skills 协议（渐进加载） ============

  /// 扫描 <workspaceDir>/skills/ 下的本地技能文件，并兼容历史
  /// store.skills（enabled == true 且 prompt 非空）。同名以文件版优先，
  /// 结果按 name 排序。目录不存在/读失败一律吞异常并 [log]，绝不抛出。
  static List<LoadedSkill> loadUserSkills({
    required String workspaceDir,
    required List<dynamic> storeSkills,
    void Function(String msg)? log,
  }) {
    final fileSkills = <LoadedSkill>[];
    final sep = Platform.pathSeparator;
    final skillsDir = Directory('$workspaceDir${sep}skills');
    try {
      if (!skillsDir.existsSync()) {
        log?.call('本地技能目录不存在：${skillsDir.path}');
      } else {
        final entities = skillsDir.listSync(followLinks: false)
          ..sort((a, b) => a.path.compareTo(b.path));
        for (final e in entities) {
          if (e is Directory) {
            final md = File('${e.path}${sep}SKILL.md');
            if (!md.existsSync()) continue;
            try {
              final content = md.readAsStringSync();
              final doc = parseSkillMd(content, sourcePath: md.path);
              fileSkills.add(LoadedSkill(
                name: doc.name,
                desc: doc.description,
                prompt: skillFullBody(doc),
                path: md.path,
                fromFile: true,
              ));
            } catch (err) {
              log?.call('读取技能文件失败 ${md.path}: $err');
            }
          } else if (e is File) {
            final lower = e.path.toLowerCase();
            if (!lower.endsWith('.md') && !lower.endsWith('.txt')) continue;
            try {
              final content = e.readAsStringSync();
              final doc = parseSkillMd(content, sourcePath: e.path);
              final fileName = _baseNameNoExt(e.path);
              fileSkills.add(LoadedSkill(
                name: fileName.isNotEmpty ? fileName : doc.name,
                desc: doc.description,
                // 无 frontmatter → 全文作 prompt；有则拼装可注入正文
                prompt: doc.frontmatter.isEmpty
                    ? stripFrontmatter(content)
                    : skillFullBody(doc),
                path: e.path,
                fromFile: true,
              ));
            } catch (err) {
              log?.call('读取技能文件失败 ${e.path}: $err');
            }
          }
        }
      }
    } catch (err) {
      log?.call('扫描本地技能目录失败 ${skillsDir.path}: $err');
    }

    // 兼容历史 store.skills
    final legacy = <LoadedSkill>[];
    for (final raw in storeSkills) {
      if (raw is! Map) continue;
      if (raw['enabled'] != true) continue;
      final p = raw['prompt'];
      if (p == null || p.toString().trim().isEmpty) continue;
      legacy.add(LoadedSkill(
        name: (raw['name'] ?? '').toString(),
        desc: (raw['desc'] ?? '').toString(),
        prompt: p.toString(),
        path: '',
        fromFile: false,
      ));
    }

    // 文件版优先：先放 fileSkills，putIfAbsent 保留先到者
    final merged = <String, LoadedSkill>{};
    for (final s in [...fileSkills, ...legacy]) {
      merged.putIfAbsent(s.name, () => s);
    }
    return merged.values.toList()
      ..sort((a, b) => a.name.compareTo(b.name));
  }

  /// 注入 system 的渐进加载索引（空列表返回 ''）。
  static String progressiveIndex(List<LoadedSkill> skills) {
    if (skills.isEmpty) return '';
    final buf = StringBuffer('【可用本地技能（渐进加载）】\n');
    for (final s in skills) {
      buf.writeln(s.desc.isNotEmpty
          ? '- «${s.name}»（${s.desc}）'
          : '- «${s.name}»');
    }
    buf.write('需要某个技能的完整说明时，调用 load_skill 工具并传入技能名；'
        '不要凭空猜测技能内容。');
    return buf.toString();
  }

  /// 按名取技能完整正文：先精确匹配（大小写不敏感、trim），再模糊 contains；
  /// 未命中返回 null。
  static String? loadSkillBody(List<LoadedSkill> skills, String name) {
    final q = name.trim().toLowerCase();
    if (q.isEmpty) return null;
    LoadedSkill? hit;
    for (final s in skills) {
      if (s.name.trim().toLowerCase() == q) {
        hit = s;
        break;
      }
    }
    if (hit == null) {
      for (final s in skills) {
        final n = s.name.trim().toLowerCase();
        if (n.contains(q) || q.contains(n)) {
          hit = s;
          break;
        }
      }
    }
    if (hit == null) return null;
    return '以下是技能「${hit.name}」的完整说明：\n'
        '«${hit.name}»\n\n${hit.prompt}';
  }

  static String _baseNameNoExt(String path) {
    var base = path.split(RegExp(r'[\\/]')).last;
    final dot = base.lastIndexOf('.');
    if (dot > 0) base = base.substring(0, dot);
    return base.trim();
  }
}
