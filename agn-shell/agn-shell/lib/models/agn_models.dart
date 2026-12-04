/// AGN data models — mirror the Rust core types for the Flutter UI.

/// v4 需求清单六章（第一百批）：会话模式三态（与服务端
/// conversation_meta.dart 的 kConversationModes 同构、同名称同取值）。
/// chat = 纯聊天（气泡强制/隐藏思考/预设回答，行为归 101/102 批）；
/// code = 编码/工具模式（现状形态）；dual = 双模式兼容。
const List<String> kConvModes = <String>['chat', 'code', 'dual'];
const String kDefaultConvMode = 'code';

/// 模式值归一：命中白名单返回规范化小写值，否则 null（不抛异常）。
String? normalizeConvMode(dynamic v) {
  if (v == null) return null;
  final s = v.toString().trim().toLowerCase();
  return kConvModes.contains(s) ? s : null;
}

/// 模式锁定判定纯函数：会话一旦有消息（发起过会话）即锁定，不可再改。
/// messages 为空（新建/空会话）才允许选模式——六章规格。
bool isConvModeLocked(List<dynamic> messages) => messages.isNotEmpty;

class Conversation {
  final String id;
  final String title;
  final List<ChatMessage> messages;
  /// 分组（v1.4.0：'归档' = 长按菜单归档，侧滑栏列表隐藏）
  final String group;
  final String createdAt;
  final String updatedAt;
  final String? workspace;
  /// v4 审计批（第 96 批）：会话元数据镜像（服务端 conversation_meta
  /// v1.4.25——meta 子对象优先、顶层兼容，[_convFromRemote] 解析时归一）。
  final String folder;
  final bool favorite;
  final bool locked;
  /// v5 P2-6：归档态（meta.archived 优先、顶层兼容）——归档语义统一：
  /// 归档 = archived:true + group:'归档' 双写，侧栏 hiddenInDrawer 双读。
  final bool archived;
  /// v4 需求清单六章（第一百批）：会话模式 'chat'/'code'/'dual'，
  /// 缺省 'code'（与服务端 meta.mode 默认一致）。发起会话后不可更改。
  final String mode;
  /// v5 审计 P0-1/P0-2：父会话 id（子代理子会话专用；普通会话为空串）。
  final String parent;
  /// v5 审计 P0-1/P0-2：子代理 meta（meta.sub_agent：agent_id/status/
  /// rounds/elapsed_ms/depth；普通会话为 null——非子会话判定依据）。
  final Map<String, dynamic>? subAgentMeta;
  /// v5 P1-9：会话标签（服务端 meta.tags 已就绪，96 批遗留的断链层）。
  /// 供长按菜单编辑 + 侧栏筛选档（tag 档）。
  final List<String> tags;
  Conversation({
    required this.id,
    required this.title,
    this.messages = const [],
    this.group = '',
    this.createdAt = '',
    this.updatedAt = '',
    this.workspace,
    this.folder = '',
    this.favorite = false,
    this.locked = false,
    this.archived = false,
    this.mode = kDefaultConvMode,
    this.parent = '',
    this.subAgentMeta,
    this.tags = const [],
  });
  /// v5 审计 P0-2：是否为子代理子会话（group='子代理' 或 meta.sub_agent）。
  bool get isSubAgentConv =>
      group == '子代理' || subAgentMeta != null;
  /// 归档会话：副本 + 新 group（group 为 final，归档时整体替换）
  /// v4 第 96 批：copyWith 追加元数据可选参（收藏/锁定/文件夹切换用，
  /// 缺省参数不传则原值保留，既有调用点零破坏）。
  /// v4 第 101 批：追加 mode 可选参（chat 模式气泡渲染用）。
  /// v5 P1-9：追加 tags 可选参（长按菜单 tag 编辑用）。
  /// v5 P2-6：追加 archived 可选参（归档双写语义统一用）。
  Conversation copyWith(
          {String? group,
          String? folder,
          bool? favorite,
          bool? locked,
          bool? archived,
          String? mode,
          String? parent,
          Map<String, dynamic>? subAgentMeta,
          List<String>? tags}) =>
      Conversation(
        id: id, title: title, messages: messages,
        group: group ?? this.group, createdAt: createdAt,
        updatedAt: updatedAt, workspace: workspace,
        folder: folder ?? this.folder,
        favorite: favorite ?? this.favorite,
        locked: locked ?? this.locked,
        archived: archived ?? this.archived,
        mode: mode ?? this.mode,
        parent: parent ?? this.parent,
        subAgentMeta: subAgentMeta ?? this.subAgentMeta,
        tags: tags ?? this.tags,
);

  factory Conversation.fromJson(Map<String, dynamic> json) {
    // v4 第一百批：mode 解析——meta.mode 优先、顶层 mode 兼容、非法/缺失
    // 回退 code（与第 96 批 folder/favorite/locked 的归一读法同构）。
    final metaJson = json['meta'];
    dynamic rawMode = json['mode'];
    if (metaJson is Map && metaJson['mode'] != null) {
      rawMode = metaJson['mode'];
    }
    // v5 审计 P0-1/P0-2：子代理子会话字段（parent + meta.sub_agent）。
    final saMeta = (metaJson is Map && metaJson['sub_agent'] is Map)
        ? Map<String, dynamic>.from(metaJson['sub_agent'] as Map)
        : null;
    // v5 P1-9：tags 解析——meta.tags 优先、顶层兼容（与服务端
    // conversation_meta.dart 双向镜像同构），非 List/元素非字符串剔除。
    dynamic rawTags = json['tags'];
    if (metaJson is Map && metaJson['tags'] != null) {
      rawTags = metaJson['tags'];
    }
    final tags = rawTags is List
        ? rawTags.map((e) => e.toString().trim()).where((s) => s.isNotEmpty)
            .toList()
        : const <String>[];
    // v5 P2-6：archived 解析——meta.archived 优先、顶层兼容（服务端
    // conversation_meta 返 archived bool，旧客户端只写 group 双轨并存）。
    dynamic rawArchived = json['archived'];
    if (metaJson is Map && metaJson['archived'] != null) {
      rawArchived = metaJson['archived'];
    }
    final archived = rawArchived is bool
        ? rawArchived
        : rawArchived is String && rawArchived.toLowerCase().trim() == 'true';
    return Conversation(
      id: json['id'] ?? '',
      title: json['title'] ?? 'New Chat',
      messages: (json['messages'] as List?)
          ?.map((m) => ChatMessage.fromJson(m))
          .toList() ??
          [],
      group: json['group'] ?? '',
      createdAt: json['created_at'] ?? json['createdAt'] ?? '',
      updatedAt: json['updated_at'] ?? json['updatedAt'] ?? '',
      workspace: json['workspace'],
      archived: archived,
      mode: normalizeConvMode(rawMode) ?? kDefaultConvMode,
      // v5 审计 P0-1/P0-2：子代理子会话字段。
      parent: (json['parent'] ?? '').toString(),
      subAgentMeta: saMeta,
      tags: tags,
    );
  }
}

/// v1.4.22：附件「存储名 → 可读显示名」。
/// 上传时格式为 `up-<毫秒时间戳>-<原文件名>`（见 agn_api.attachmentUpload），
/// 历史消息里只有存储名，直接展示会带一长串无意义时间戳前缀。
String attachmentDisplayName(String stored) {
  final m = RegExp(r'^up-\d+-').firstMatch(stored);
  return (m != null && stored.length > m.end) ? stored.substring(m.end) : stored;
}

/// v1.4.22：按扩展名判断附件是否为可预览图片（大小写不敏感）。
bool attachmentIsImage(String name) {
  final n = name.toLowerCase();
  return n.endsWith('.png') ||
      n.endsWith('.jpg') ||
      n.endsWith('.jpeg') ||
      n.endsWith('.gif') ||
      n.endsWith('.webp') ||
      n.endsWith('.bmp');
}

class ChatMessage {
  final String id;
  final String role;
  final String content;
  final List<ToolCall>? toolCalls;
  final String? toolCallId;
  final TokenUsage? usage;
  final String timestamp;
  /// 思考过程（reasoning 内容，AI 消息专用；渲染为可折叠「思考」卡片）
  final String? thinking;
  /// 思考耗时（毫秒，服务端实测首 token 前耗时；无则null）
  final int? thinkingMs;
  /// 附件存储名（服务端 uploads/ 内，编辑重发时随消息重传）
  final List<String>? attachments;
  /// v1.2.2：同位置的其它版本（重新生成分支，内存级；可左右切换查看）
  List<ChatMessage>? alts;
  /// v1.4.0：分支快照——该消息之后被归档的整段对话（含该消息旧版本之后的
  /// 全部消息）。切换 < i/n > 时替换显示"此位置之后"的消息列表。
  /// [branchSnapshots] 的第 i 项 = 分支 i+1 的消息列表。
  List<List<ChatMessage>>? branchSnapshots;
  /// v1.4.12：有序内容块——[{kind:'thinking',text}, {kind:'text',text},
  /// {kind:'tool',call:{id,name,arguments,output,success,at}}] 按时间序。
  /// 历史消息按序渲染，多个思考/工具块不再互相覆盖；空/缺省走旧格式渲染。
  final List<Map<String, dynamic>>? parts;
  /// v1.4.34 审计 R5：流式中断恢复标记——进程被杀后启动时由
  /// stream_journal 恢复出的半成品消息（后端打 interrupted: true），
  /// 气泡渲染「上次生成中断」提示；正常消息缺省为 false。
  final bool interrupted;
  /// v5 P1-25：消息类型标记（后端 type='summary' = 上下文摘要消息）。
  /// 空 = 普通消息（既有渲染路径零变化）；'summary' = 摘要卡片。
  final String type;
  ChatMessage({
    required this.id,
    required this.role,
    required this.content,
    this.toolCalls,
    this.toolCallId,
    this.usage,
    this.timestamp = '',
    this.thinking,
    this.thinkingMs,
    this.attachments,
    this.alts,
    this.branchSnapshots,
    this.parts,
    this.interrupted = false,
    this.type = '',
  });

  /// v1.4.13：仅替换 id 用（done 后对齐服务端消息 id，不重渲染、不吞内容）
  ChatMessage copyWith({String? id, List<Map<String, dynamic>>? parts}) => ChatMessage(
        id: id ?? this.id,
        role: role,
        content: content,
        toolCalls: toolCalls,
        toolCallId: toolCallId,
        usage: usage,
        timestamp: timestamp,
        thinking: thinking,
        thinkingMs: thinkingMs,
        attachments: attachments,
        alts: alts,
        branchSnapshots: branchSnapshots,
        parts: parts ?? this.parts,
        interrupted: interrupted,
        type: type,
      );

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    return ChatMessage(
      id: json['id'] ?? '',
      role: json['role'] ?? 'user',
      content: json['content'] ?? '',
      toolCalls: (json['tool_calls'] as List?)
          ?.map((tc) => ToolCall.fromJson(tc))
          .toList(),
      toolCallId: json['tool_call_id'],
      usage: json['usage'] != null ? TokenUsage.fromJson(json['usage']) : null,
      timestamp: json['timestamp'] ?? '',
      thinking: json['thinking'],
      thinkingMs: (json['thinking_ms'] as num?)?.toInt(),
      attachments: (json['attachments'] as List?)
          ?.map((a) => a.toString())
          .toList(),
      alts: (json['alts'] as List?)
          ?.map((a) => ChatMessage.fromJson(Map<String, dynamic>.from(a)))
          .toList(),
      branchSnapshots: (json['branch_snapshots'] as List?)
          ?.map((b) => (b as List)
              .map((m) => ChatMessage.fromJson(Map<String, dynamic>.from(m)))
              .toList())
          .toList(),
      parts: (json['parts'] as List?)
          ?.map((p) {
            final m = Map<String, dynamic>.from(p as Map);
            // v1.4.18：tool 块的 call 必须转 ToolCall——旧实现保持 Map，
            // 历史重取后渲染端 `is ToolCall` 判定失败，工具卡静默消失
            //（生成失败重取后「已生成内容被吞」的根因之一）
            if (m['call'] is Map) {
              m['call'] = ToolCall.fromJson(
                  Map<String, dynamic>.from(m['call'] as Map));
            }
            return m;
          })
          .toList(),
      // v1.4.34 审计 R5：后端恢复出的半成品消息带 interrupted: true
      interrupted: json['interrupted'] == true,
      // v5 P1-25：摘要消息类型标记（空 = 普通消息，既有行为零变化）
      type: json['type']?.toString() ?? '',
    );
  }

  /// v1.4.0：落库序列化（alts / branch_snapshots / tool_calls.at 位置）
  Map<String, dynamic> toPersistJson() => {
        'id': id,
        'role': role,
        'content': content,
        'timestamp': timestamp,
        if (thinking != null) 'thinking': thinking,
        if (thinkingMs != null) 'thinking_ms': thinkingMs,
        if (usage != null)
          'usage': {
            'prompt_tokens': usage!.promptTokens,
            'completion_tokens': usage!.completionTokens,
            'total_tokens': usage!.totalTokens,
            // v1.4.9：计时字段随分支快照落库（切回旧版本统计不丢）
            if (usage!.timeToFirstTokenMs != null)
              'time_to_first_token_ms': usage!.timeToFirstTokenMs,
            if (usage!.tokensPerSecond != null)
              'tokens_per_second': usage!.tokensPerSecond,
            if (usage!.durationMs != null) 'duration_ms': usage!.durationMs,
          },
        if (attachments != null) 'attachments': attachments,
        if (toolCalls != null)
          'tool_calls': [
            for (final t in toolCalls!)
              {
                'id': t.id,
                'name': t.name,
                'arguments': t.arguments,
                if (t.result != null) 'output': t.result,
                if (t.success != null) 'success': t.success,
                if (t.at != null) 'at': t.at,
              }
          ],
        if (alts != null) 'alts': [for (final a in alts!) a.toPersistJson()],
        if (parts != null && parts!.isNotEmpty) 'parts': parts,
        // v1.4.34 审计 R5：中断标记随落库往返保留（编辑/分支归档不丢提示）
        if (interrupted) 'interrupted': true,
        // v5 P1-25：消息类型随落库往返保留（summary 摘要卡片往返不丢标记）
        if (type.isNotEmpty) 'type': type,
        if (branchSnapshots != null)
          'branch_snapshots': [
            for (final b in branchSnapshots!)
              [for (final m in b) m.toPersistJson()]
          ],
      };
}

class ToolCall {
  final String id;
  final String name;
  final dynamic arguments;
  final String? result;
  final bool? success;
  /// v1.4.0：调用位置（该工具调用发生时已生成的文本长度；
  /// 卡片插入到响应流的这个位置，而不是消息末尾）
  final int? at;

  ToolCall({
    required this.id,
    required this.name,
    required this.arguments,
    this.result,
    this.success,
    this.at,
  });

  factory ToolCall.fromJson(Map<String, dynamic> json) {
    return ToolCall(
      id: json['id'] ?? '',
      name: json['name'] ?? '',
      arguments: json['arguments'],
      // v1.2.5：后端落库字段为 output（事件流为 result），两者兼容
      result: json['result'] ?? json['output'],
      success: json['success'],
      at: (json['at'] as num?)?.toInt(),
    );
  }

  /// v1.4.18：序列化（parts 落库本地持久化时 jsonEncode 需要——
  /// 旧实现 ToolCall 无 toJson，jsonEncode(parts) 直接抛
  /// JsonUnsupportedObjectError，本地持久化静默失败）
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'arguments': arguments,
        if (result != null) 'output': result,
        if (success != null) 'success': success,
        if (at != null) 'at': at,
      };
}

class TokenUsage {
  final int promptTokens;
  final int completionTokens;
  final int totalTokens;
  final int? timeToFirstTokenMs;
  final double? tokensPerSecond;
  /// v1.4.9：整轮生成用时（毫秒，服务端实测；消息 nerd line 显示）
  final int? durationMs;

  TokenUsage({
    required this.promptTokens,
    required this.completionTokens,
    required this.totalTokens,
    this.timeToFirstTokenMs,
    this.tokensPerSecond,
    this.durationMs,
  });

  factory TokenUsage.fromJson(Map<String, dynamic> json) {
    return TokenUsage(
      promptTokens: (json['prompt_tokens'] ?? 0) as int,
      completionTokens: (json['completion_tokens'] ?? 0) as int,
      totalTokens: (json['total_tokens'] ?? 0) as int,
      timeToFirstTokenMs: json['time_to_first_token_ms']?.toInt(),
      tokensPerSecond: (json['tokens_per_second'] as num?)?.toDouble(),
      durationMs: (json['duration_ms'] as num?)?.toInt(),
    );
  }
}

/// Conversation status shown in sidebar (green/yellow/red dot).
enum ConvStatus { idle, generating, waitingUser, retrying, networkRetry, error }

/// Key status for the gateway key pool panel.
class KeyStatusInfo {
  final String providerName;
  final String keyId;
  final String keyLabel;
  final String status; // available, cooling, networkerror, invalid, unused
  final int? cooldownRemaining;
  final String? lastError;

  KeyStatusInfo({
    required this.providerName,
    required this.keyId,
    required this.keyLabel,
    required this.status,
    this.cooldownRemaining,
    this.lastError,
  });

  factory KeyStatusInfo.fromJson(Map<String, dynamic> json) {
    return KeyStatusInfo(
      providerName: json['provider_name'] ?? '',
      keyId: json['key_id'] ?? '',
      keyLabel: json['key_label'] ?? '',
      status: json['status'] ?? 'unused',
      cooldownRemaining: json['cooldown_remaining']?.toInt(),
      lastError: json['last_error'],
    );
  }
}

/// API Key 池条目 —— 字段对齐网关API Key 页。
///
/// 对应网关表格列：名字 / Key / 提供商 / 智能冷却时长 / 状态 / RPM / TPM /
/// 利用率 / avg_TFTT / token 余额 / 账单 / 请求数 / 最近错误。
class ApiKeyInfo {
  final String kid;          // 内部 id
  final String dname;        // 显示名（留空显示掩码）
  final String realKey;      // Key 本体（复制/显示用）
  final String prov;         // 提供商名称
  final String status;       // available / cooling / invalid
  final int cdDur;           // 智能冷却时长（秒）
  final int rpm;
  final int tpm;
  final double? util;        // 利用率 0~1
  final int? tftt;           // 平均首字延迟 ms
  final double tb;           // token 余额
  final double bb;           // 账单余额
  final int req;             // 请求数
  final String lastErr;      // 最近错误（完整保留，不截断）
  final int coolUntil;       // 冷却到期 epoch 秒（0=不在冷却）；倒计时与自动恢复提示

  ApiKeyInfo({
    required this.kid,
    required this.dname,
    required this.realKey,
    required this.prov,
    required this.status,
    this.cdDur = 60,
    this.rpm = 0,
    this.tpm = 0,
    this.util,
    this.tftt,
    this.tb = 0,
    this.bb = 0,
    this.req = 0,
    this.lastErr = '',
    this.coolUntil = 0,
  });

  bool get valid => status != 'invalid';
  bool get cooling => status == 'cooling';

  /// 冷却剩余秒数（>0 = 冷却中带倒计时；到期后服务端懒恢复）
  /// v1.4.1：修运算符优先级 bug——旧式 `coolUntil - nowMs ~/ 1000` 把
  /// ms 时间戳减去秒级时间戳，显示成约 17.9 亿秒（实测 10 亿秒假冷却）。
  int get coolLeft {
    if (!cooling || coolUntil <= 0) return 0;
    final left = (coolUntil - DateTime.now().millisecondsSinceEpoch) ~/ 1000;
    return left > 0 ? left : 0;
  }

  String get masked {
    if (realKey.length <= 8) return '••••';
    return '${realKey.substring(0, 4)}${'•' * 8}${realKey.substring(realKey.length - 4)}';
  }

  String get displayName => dname.isNotEmpty ? dname : masked;

  ApiKeyInfo copyWith({
    String? dname,
    String? realKey,
    String? prov,
    String? status,
    int? cdDur,
    int? rpm,
    int? tpm,
    double? util,
    int? tftt,
    double? tb,
    double? bb,
    int? req,
    String? lastErr,
  }) {
    return ApiKeyInfo(
      kid: kid,
      dname: dname ?? this.dname,
      realKey: realKey ?? this.realKey,
      prov: prov ?? this.prov,
      status: status ?? this.status,
      cdDur: cdDur ?? this.cdDur,
      rpm: rpm ?? this.rpm,
      tpm: tpm ?? this.tpm,
      util: util ?? this.util,
      tftt: tftt ?? this.tftt,
      tb: tb ?? this.tb,
      bb: bb ?? this.bb,
      req: req ?? this.req,
      lastErr: lastErr ?? this.lastErr,
    );
  }

  Map<String, dynamic> toJson() => {
        'kid': kid,
        'dname': dname,
        'real_key': realKey,
        'prov': prov,
        'status': status,
        'cd_dur': cdDur,
        'rpm': rpm,
        'tpm': tpm,
        'util': util,
        'tftt': tftt,
        'tb': tb,
        'bb': bb,
        'req': req,
        'last_err': lastErr,
      };

  factory ApiKeyInfo.fromJson(Map<String, dynamic> json) => ApiKeyInfo(
        kid: json['kid'] ?? '',
        dname: json['dname'] ?? '',
        realKey: json['real_key'] ?? '',
        prov: json['prov'] ?? '',
        status: json['status'] ?? 'available',
        cdDur: json['cd_dur'] ?? 60,
        rpm: json['rpm'] ?? 0,
        tpm: json['tpm'] ?? 0,
        util: (json['util'] as num?)?.toDouble(),
        tftt: json['tftt']?.toInt(),
        tb: (json['tb'] as num?)?.toDouble() ?? 0,
        bb: (json['bb'] as num?)?.toDouble() ?? 0,
        req: json['req'] ?? 0,
        lastErr: json['last_err'] ?? '',
      );
}

/// Model info from /api/models.
class ModelInfo {
  final String id;
  final String provider;
  final int? contextLength;
  final bool supportsImages;

  ModelInfo({
    required this.id,
    required this.provider,
    this.contextLength,
    this.supportsImages = false,
  });

  factory ModelInfo.fromJson(Map<String, dynamic> json) {
    return ModelInfo(
      id: json['id'] ?? '',
      provider: json['provider'] ?? '',
      contextLength: json['context_length']?.toInt(),
      supportsImages: json['supports_images'] ?? false,
    );
  }
}

/// Skill info from /api/skills.
/// v1.4.11：技能=提示词包（prompt 启用后注入 system）；source 标记加载来源
/// （repo=内置仓库 / file=本地文件 / url=远程地址）。
class SkillInfo {
  final String name;
  final String description;
  final String version;
  final bool enabled;
  final String source;
  final String prompt;

  const SkillInfo({
    required this.name,
    required this.description,
    required this.version,
    required this.enabled,
    this.source = '',
    this.prompt = '',
  });

  factory SkillInfo.fromJson(Map<String, dynamic> json) {
    return SkillInfo(
      name: json['name'] ?? '',
      description: (json['description'] ?? json['desc'] ?? '') as String,
      version: json['version'] ?? '',
      enabled: json['enabled'] ?? true,
      source: (json['source'] ?? '') as String,
      prompt: (json['prompt'] ?? '') as String,
    );
  }
}

/// Gateway config.
class ProviderInfo {
  final String id;
  final String name;
  final String baseUrl;
  final int keyCount;

  ProviderInfo({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.keyCount = 0,
  });

  factory ProviderInfo.fromJson(Map<String, dynamic> json) {
    return ProviderInfo(
      id: json['id'] ?? '',
      name: json['name'] ?? '',
      baseUrl: json['base_url'] ?? '',
      keyCount: (json['keys'] as List?)?.length ?? 0,
    );
  }
}

/// Generation status shown during LLM response.
class GenStatus {
  /// generating, retrying, connecting, summary, searching, network, error, idle
  final String state;
  final int? current;
  final int? total;
  final String? message;
  /// v1.2.1：重试详情 {i, total, kind: key|net, tried, keys}
  final Map<String, dynamic>? retry;

  GenStatus(
      {required this.state,
      this.current,
      this.total,
      this.message,
      this.retry});

  factory GenStatus.fromJson(Map<String, dynamic> json) {
    return GenStatus(
      state: json['state'] ?? 'idle',
      current: (json['current'] as num?)?.toInt(),
      total: (json['total'] as num?)?.toInt(),
      message: json['message'] as String?,
      retry: json['retry'] is Map
          ? Map<String, dynamic>.from(json['retry'] as Map)
          : null,
    );
  }

  /// 重试类型：key（Key 冷却轮换，黄色）/ net（网络重试，红色）
  String get retryKind =>
      (retry?['kind'] as String?) ?? (state == 'network' ? 'net' : 'key');
}