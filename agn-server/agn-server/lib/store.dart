/// AGN Server —— 数据存储层
/// 与前端 `lib/services/agn_api.dart` 的 Mock 内存存储一一对应，
/// 增加 JSON 文件持久化（data/agn_data.json）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'ids.dart';
import 'key_cipher.dart';

/// v1.4.23 能力边界：Termux 终端模式的如实说明（chat.dart 日志/状态事件引用）。
/// Termux 模式下 AI 命令仅经前端 RUN_COMMAND 转发到 Termux 执行，服务端不执行
/// 该命令，且协议不回传终端输出，结果请在 Termux 会话窗口查看——不假装「服务端
/// 真正跑命令并能拿到输出」。集中为常量便于端点/日志/测试统一引用。
const String kTermuxCapabilityNote =
    'Termux 模式：命令仅经前端 RUN_COMMAND 转发到 Termux 执行；'
    '服务端不执行该命令，且协议不回传终端输出，请在 Termux 会话窗口查看结果。';

class Store {
  Store(this.dataDir) : _vault = KeyCipher.fresh();
  final String dataDir;
  File get _file => File('$dataDir/agn_data.json');
  /// v1.4.34 审计 I5（第四十二批）：自愈后首次 flush 标记——主文件是
  /// 损坏现场（已 .corrupt 备份），应直接删除而非滚动为 .prev。
  bool _skipNextRoll = false;

  /// v1.4.22：API Key 落盘轻量混淆用的盐。随数据文件一起持久化；
  /// 内存中 `keys[i]['realKey']` 始终是明文，业务代码零改动。
  KeyCipher _vault;

  // ================= 内存数据（与前端 Mock 同构） =================
  Map<String, dynamic> config = {};
  List<Map<String, dynamic>> conversations = []; // {id,title,createdAt,updatedAt,group,messages:[...]}
  List<Map<String, dynamic>> keys = []; // ApiKeyInfo 同构
  List<Map<String, dynamic>> providers = [];
  List<Map<String, dynamic>> models = [];
  List<Map<String, dynamic>> personas = [];
  List<Map<String, dynamic>> memories = [];
  List<Map<String, dynamic>> skills = [];
  int recycled = 0;
  Map<String, dynamic> stats = {
    'total_prompt_tokens': 0,
    'total_completion_tokens': 0,
    'total_tokens': 0,
    'total_requests': 0,
    'successful_requests': 0,
    'failed_requests': 0,
  };
  /// 用量流水（stats.granularity 按日/按周统计用；{t: 'YYYY-MM-DD HH:mm', p, c}）
  final List<Map<String, dynamic>> usageLog = [];
  final List<Map<String, dynamic>> debugLogs = [];
  /// v1.4.0：手动注入提示词分类（{id, name, content, enabled}）
  List<Map<String, dynamic>> injects = [];
  /// v1.4.34 审计 L3：消息级收藏夹（{id, convId, msgId, role, content, note, savedAt}）
  List<Map<String, dynamic>> messageFavorites = [];
  /// v1.4.34 审计 E1：工作流持久化（WorkflowDef.toJson 原样存储：
  /// {id, name, steps: [{id, tool, args, when}], on_fail}）。
  /// 引擎不改造（执行时从集合读入 WorkflowDef 即可）。
  List<Map<String, dynamic>> workflows = [];
  /// v1.4.34 审计 B11（第五十四批）：Userscript 用户脚本（元数据 + code）。
  List<Map<String, dynamic>> userscripts = [];
  /// v1.4.0：IP 限流状态（prov → 解除时间戳 ms）。检测到按 IP 限流时，
  /// 该提供商所有 Key 自动冷却到解除时间，期间不发请求。
  final Map<String, int> ipLimitedUntil = {};

  Timer? _flushTimer;

  // ================= 种子数据（与前端 _seed* 一致） =================
  /// 默认配置（恢复默认设置 / 首次种子共用一份，避免两份漂移）
  static Map<String, dynamic> defaultConfig() => {
        'general': <String, dynamic>{
          'language': '中文（简体）',
          'theme_mode': 'dark',
          'theme_color': '淡蓝紫',
          'pure_black': true,
          'font_scale': '标准',
          'bubble_style': '圆角',
          'show_timestamp': true,
          'msg_animation': true,
          'waifu': false,
          'enter_to_send': true,
          'stream': true,
          // v3 报告 7.4（第七十二批）：新对话默认模型策略。
          // 'last'（缺省，沿上次）| 'default:<模型id>'（固定默认）。
          // 不预置键——按既有约定（v1.4.23 起新键不预置），读取方缺省兜底，
          // PATCH /api/config 深合并落盘，旧数据文件零迁移。
          // 'new_chat_model': 'last',
        },
        'waifu': <String, dynamic>{
          'appearance_desc': '',
          'custom_prompt': '',
          'emoticons': true,
          'selfie': false,
          'typing_speed': 60,
          'strip_punctuation': false,
        },
        'server': <String, dynamic>{
          'start_local': true,
          'remote_addr': '',
          'remote_port': 11828,
          'broadcast_lan': false,
          'auto_connect': true,
          'timeout': 10,
          'heartbeat': 15,
          'webui_enabled': true,
          'webui_port': 11828,
        },
        'agent': <String, dynamic>{
          'selected_model': '',
          'temperature': 0.7,
          'top_p': 0.9,
          'max_tokens': 8192,
          'summary_model': 'auto',
          'title_model': 'auto',
          'system_prompt': '',
          // v1.4.0：上下文长度每模型自配（models[].ctx），不再有全局选项；
          // 自动压缩阈值改百分比 50-95
          // v4 第 103 批：双引擎分档——soft_threshold_pct 软压缩档（LLM 智能摘要，
          // 默认 50），threshold_pct 硬压缩档（既有截断式，默认 80）；
          // compress_model 专用压缩模型（'' 缺省 → summary/title/主模型回退）。
          'auto_compress': <String, dynamic>{
            'enabled': true,
            'threshold_pct': 80,
            'soft_threshold_pct': 50,
            'compress_model': '',
            'keep_recent': 6,
          },
          'summary': <String, dynamic>{'enabled': false, 'by_count': false, 'count_threshold': 30},
          'image_history_turns': 5,
          'media_history_turns': 3,
          'summary_title': '对话总结',
          'summary_rules': '',
          // v1.4.0：对话自动保存记忆（模型自己决定何时保存——经 save_memory 工具）
          'auto_memory': true,
        },
        // v1.4.0：提示词注入链开关（组装顺序 = UA → 工具 → 系统 → 角色卡 → 人设 → 手动注入）
        // 注：v1.4.23 的 agent.tool_rounds / search.* / mcp.* 等新键**不预置**，
        // 由 llm.dart 读配置时缺省兜底、PATCH /api/config 深合并落盘，
        // 保证旧数据文件零迁移、且语义与契约 §3 一致。
        'prompts': <String, dynamic>{
          'ua_enabled': true,
          'ua_text': 'AGN2.0/mobile',
          'tools_enabled': true,
          'system_enabled': true,
          'persona_enabled': true,
          'user_profile_enabled': false,
          'user_profile_text': '',
          'inject_enabled': true,
        },
        'terminal': <String, dynamic>{
          'builtin': true,
          'termux_path': '',
          'font_size': 13,
          'cursor_blink': true,
          'scrollback': 2000,
          'cwd': '~/workspace',
        },
        // v1.4.0：工作区绑定（bind_path 空 = app 内部 workspace；
        // 外部绑定时为用户选择的绝对路径，bound_name 为显示名）
        'workspace': <String, dynamic>{
          'bind_path': '',
          'bound_name': '',
        },
        'stats': <String, dynamic>{'granularity': 'all', 'reset_on_new_chat': false, 'warn_threshold': 0},
        'gateway': <String, dynamic>{
          'cooldown': 30,
          'max_retry': 3,
          'hold': 120,
          'route_mode': 'main',
          'auth_enabled': false,
          'auth_token': '',
          // v1.4.0：IP 限流自动检测（一个 key 触发 rpm 且其他好 key 也立即 rpm → 按 IP 限）
          'ip_detect': true,
        },
      };

  void seed() {
    if (_file.existsSync()) {
      try {
        load();
        return;
      } catch (e) {
        // v1.4.21 P0：损坏绝不静默清空。旧实现 catch(_) 后直接 seed() +
        // flush() 覆盖原文件 → 所有会话/Key/记忆永久归零（写入中被杀进程、
        // 断电导致文件截断时必现）。现在先把损坏文件另存为备份，再抛异常
        // 让上层可见，绝不覆盖原始数据。
        final bak = File(
            '${_file.path}.corrupt.${DateTime.now().millisecondsSinceEpoch}.json');
        try {
          _file.copySync(bak.path);
          log('error', 'load',
              '数据文件解析失败，已备份到 ${bak.path}（原文件未改动，请人工恢复）: $e');
        } catch (ce) {
          log('error', 'load', '数据文件解析失败且备份失败: $ce / 原始错误: $e');
        }
        // v1.4.34 审计 I5（第四十二批）：自动回退上一个完整快照（.prev，
        // flush 覆盖前滚动保留）。**内存加载** .prev 自愈——不覆盖主文件
        // （损坏原件已 .corrupt 备份，保留现场供人工查验/上报）；
        // 无 .prev（从未成功 flush 过）保持 rethrow 原行为。
        final prev = File('${_file.path}.prev');
        if (prev.existsSync()) {
          try {
            final j = jsonDecode(prev.readAsStringSync()) as Map<String, dynamic>;
            _loadFromJson(j);
            _skipNextRoll = true; // 自愈后首次 flush 丢弃损坏主文件而非滚动为 .prev
            log('warn', 'load',
                '检测到损坏数据文件，已从 .prev 快照自愈（内存加载，主文件保持损坏现场）');
            return;
          } catch (e2) {
            log('error', 'load', '.prev 回退失败（快照可能也损坏），保持原行为: $e2');
          }
        }
        rethrow;
      }
    }
    config = defaultConfig();
    _vault = KeyCipher.fresh(); // 全新数据文件用独立随机盐

    // —— 提供商（v1.4.0：不内置，全部由用户自行添加）——

    // —— 模型（v1.4.0：不内置，全部由用户自行添加）——

    // —— Key 池（默认为空，用户自行添加真实 Key）——

    // —— 角色卡（v1.4.0：默认仅一个，无头像，名为 default）——
    personas.add({
      'id': 'p-default', 'name': 'default', 'emoji': '', 'color': 0xFFA5B4FC,
      'desc': '', 'prompt': '',
      'character_setting': '', 'opening_statement': '',
      'other_content_chat': '', 'other_content_voice': '',
      'advanced_custom_prompt': '', 'marks': '',
      'tags': <String>[],
    });

    // —— 手动注入提示词分类（默认空，用户自建）——

    // —— 记忆库（默认为空）——

    // —— 对话（默认为空）——

    log('info', 'seed', '存储已初始化（无内置提供商/模型，角色卡 default）');
    flush();
  }

  // ================= 持久化 =================
  void load() {
    final j = jsonDecode(_file.readAsStringSync()) as Map<String, dynamic>;
    _loadFromJson(j);
    log('info', 'load', '已从 ${_file.path} 恢复');
  }

  /// v1.4.34 审计 I5：把 JSON 载入内存（load / .prev 自愈共用）。
  void _loadFromJson(Map<String, dynamic> j) {
    // v1.4.22：先恢复盐，再解密 Key。老文件无 vault → 新建盐，
    // 其中的明文 Key 由 _openKeys 原样保留，下次 flush 自动转密文。
    _vault = KeyCipher.fromJson(j['vault']);
    config = (j['config'] ?? {}) as Map<String, dynamic>;
    conversations = (j['conversations'] as List).cast<Map<String, dynamic>>();
    keys = _openKeys((j['keys'] as List).cast<Map<String, dynamic>>());
    providers = (j['providers'] as List).cast<Map<String, dynamic>>();
    models = (j['models'] as List).cast<Map<String, dynamic>>();
    personas = (j['personas'] as List).cast<Map<String, dynamic>>();
    memories = (j['memories'] as List).cast<Map<String, dynamic>>();
    skills = (j['skills'] as List).cast<Map<String, dynamic>>();
    injects = ((j['injects'] as List?) ?? const []).cast<Map<String, dynamic>>();
    messageFavorites = ((j['message_favorites'] as List?) ?? const [])
        .cast<Map<String, dynamic>>();
    workflows = ((j['workflows'] as List?) ?? const [])
        .cast<Map<String, dynamic>>();
    userscripts = ((j['userscripts'] as List?) ?? const [])
        .cast<Map<String, dynamic>>();
    recycled = (j['recycled'] ?? 0) as int;
    stats = (j['stats'] ?? stats) as Map<String, dynamic>;
    usageLog
      ..clear()
      ..addAll(((j['usage_log'] as List?) ?? const [])
          .cast<Map<String, dynamic>>());
    sanitizeCooldowns();
  }

  /// v1.4.22：读入时把密文 realKey 还原成内存明文。
  /// 只复制含密文的那一把，明文 Key 保持原 Map 引用，避免无谓拷贝。
  List<Map<String, dynamic>> _openKeys(List<Map<String, dynamic>> raw) =>
      raw.map((k) {
        final v = k['realKey'];
        if (v is String && KeyCipher.isSealed(v)) {
          final m = Map<String, dynamic>.from(k);
          m['realKey'] = _vault.open(v);
          return m;
        }
        return k;
      }).toList();

  /// v1.4.22：落盘时把 realKey 换成密文（深拷贝，**不修改内存**，
  /// 否则本次进程内后续请求会拿到密文当 API Key 发出去）。
  List<Map<String, dynamic>> _sealKeys(List<Map<String, dynamic>> src) =>
      src.map((k) {
        final v = k['realKey'];
        if (v is! String) return k;
        final m = Map<String, dynamic>.from(k);
        m['realKey'] = _vault.seal(v);
        return m;
      }).toList();

  /// v1.4.17：冷却数据清洗（load/启动兜底）。
  /// 历史 bug：per-key cdDur 无上限，曾被写成巨值（如 21 亿秒 ≈ 2^31 ms 量级），
  /// 导致「一冷却就冷却 21 亿秒」。这里统一钳制：
  /// · cdDur > 3600 → 重置 30；· cdUntil 超出现在+1h → 直接恢复可用。
  /// 同时兜底「冷却到期未恢复」：已过期的一律回到 available。
  int sanitizeCooldowns() {
    final now = DateTime.now().millisecondsSinceEpoch;
    const maxCdMs = 3600 * 1000;
    var fixed = 0;
    for (final k in keys) {
      final st = k['status'];
      if (st != 'cooling' && st != 'invalid') continue;
      final cdDur = (k['cdDur'] as num?)?.toInt() ?? 0;
      if (cdDur > 3600) {
        k['cdDur'] = 30;
        fixed++;
      }
      final until = (k['cdUntil'] as num?)?.toInt() ?? 0;
      if (until <= 0 || until > now + maxCdMs || now >= until) {
        // 无截止 / 超限（历史污染）/ 已到期 → 恢复可用
        k['status'] = 'available';
        k['cdUntil'] = null;
        k['lastErr'] = '';
        fixed++;
        log('info', 'key',
            'Key ${k['dname'] ?? k['kid']} 冷却数据异常（cdDur=$cdDur, until=$until），已清洗恢复');
      }
    }
    if (fixed > 0) markDirty();
    return fixed;
  }

  /// v1.4.17：一键解除全部冷却/隔离（API Keys 页按钮）。
  int clearAllCooldown() {
    var n = 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final k in keys) {
      if (k['status'] == 'cooling' || k['status'] == 'invalid') {
        k['status'] = 'available';
        k['cdUntil'] = null;
        k['lastErr'] = '';
        n++;
      }
    }
    ipLimitedUntil.removeWhere((prov, until) {
      if (until > now) {
        log('info', 'gateway', '手动解除「$prov」IP 限流');
        return true;
      }
      return false;
    });
    if (n > 0) markDirty();
    return n;
  }

  void markDirty() {
    _flushTimer ??= Timer(const Duration(milliseconds: 800), flush);
  }

  /// 显式落盘：总是写（v1.4.7 修复——旧实现 `!_dirty && 文件存在` 时直接
  /// return，导致 seed 后从未 markDirty 的内存改动在手动 flush 时被跳过，
  /// 表现为"设置改了不保存"）。
  void flush() {
    _flushTimer?.cancel();
    _flushTimer = null;
    try {
      Directory(dataDir).createSync(recursive: true);
      final payload = jsonEncode({
        'config': config,
        'conversations': conversations,
        // v1.4.22：Key 明文不出内存；盐随文件走，备份/迁移后可正常解密
        'vault': _vault.toJson(),
        'keys': _sealKeys(keys),
        'providers': providers,
        'models': models,
        'personas': personas,
        'memories': memories,
        'skills': skills,
        'injects': injects,
        'message_favorites': messageFavorites,
        'workflows': workflows,
        'userscripts': userscripts,
        'recycled': recycled,
        'stats': stats,
        'usage_log': usageLog,
      });
      // v1.4.21 P0：原子写——先写同目录临时文件，再 rename 覆盖。
      // 旧实现 writeAsStringSync 直接覆盖：写入中被杀进程/断电 → 文件截断 →
      // 下次启动解析失败 → 旧 seed() 静默清空全部会话（数据不可恢复）。
      // rename 在同一文件系统内是原子操作，任何时刻目标文件都是完整旧版或
      // 完整新版；临时文件残留不影响加载（load 只读 agn_data.json）。
      // v1.4.34 审计 I5（第四十二批）：覆盖前把旧完整版滚动为 .prev ——
      // 损坏时 load 可自动回退到上一个完整快照（自愈），而非仅人工恢复。
      // 自愈后首次 flush（_skipNextRoll）：主文件是损坏现场，直接删除而非
      // 滚动为 .prev（避免污染快照链）。
      final prev = File('${_file.path}.prev');
      try {
        if (_skipNextRoll) {
          _file.deleteSync(); // 损坏现场已 .corrupt 备份，这里直接丢弃
          _skipNextRoll = false;
        } else if (_file.existsSync()) {
          _file.renameSync(_file.path + '.prev');
        } else {
          prev.deleteSync();
        }
      } catch (_) {/* 滚动失败不影响主写入 */}
      final tmp = File('${_file.path}.tmp');
      tmp.writeAsStringSync(payload);
      tmp.renameSync(_file.path);
    } catch (e) {
      log('error', 'flush', '持久化失败（原文件未改动）: $e');
    }
  }

  void log(String level, String tag, String message) {
    debugLogs.add({
      'level': level,
      'tag': tag,
      'message': message,
      'time': _now(),
    });
    if (debugLogs.length > 200) debugLogs.removeRange(0, debugLogs.length - 200);
  }

  // ================= 会话操作（与前端 AgnApi 同名方法对应） =================
  Map<String, dynamic>? convById(String id) {
    for (final c in conversations) {
      if (c['id'] == id) return c;
    }
    return null;
  }

  Map<String, dynamic> createConversation(String title) {
    final now = _now();
    final conv = {
      'id': Ids.timeOrdered('conv-'),
      'title': title.isEmpty ? '新会话 ${conversations.length + 1}' : title,
      'createdAt': now,
      'updatedAt': now,
      'group': '最近',
      'messages': <Map<String, dynamic>>[],
    };
    conversations.insert(0, conv);
    markDirty();
    return conv;
  }

  /// v1.4.2：请求开始即落库用户消息（幂等）——修复「停止生成/失败后整条
  /// 对话被吞」：旧实现用户消息与回复一起在 _finish 落库，取消时若 partial
  /// 为空则什么都不落，前端重取后连用户消息一起消失（实测 P0）。
  void appendUserTurn(String convId, String userText,
      {List<String> attachments = const []}) {
    var c = convById(convId);
    if (c == null) {
      c = createConversation('');
      if (convId.isNotEmpty) c['id'] = convId;
    }
    // 幂等：最后一条已是相同用户消息（重试/重复触发）不重复落
    final msgs = c['messages'] as List;
    if (msgs.isNotEmpty) {
      final last = msgs.last as Map<String, dynamic>;
      if (last['role'] == 'user' && last['content'] == userText) {
        return;
      }
    }
    msgs.add({
      'id': Ids.timeOrdered('m'),
      'role': 'user',
      'content': userText,
      'timestamp': _now(),
      if (attachments.isNotEmpty) 'attachments': attachments,
    });
    c['updatedAt'] = _now();
    // 首条消息自动生成标题
    if ((c['title'] as String).startsWith('新会话') && userText.isNotEmpty) {
      c['title'] =
          userText.length > 12 ? '${userText.substring(0, 12)}…' : userText;
    }
    markDirty();
  }

  /// v1.4.2：回复完成/取消时只落库助手消息（用户消息已在请求开始落库）
  /// v1.4.13：返回新落库消息 id（done 事件带给前端，前端无需重取会话
  /// 也能拿到与服务端一致的 id —— 避免「完成后重新渲染」吞内容）。
  String? appendAssistantTurn(String convId, String assistantText,
      {Map<String, dynamic>? usage,
      String? thinking,
      int? thinkingMs,
      List<Map<String, dynamic>>? toolCalls,
      // v1.4.12：有序内容块（thinking/text/tool 按时间序）——历史消息按序渲染
      List<Map<String, dynamic>>? parts}) {
    final c = convById(convId);
    if (c == null) return null;
    final msgId = Ids.timeOrdered('m');
    (c['messages'] as List).add({
      'id': msgId,
      'role': 'assistant',
      'content': assistantText,
      if (thinking != null) 'thinking': thinking,
      if (thinkingMs != null) 'thinking_ms': thinkingMs,
      if (usage != null) 'usage': usage,
      if (toolCalls != null && toolCalls.isNotEmpty) 'tool_calls': toolCalls,
      if (parts != null && parts.isNotEmpty) 'parts': parts,
      'timestamp': _now(),
    });
    c['updatedAt'] = _now();
    markDirty();
    return msgId;
  }

  // ================= 摘要消息（v4 第 103 批：软压缩） =================
  /// 落库一条上下文摘要消息（role='system', type='summary'）。
  ///
  /// 特殊标记 [type]='summary'：前端据此渲染「上下文摘要」卡片（可编辑）；
  /// [structured] 与 [parts] 记在 metadata 里，供四段卡片渲染与二次编辑；
  /// [covered] 记录本次摘要覆盖的消息 id 列表（便于回溯「摘要覆盖了哪些轮次」）。
  /// 同会话已存在 type='summary' 的消息时**替换**它（只保留最新一条摘要，
  /// 避免多份摘要互相矛盾、也避免历史被反复堆叠）；被替换的旧摘要 id 通过
  /// [replacedId] 返回，没有旧摘要时为空串。
  ({String id, String replacedId}) upsertSummaryMessage(
    String convId,
    String content, {
    Map<String, dynamic>? parts,
    bool structured = false,
    List<String> covered = const [],
    String model = '',
    String promptVersion = '',
  }) {
    final c = convById(convId);
    if (c == null) return (id: '', replacedId: '');
    final msgs = c['messages'] as List;
    var replacedId = '';
    for (var i = msgs.length - 1; i >= 0; i--) {
      final m = msgs[i];
      if (m is Map && m['type'] == 'summary') {
        replacedId = (m['id'] ?? '').toString();
        msgs.removeAt(i);
        break;
      }
    }
    final now = _now();
    final msgId = Ids.timeOrdered('m');
    final record = <String, dynamic>{
      'id': msgId,
      'role': 'system',
      'type': 'summary',
      'content': content,
      'timestamp': now,
      'summary': <String, dynamic>{
        'structured': structured,
        if (parts != null) 'parts': parts,
        if (covered.isNotEmpty) 'covered': covered,
        if (model.isNotEmpty) 'model': model,
        if (promptVersion.isNotEmpty) 'prompt_version': promptVersion,
        'created_at': now,
      },
    };
    // 摘要追加到会话末尾（它就是本轮的产物，前端按 type='summary' 渲染卡片）；
    // 历史组装时由 llm 侧单独抽出来注入，不与普通轮次混算预算。
    msgs.add(record);
    c['updatedAt'] = now;
    markDirty();
    return (id: msgId, replacedId: replacedId);
  }

  /// 读取会话中最新一条摘要消息（没有则 null）。
  Map<String, dynamic>? latestSummaryMessage(String convId) {
    final c = convById(convId);
    if (c == null) return null;
    final msgs = (c['messages'] as List?) ?? const [];
    for (var i = msgs.length - 1; i >= 0; i--) {
      final m = msgs[i];
      if (m is Map && m['type'] == 'summary') {
        return Map<String, dynamic>.from(m);
      }
    }
    return null;
  }

  void appendExchange(String convId, String userText, String assistantText,
      {Map<String, dynamic>? usage,
      String? thinking,
      int? thinkingMs,
      List<String> attachments = const [],
      List<Map<String, dynamic>>? toolCalls}) {
    var c = convById(convId);
    if (c == null) {
      // WS 直连用自定义 convId 时自动建会话，保证消息不丢
      c = createConversation('');
      // v1.2.5：前端首条消息 conversation_id 为空——此前无条件把自动生成的
      // id 覆盖成 ''，导致会话 id 永久为空：GET /api/conversations/<空> 恒
      // 404，前端 done 后重取失败（消息不刷新/工具卡片被吞）。
      if (convId.isNotEmpty) c['id'] = convId;
    }
    final now = _now();
    (c['messages'] as List).add({
      'id': Ids.timeOrdered('m'),
      'role': 'user',
      'content': userText,
      'timestamp': now,
      if (attachments.isNotEmpty) 'attachments': attachments,
    });
    (c['messages'] as List).add({
      'id': Ids.timeOrdered('m'),
      'role': 'assistant',
      'content': assistantText,
      if (thinking != null) 'thinking': thinking,
      if (thinkingMs != null) 'thinking_ms': thinkingMs,
      if (usage != null) 'usage': usage,
      if (toolCalls != null && toolCalls.isNotEmpty) 'tool_calls': toolCalls,
      'timestamp': now,
    });
    c['updatedAt'] = now;
    // 首条消息自动生成标题
    if ((c['title'] as String).startsWith('新会话') && userText.isNotEmpty) {
      c['title'] =
          userText.length > 12 ? '${userText.substring(0, 12)}…' : userText;
    }
    markDirty();
  }

  // ================= 统计 =================
  void addUsage(int prompt, int completion,
      {String model = '', String provider = '', String tag = ''}) {
    stats['total_prompt_tokens'] = (stats['total_prompt_tokens'] as int) + prompt;
    stats['total_completion_tokens'] =
        (stats['total_completion_tokens'] as int) + completion;
    stats['total_tokens'] = (stats['total_tokens'] as int) + prompt + completion;
    stats['total_requests'] = (stats['total_requests'] as int) + 1;
    stats['successful_requests'] = (stats['successful_requests'] as int) + 1;
    // v1.4.34 审计 A4：按模型聚合 token（模型级成本报表的数据基础）。
    if (model.isNotEmpty) {
      final perModel =
          stats.putIfAbsent('per_model', () => <String, dynamic>{});
      if (perModel is Map) {
        final m = perModel.putIfAbsent(
            model,
            () => <String, dynamic>{
                  'prompt': 0,
                  'completion': 0,
                  'requests': 0,
                });
        if (m is Map) {
          m['prompt'] = (((m['prompt'] ?? 0) as num).toInt()) + prompt;
          m['completion'] = (((m['completion'] ?? 0) as num).toInt()) + completion;
          m['requests'] = (((m['requests'] ?? 0) as num).toInt()) + 1;
        }
      }
    }
    // v3 审计不完整#13（第六十九批）：按提供商聚合 token
    //（RikkaHub UsageRecorder 式逐次记录的聚合视图；空 = 兼容旧数据不建键）。
    if (provider.isNotEmpty) {
      final perProv =
          stats.putIfAbsent('per_provider', () => <String, dynamic>{});
      if (perProv is Map) {
        final m = perProv.putIfAbsent(
            provider,
            () => <String, dynamic>{
                  'prompt': 0,
                  'completion': 0,
                  'requests': 0,
                });
        if (m is Map) {
          m['prompt'] = (((m['prompt'] ?? 0) as num).toInt()) + prompt;
          m['completion'] = (((m['completion'] ?? 0) as num).toInt()) + completion;
          m['requests'] = (((m['requests'] ?? 0) as num).toInt()) + 1;
        }
      }
    }
    // v1.4.2：小时桶统计（小时桶统计，24 滑动桶）
    _hourlyBucket(true, completion);
    usageLog.add({
      't': _now(),
      'p': prompt,
      'c': completion,
      // v1.4.34 审计 A4：逐条记录模型名（空串 = 上游未识别，兼容既有数据）。
      if (model.isNotEmpty) 'm': model,
      // v3 审计不完整#13（第六十九批）：逐条记录提供商（v）与会话标签（g）
      //——RikkaHub UsageRecorder 四维（tag/provider/params/usage）对齐：
      //tag=convId（会话即调用来源），params 维由消息级 usage 已覆盖。
      if (provider.isNotEmpty) 'v': provider,
      if (tag.isNotEmpty) 'g': tag,
    });
    if (usageLog.length > 5000) {
      usageLog.removeRange(0, usageLog.length - 5000);
    }
    markDirty();
  }

  /// v1.4.2：按提供商的换 Key 轮换统计（换 Key 轮换统计）——
  /// 客户端无感的上游失败换 Key 次数
  void addRotation(String prov) {
    final r = stats.putIfAbsent('rotations', () => <String, dynamic>{});
    if (r is Map) {
      r[prov] = (((r[prov] ?? 0) as num).toInt()) + 1;
    }
    _hourlyBucket(false, 0);
    addFailure();
  }

  /// v1.4.2：小时桶（s=成功 f=失败 t=tokens；保留最近 24 桶）
  void _hourlyBucket(bool success, int tokens) {
    final hourKey =
        '${(DateTime.now().millisecondsSinceEpoch ~/ 3600000) * 3600}';
    final hourly = stats.putIfAbsent('hourly', () => <String, dynamic>{});
    if (hourly is! Map) return;
    final b = hourly.putIfAbsent(
        hourKey, () => <String, dynamic>{'s': 0, 'f': 0, 't': 0});
    if (b is! Map) return;
    b[success ? 's' : 'f'] =
        (((b[success ? 's' : 'f'] ?? 0) as num).toInt()) + 1;
    if (tokens > 0) b['t'] = (((b['t'] ?? 0) as num).toInt()) + tokens;
    // prune：只留最近 24 桶
    final ks = hourly.keys.toList()..sort();
    while (ks.length > 24) {
      hourly.remove(ks.removeAt(0));
    }
  }

  void addFailure() {
    stats['failed_requests'] = (stats['failed_requests'] as int) + 1;
    markDirty();
  }
  /// v5 S-6：per-tool 按年分桶工具调用计数（年报 tools 段数据源）。
  /// stats['per_tool'][YYYY][toolName] = count；与 per_model 同风格。
  void addToolUsage(String tool, {bool success = true}) {
    if (tool.isEmpty) return;
    final perTool = stats.putIfAbsent('per_tool', () => <String, dynamic>{});
    if (perTool is! Map) return;
    final year = _now().substring(0, 4);
    final bucket = perTool.putIfAbsent(year, () => <String, dynamic>{});
    if (bucket is! Map) return;
    bucket[tool] = (((bucket[tool] ?? 0) as num).toInt()) + 1;
    if (!success) {
      final fails = perTool.putIfAbsent('failed_$year', () => <String, dynamic>{});
      if (fails is Map) {
        fails[tool] = (((fails[tool] ?? 0) as num).toInt()) + 1;
      }
    }
    markDirty();
  }
  /// v5 S-6：读取某年 per-tool 计数（年报 REST 层数据源；无数据空 Map）。
  Map<String, int> toolUsageOfYear(int year) {
    final perTool = stats['per_tool'];
    if (perTool is! Map) return <String, int>{};
    final bucket = perTool['$year'];
    if (bucket is! Map) return <String, int>{};
    return bucket.map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
  }

  /// 清零全部统计（含用量流水，供 /api/stats/reset 与设置页「清零统计」）
  void resetStats() {
    for (final k in stats.keys) {
      stats[k] = 0;
    }
    usageLog.clear();
    markDirty();
    log('info', 'stats', '统计已清零');
  }

  // ================= 批量操作（数据页 / 恢复默认） =================
  /// 恢复默认设置（不动对话/Key/记忆等业务数据）
  void resetConfig() {
    config = defaultConfig();
    markDirty();
    log('info', 'config', '已恢复默认设置');
  }

  /// 清空所有对话
  int clearConversations() {
    final n = conversations.length;
    conversations.clear();
    markDirty();
    log('warn', 'data', '已清空所有对话（$n 个）');
    return n;
  }

  /// 清空记忆库
  int clearMemories() {
    final n = memories.length;
    memories.clear();
    markDirty();
    log('warn', 'data', '已清空记忆库（$n 条）');
    return n;
  }

  /// 清空调试日志
  void clearLogs() {
    debugLogs.clear();
    log('info', 'logs', '日志已清空');
  }

  // ================= 查找辅助 =================
  Map<String, dynamic>? keyById(String kid) {
    for (final k in keys) {
      if (k['kid'] == kid) return k;
    }
    return null;
  }

  Map<String, dynamic>? modelById(String id) {
    for (final m in models) {
      if (m['id'] == id) return m;
    }
    return null;
  }

  Map<String, dynamic>? personaById(String id) {
    for (final p in personas) {
      if (p['id'] == id) return p;
    }
    return null;
  }

  Map<String, dynamic>? providerByName(String name) {
    for (final p in providers) {
      if (p['name'] == name) return p;
    }
    return null;
  }

  /// 网关配置段（cooldown / max_retry / route_mode / auth_*）
  Map<String, dynamic> get gatewayConfig {
    final g = config['gateway'];
    if (g is! Map<String, dynamic>) {
      config['gateway'] =
          g is Map ? Map<String, dynamic>.from(g) : <String, dynamic>{};
    }
    return config['gateway'] as Map<String, dynamic>;
  }

  /// Key 冷却懒恢复：cdUntil 已过的 cooling/invalid Key 自动回到 available。
  /// v1.4.17：invalid（401/403/配额隔离）到期同样恢复（与 llm/strategy 对齐，
  /// 旧实现只处理 cooling，导致 Key 页隔离状态永不自动解除）。
  /// 返回是否有状态变化（需要落盘）。
  bool recoverCooledKeys() {
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = false;
    for (final k in keys) {
      if (k['status'] != 'cooling' && k['status'] != 'invalid') continue;
      final until = (k['cdUntil'] as num?)?.toInt() ?? 0;
      // v1.4.19：超限自愈——cdUntil 超出现在 1h（历史版本巨值污染）直接
      // 恢复，不再死等 68 年（实测「倒计时完了状态还在」的存量病灶）
      if (until > now + 3600 * 1000) {
        k['status'] = 'available';
        k['cdUntil'] = null;
        k['lastErr'] = '';
        changed = true;
        log('warn', 'key',
            'Key ${k['dname'] ?? k['kid']} cdUntil 超限（${(until - now) ~/ 1000}s），自愈恢复');
        continue;
      }
      if (until > 0 && now >= until) {
        k['status'] = 'available';
        k['cdUntil'] = null;
        k['lastErr'] = '';
        changed = true;
        log('info', 'key', 'Key ${k['dname'] ?? k['kid']} 冷却结束，恢复可用');
      }
    }
    // v1.4.0：IP 限流到期自动解除；v1.4.19：超限（历史污染）一并清除
    ipLimitedUntil.removeWhere((prov, until) {
      if (until > now + 3600 * 1000) {
        log('warn', 'gateway', '提供商「$prov」IP 限流超限（历史污染），清除');
        return true;
      }
      if (now >= until) {
        log('info', 'gateway', '提供商「$prov」IP 限流解除');
        return true;
      }
      return false;
    });
    if (changed) markDirty();
    return changed;
  }

  // ================= v1.4.0：IP 限流检测 =================
  /// 判断某提供商是否处于 IP 限流冷却中（该提供商所有 Key 都不发请求）
  /// v1.4.19：超限防护——内存中的 until 若超出现在 1h（历史污染）视为无效
  bool isIpLimited(String prov) {
    final until = ipLimitedUntil[prov] ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (until > now + 3600 * 1000) {
      ipLimitedUntil.remove(prov);
      return false;
    }
    return until > now;
  }

  /// 标记提供商按 IP 限流：全部 Key 冷却 [seconds] 秒
  /// （v1.4.17：seconds 钳制 1~3600，防上游异常值导致超长冷却）
  void markIpLimited(String prov, int seconds) {
    seconds = seconds.clamp(1, 3600);
    final until =
        DateTime.now().millisecondsSinceEpoch + seconds * 1000;
    ipLimitedUntil[prov] = until;
    final cd = gatewayConfig['cooldown'] as int? ?? 30;
    final eff = seconds > 0 ? seconds : cd;
    for (final k in keys) {
      if (k['prov'] != prov) continue;
      k['status'] = 'cooling';
      k['cdUntil'] = until;
      k['lastErr'] = '检测到按 IP 限流（同源 Key 同步触发），全提供商冷却 ${eff}s';
    }
    log('warn', 'gateway',
        '检测到「$prov」按 IP 限流：多个 Key 同步触发 rpm，全部冷却 ${eff}s');
    markDirty();
  }

  static String _now() {
    final t = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}';
  }
}
