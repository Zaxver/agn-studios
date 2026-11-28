// v3 报告 7.3（第七十七批）：订阅登录三模式的纯函数模型层。
//
// 状态机 / 解析 / 格式化全部抽为纯 Dart（无 UI / 无网络），可在离线
// 环境（纯 test()，无 fake-async）完整单测；WebView 与 HTTP 由
// webview_screens.dart 注入。失败路径全部如实返回，绝不伪造授权态。
library;

import 'dart:convert';

/// 授权页三模式（v3 第七十七批）。
enum OAuthFlowMode { genericPkce, chatgpt, grok }

/// Grok 设备码会话状态（user_code / verification_uri / device_code）。
class GrokDeviceSession {
  const GrokDeviceSession({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
  });
  final String deviceCode;
  final String userCode;
  final String verificationUri;
}

/// 账号管理区的一行账号（GET /api/oauth/accounts 或 vault status 的条目）。
class OauthAccountRow {
  const OauthAccountRow({
    required this.id,
    required this.provider,
    required this.status,
    required this.createdAtMs,
    this.hasRefreshToken = false,
    this.expiresAtMs,
  });
  final String id;
  final String provider;
  final String status;
  final int createdAtMs;
  final bool hasRefreshToken;
  final int? expiresAtMs;
}

/// usage 查询结果展示模型（GET /api/account/<provider>/usage）。
class AccountUsageView {
  const AccountUsageView({
    required this.ok,
    required this.provider,
    this.email,
    this.plan,
    this.error,
    this.statusCode,
  });
  final bool ok;
  final String provider;
  final String? email;
  final String? plan;
  final String? error;
  final int? statusCode;
}

/// 模式切换纯函数：SegmentedButton 值 ↔ 枚举（非法值回落 genericPkce）。
OAuthFlowMode modeFromSegment(String v) {
  switch (v) {
    case 'chatgpt':
      return OAuthFlowMode.chatgpt;
    case 'grok':
      return OAuthFlowMode.grok;
    default:
      return OAuthFlowMode.genericPkce;
  }
}

String segmentOfMode(OAuthFlowMode m) {
  switch (m) {
    case OAuthFlowMode.chatgpt:
      return 'chatgpt';
    case OAuthFlowMode.grok:
      return 'grok';
    case OAuthFlowMode.genericPkce:
      return 'generic';
  }
}

/// Grok 设备码响应解析：start 接口返回 → 会话对象；缺字段如实 null
///（不伪造会话）。
GrokDeviceSession? parseGrokStartResponse(Map<String, dynamic> body) {
  if (body['ok'] != true) return null;
  final deviceCode = body['device_code']?.toString() ?? '';
  final userCode = body['user_code']?.toString() ?? '';
  final uri = body['verification_uri']?.toString() ?? '';
  if (deviceCode.isEmpty || userCode.isEmpty) return null;
  return GrokDeviceSession(
    deviceCode: deviceCode,
    userCode: userCode,
    verificationUri: uri,
  );
}

/// Grok 用户码展示格式：大字号文本用，原样返回（RFC 8628 user_code
/// 本身就是「XXXX-XXXX」短横线分段大写）；空值如实空串。
String grokUserCodeDisplay(String? userCode) =>
    (userCode ?? '').trim().toUpperCase();

/// 账号列表解析：GET /api/oauth/accounts 返回的 JSON → 行列表；
/// 非法条目如实跳过（不伪造行）。vault status() 的 accounts 条目
/// （provider + created_at_ms，无 id）以 provider 作为 id 展示。
List<OauthAccountRow> parseAccountList(Map<String, dynamic> body) {
  final accounts = body['accounts'];
  if (accounts is! List) return const <OauthAccountRow>[];
  final out = <OauthAccountRow>[];
  for (final e in accounts) {
    if (e is! Map) continue;
    final m = Map<String, dynamic>.from(e);
    final id = m['id']?.toString() ?? m['provider']?.toString() ?? '';
    final provider = m['provider']?.toString() ?? '';
    if (id.isEmpty || provider.isEmpty) continue;
    out.add(OauthAccountRow(
      id: id,
      provider: provider,
      status: m['status']?.toString() ??
          (m['expired'] == true ? 'expired' : 'active'),
      createdAtMs: m['created_at_ms'] is int ? m['created_at_ms'] as int : 0,
      hasRefreshToken: m['has_refresh_token'] == true,
      expiresAtMs: m['expires_at_ms'] is int ? m['expires_at_ms'] as int : null,
    ));
  }
  return out;
}

/// usage 响应解析：{ok, provider, email?, plan?, error?, status_code?} →
/// 展示模型。
AccountUsageView parseUsageResponse(Map<String, dynamic> body) {
  return AccountUsageView(
    ok: body['ok'] == true,
    provider: body['provider']?.toString() ?? '',
    email: body['email']?.toString(),
    plan: body['plan']?.toString(),
    error: body['error']?.toString(),
    statusCode: body['status_code'] is int ? body['status_code'] as int : null,
  );
}

/// usage 查询后端的路径：provider 名直拼（后端按 <id>=provider 分派）。
String usagePathOf(String provider) =>
    '/api/account/${Uri.encodeComponent(provider.trim())}/usage';

/// revoke 后端的路径：账号 id 直拼。
String revokePathOf(String accountId) =>
    '/api/oauth/accounts/${Uri.encodeComponent(accountId)}/revoke';

/// 创建时间展示：ms 时间戳 → 「YYYY-MM-DD HH:mm」；0/未知返回 '-'。
String formatCreatedAt(int ms) {
  if (ms <= 0) return '-';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} '
      '${two(d.hour)}:${two(d.minute)}';
}

/// 状态徽章颜色档位：active 绿 / expired 橙 / revoked 灰 / 其余蓝。
int statusBadgeTone(String status) {
  switch (status) {
    case 'active':
      return 0;
    case 'expired':
    case 'refresh_failed':
      return 1;
    case 'revoked':
      return 2;
    default:
      return 3;
  }
}

/// REST body 便捷：后端多数端点收 JSON 对象字符串。
String encodeBody(Map<String, dynamic> body) => jsonEncode(body);
