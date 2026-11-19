// v1.4.25 / 后端纯函数层：云同步（WebDAV / S3 SigV4）、备份计划、定时触发。
// 仅依赖 Dart SDK + package:crypto，不接线、不做 IO，便于独立回归测试。
import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart';

// ---------------------------------------------------------------------------
// 通用小工具（容错 / 编码）
// ---------------------------------------------------------------------------

String _asStr(dynamic v, String d) => v is String ? v : d;

int _asInt(dynamic v, int d) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? d;
  return d;
}

bool _asBool(dynamic v, bool d) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.toLowerCase().trim();
    if (s == 'true' || s == '1' || s == 'yes') return true;
    if (s == 'false' || s == '0' || s == 'no' || s.isEmpty) return false;
  }
  return d;
}

/// 大小写不敏感且保持插入顺序的 HTTP 头容器。
/// 键统一以小写存放（便于整体比较 / 序列化），但取值时可用任意大小写。
Map<String, String> _headers() => LinkedHashMap<String, String>(
      equals: (a, b) => a.toLowerCase() == b.toLowerCase(),
      hashCode: (k) => k.toLowerCase().hashCode,
    );

/// 按路径段做 Uri.encodeComponent，保留 '/' 分隔符。
String _encodePath(String s) =>
    s.split('/').map(Uri.encodeComponent).join('/');

String _pad2(int n) => n.toString().padLeft(2, '0');

String _ymdHms(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}${_pad2(d.month)}${_pad2(d.day)}-'
    '${_pad2(d.hour)}${_pad2(d.minute)}${_pad2(d.second)}';

// ---------------------------------------------------------------------------
// SyncTarget
// ---------------------------------------------------------------------------

/// 单个云同步目标配置。kind: 'webdav' | 's3' | 'local'。
class SyncTarget {
  final String kind;
  final String url;
  final String username;
  final String password;
  final String bucket;
  final String region;
  final String accessKey;
  final String secretKey;
  final String prefix;

  const SyncTarget({
    required this.kind,
    this.url = '',
    this.username = '',
    this.password = '',
    this.bucket = '',
    this.region = 'us-east-1',
    this.accessKey = '',
    this.secretKey = '',
    this.prefix = 'agn',
  });

  /// 容错反序列化：未知 kind 一律回落为 'local'，字段类型不符回落到缺省值。
  factory SyncTarget.fromMap(Map<String, dynamic> m) {
    final k = _asStr(m['kind'], 'local');
    return SyncTarget(
      kind: const {'webdav', 's3', 'local'}.contains(k) ? k : 'local',
      url: _asStr(m['url'], ''),
      username: _asStr(m['username'], ''),
      password: _asStr(m['password'], ''),
      bucket: _asStr(m['bucket'], ''),
      region: _asStr(m['region'], 'us-east-1'),
      accessKey: _asStr(m['accessKey'], ''),
      secretKey: _asStr(m['secretKey'], ''),
      prefix: _asStr(m['prefix'], 'agn'),
    );
  }

  static String _mask(String v) => v.isEmpty ? '' : '***';

  /// 供 UI 展示：不含 secretKey / password 明文。
  Map<String, dynamic> toMap() => {
        'kind': kind,
        'url': url,
        'username': username,
        'password': _mask(password),
        'bucket': bucket,
        'region': region,
        'accessKey': accessKey,
        'secretKey': _mask(secretKey),
        'prefix': prefix,
      };

  /// 供持久化：完整含密钥。
  Map<String, dynamic> toSecretMap() => {
        'kind': kind,
        'url': url,
        'username': username,
        'password': password,
        'bucket': bucket,
        'region': region,
        'accessKey': accessKey,
        'secretKey': secretKey,
        'prefix': prefix,
      };
}

/// 一个待发送的同步 HTTP 请求描述（纯数据，不发起 IO）。
class SyncRequest {
  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final List<int>? body;

  const SyncRequest({
    required this.method,
    required this.uri,
    this.headers = const <String, String>{},
    this.body,
  });
}

// ---------------------------------------------------------------------------
// WebDAV
// ---------------------------------------------------------------------------

String _davBase(SyncTarget t) => t.url.replaceAll(RegExp(r'/+$'), '');

Uri _davUri(SyncTarget t, String remoteName) => Uri.parse(
    '${_davBase(t)}/${_encodePath(t.prefix)}/${_encodePath(remoteName)}');

Uri _davCollectionUri(SyncTarget t) =>
    Uri.parse('${_davBase(t)}/${_encodePath(t.prefix)}');

void _addBasic(Map<String, String> h, SyncTarget t) {
  if (t.username.isEmpty) return;
  h['authorization'] =
      'Basic ${base64.encode(utf8.encode('${t.username}:${t.password}'))}';
}

/// PUT 上传：Authorization(Basic, user 为空则省略) / content-type / content-length。
SyncRequest buildWebDavPut(SyncTarget t, String remoteName, List<int> bytes) {
  final h = _headers();
  _addBasic(h, t);
  h['content-type'] = 'application/octet-stream';
  h['content-length'] = bytes.length.toString();
  return SyncRequest(
      method: 'PUT', uri: _davUri(t, remoteName), headers: h, body: bytes);
}

/// GET 下载：同一 URL，带 Basic 认证。
SyncRequest buildWebDavGet(SyncTarget t, String remoteName) {
  final h = _headers();
  _addBasic(h, t);
  return SyncRequest(method: 'GET', uri: _davUri(t, remoteName), headers: h);
}

/// PROPFIND 列目录：Depth: 1，带 Basic 认证。
SyncRequest buildWebDavList(SyncTarget t) {
  final h = _headers();
  _addBasic(h, t);
  h['depth'] = '1';
  return SyncRequest(
      method: 'PROPFIND', uri: _davCollectionUri(t), headers: h);
}

/// 从 multistatus XML 抽 <d:href> 文本，去掉 URL 前缀与目录项，去空去重后换行分隔。
/// 任何畸形输入都返回安全结果，绝不抛异常。
String parseWebDavList(String xmlBody) {
  final re = RegExp(
    r'<(?:[A-Za-z_][\w.\-]*:)?href\b[^>]*>(.*?)</(?:[A-Za-z_][\w.\-]*:)?href\s*>',
    caseSensitive: false,
    dotAll: true,
  );
  final seen = <String>{};
  final names = <String>[];
  for (final m in re.allMatches(xmlBody)) {
    var href = (m.group(1) ?? '').trim();
    if (href.isEmpty) continue;
    final q = href.indexOf('?');
    if (q >= 0) href = href.substring(0, q);
    final frag = href.indexOf('#');
    if (frag >= 0) href = href.substring(0, frag);
    if (href.endsWith('/')) continue; // 目录项 / 集合自身
    var decoded = href;
    try {
      decoded = Uri.decodeComponent(href);
    } catch (_) {
      // 保留原串
    }
    var name = decoded;
    final slash = name.lastIndexOf('/');
    if (slash >= 0) name = name.substring(slash + 1);
    name = name.trim();
    if (name.isEmpty) continue;
    if (seen.add(name)) names.add(name);
  }
  return names.join('\n');
}

// ---------------------------------------------------------------------------
// S3 SigV4
// ---------------------------------------------------------------------------

List<int> _hmacBytes(List<int> key, String data) =>
    Hmac(sha256, key).convert(utf8.encode(data)).bytes;

String _sigV4(
    String secretKey, String date, String region, String stringToSign) {
  final kDate = _hmacBytes(utf8.encode('AWS4$secretKey'), date);
  final kRegion = _hmacBytes(kDate, region);
  final kService = _hmacBytes(kRegion, 's3');
  final kSigning = _hmacBytes(kService, 'aws4_request');
  return Hmac(sha256, kSigning).convert(utf8.encode(stringToSign)).toString();
}

/// AWS SigV4 PUT：传入固定 [now] 可得到确定性签名，便于回归测试。
SyncRequest buildS3Put(SyncTarget t, String remoteName, List<int> bytes,
    {DateTime? now}) {
  final stamp = (now ?? DateTime.now()).toUtc();
  final amzdate =
      '${stamp.year.toString().padLeft(4, '0')}${_pad2(stamp.month)}${_pad2(stamp.day)}'
      'T${_pad2(stamp.hour)}${_pad2(stamp.minute)}${_pad2(stamp.second)}Z';
  final date = amzdate.substring(0, 8);
  final payloadHash = sha256.convert(bytes).toString();

  final endpoint = t.url.isNotEmpty
      ? t.url.replaceAll(RegExp(r'/+$'), '')
      : 'https://${t.bucket}.s3.${t.region}.amazonaws.com';
  final keyPath = '${_encodePath(t.prefix)}/${_encodePath(remoteName)}';
  final uri = Uri.parse('$endpoint/$keyPath');
  final host = uri.host;

  final signedHeaders = 'host;x-amz-content-sha256;x-amz-date';
  final canonicalUri = '/${Uri.encodeComponent(t.bucket)}/$keyPath';
  final canonicalRequest = [
    'PUT',
    canonicalUri,
    '', // canonical query string
    'host:$host',
    'x-amz-content-sha256:$payloadHash',
    'x-amz-date:$amzdate',
    '', // canonical headers 结束
    signedHeaders,
    payloadHash,
  ].join('\n');

  final scope = '$date/${t.region}/s3/aws4_request';
  final stringToSign = [
    'AWS4-HMAC-SHA256',
    amzdate,
    scope,
    sha256.convert(utf8.encode(canonicalRequest)).toString(),
  ].join('\n');
  final signature = _sigV4(t.secretKey, date, t.region, stringToSign);

  final h = _headers();
  h['x-amz-date'] = amzdate;
  h['x-amz-content-sha256'] = payloadHash;
  h['authorization'] =
      'AWS4-HMAC-SHA256 Credential=${t.accessKey}/$scope, '
      'SignedHeaders=$signedHeaders, Signature=$signature';
  h['content-type'] = 'application/octet-stream';
  h['host'] = host;

  return SyncRequest(method: 'PUT', uri: uri, headers: h, body: bytes);
}

/// 审计 2026-11 §二.9：S3 GET 下载单个备份对象（SigV4，payload hash 为空串）。
SyncRequest buildS3Get(SyncTarget t, String remoteName, {DateTime? now}) {
  final stamp = (now ?? DateTime.now()).toUtc();
  final amzdate =
      '${stamp.year.toString().padLeft(4, '0')}${_pad2(stamp.month)}${_pad2(stamp.day)}'
      'T${_pad2(stamp.hour)}${_pad2(stamp.minute)}${_pad2(stamp.second)}Z';
  final date = amzdate.substring(0, 8);
  const payloadHash = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'; // sha256('')
  final endpoint = t.url.isNotEmpty
      ? t.url.replaceAll(RegExp(r'/+$'), '')
      : 'https://${t.bucket}.s3.${t.region}.amazonaws.com';
  final keyPath = '${_encodePath(t.prefix)}/${_encodePath(remoteName)}';
  final uri = Uri.parse('$endpoint/$keyPath');
  final host = uri.host;
  final signedHeaders = 'host;x-amz-content-sha256;x-amz-date';
  final canonicalUri = '/${Uri.encodeComponent(t.bucket)}/$keyPath';
  final canonicalRequest = [
    'GET',
    canonicalUri,
    '', // canonical query string
    'host:$host',
    'x-amz-content-sha256:$payloadHash',
    'x-amz-date:$amzdate',
    '',
    signedHeaders,
    payloadHash,
  ].join('\n');
  final scope = '$date/${t.region}/s3/aws4_request';
  final stringToSign = [
    'AWS4-HMAC-SHA256',
    amzdate,
    scope,
    sha256.convert(utf8.encode(canonicalRequest)).toString(),
  ].join('\n');
  final signature = _sigV4(t.secretKey, date, t.region, stringToSign);
  final h = _headers();
  h['x-amz-date'] = amzdate;
  h['x-amz-content-sha256'] = payloadHash;
  h['authorization'] =
      'AWS4-HMAC-SHA256 Credential=${t.accessKey}/$scope, '
      'SignedHeaders=$signedHeaders, Signature=$signature';
  h['host'] = host;
  return SyncRequest(method: 'GET', uri: uri, headers: h);
}

/// 审计 2026-11 §二.9：S3 ListObjectsV2——按前缀列出云端备份对象名（每页 ≤ 1000）。
SyncRequest buildS3List(SyncTarget t, {DateTime? now}) {
  final stamp = (now ?? DateTime.now()).toUtc();
  final amzdate =
      '${stamp.year.toString().padLeft(4, '0')}${_pad2(stamp.month)}${_pad2(stamp.day)}'
      'T${_pad2(stamp.hour)}${_pad2(stamp.minute)}${_pad2(stamp.second)}Z';
  final date = amzdate.substring(0, 8);
  const payloadHash = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'; // sha256('')
  final endpoint = t.url.isNotEmpty
      ? t.url.replaceAll(RegExp(r'/+$'), '')
      : 'https://${t.bucket}.s3.${t.region}.amazonaws.com';
  final query = 'list-type=2&prefix=${Uri.encodeQueryComponent(t.prefix)}';
  final uri = Uri.parse('$endpoint/?$query');
  final host = uri.host;
  final signedHeaders = 'host;x-amz-content-sha256;x-amz-date';
  final canonicalUri = '/${Uri.encodeComponent(t.bucket)}/';
  final canonicalRequest = [
    'GET',
    canonicalUri,
    query,
    'host:$host',
    'x-amz-content-sha256:$payloadHash',
    'x-amz-date:$amzdate',
    '',
    signedHeaders,
    payloadHash,
  ].join('\n');
  final scope = '$date/${t.region}/s3/aws4_request';
  final stringToSign = [
    'AWS4-HMAC-SHA256',
    amzdate,
    scope,
    sha256.convert(utf8.encode(canonicalRequest)).toString(),
  ].join('\n');
  final signature = _sigV4(t.secretKey, date, t.region, stringToSign);
  final h = _headers();
  h['x-amz-date'] = amzdate;
  h['x-amz-content-sha256'] = payloadHash;
  h['authorization'] =
      'AWS4-HMAC-SHA256 Credential=${t.accessKey}/$scope, '
      'SignedHeaders=$signedHeaders, Signature=$signature';
  h['host'] = host;
  return SyncRequest(method: 'GET', uri: uri, headers: h);
}

/// 审计 2026-11 §二.9：从 S3 ListObjectsV2 XML 抽对象 key 尾段（文件名），
/// 每行一个；任何畸形输入返回安全空结果，绝不抛异常。
String parseS3List(String xmlBody) {
  final re = RegExp(r'<(?:[A-Za-z_][\w.\-]*:)?Key\b[^>]*>(.*?)</(?:[A-Za-z_][\w.\-]*:)?Key\s*>',
      caseSensitive: false, dotAll: true);
  final seen = <String>{};
  final names = <String>[];
  for (final m in re.allMatches(xmlBody)) {
    var key = (m.group(1) ?? '').trim();
    if (key.isEmpty) continue;
    var name = key;
    final slash = name.lastIndexOf('/');
    if (slash >= 0) name = name.substring(slash + 1);
    name = name.trim();
    if (name.isEmpty) continue;
    if (seen.add(name)) names.add(name);
  }
  return names.join('\n');
}

// ---------------------------------------------------------------------------
// 备份计划
// ---------------------------------------------------------------------------

class BackupPlan {
  final bool enabled;
  final int intervalHours;
  final int keepCount;
  final bool remind;
  final int lastBackupMs;

  const BackupPlan({
    this.enabled = false,
    this.intervalHours = 24,
    this.keepCount = 7,
    this.remind = true,
    this.lastBackupMs = 0,
  });

  factory BackupPlan.fromMap(Map<String, dynamic> m) => BackupPlan(
        enabled: _asBool(m['enabled'], false),
        intervalHours: _asInt(m['intervalHours'], 24),
        keepCount: _asInt(m['keepCount'], 7),
        remind: _asBool(m['remind'], true),
        lastBackupMs: _asInt(m['lastBackupMs'], 0),
      );

  Map<String, dynamic> toMap() => {
        'enabled': enabled,
        'intervalHours': intervalHours,
        'keepCount': keepCount,
        'remind': remind,
        'lastBackupMs': lastBackupMs,
      };

  bool shouldBackup(int nowMs) =>
      enabled &&
      (lastBackupMs == 0 ||
          nowMs - lastBackupMs >= intervalHours * 3600 * 1000);

  String backupName(int nowMs) =>
      'agn-backup-${_ymdHms(DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true))}.json';

  int nextDueMs() => lastBackupMs == 0
      ? 0
      : lastBackupMs + intervalHours * 3600 * 1000;
}

// ---------------------------------------------------------------------------
// 定时触发
// ---------------------------------------------------------------------------

/// 计算 [from] 之后的后续触发时刻（UTC，升序）。未知 kind 一律返回空列表。
List<DateTime> nextTriggers(Map<String, dynamic> trigger, DateTime from,
    {int count = 5}) {
  final fromUtc = from.toUtc();
  final kind = _asStr(trigger['kind'], '');
  final n = count < 0 ? 0 : count;

  if (kind == 'daily') {
    final hour = _asInt(trigger['hour'], 0).clamp(0, 23).toInt();
    final minute = _asInt(trigger['minute'], 0).clamp(0, 59).toInt();
    var day = DateTime.utc(
        fromUtc.year, fromUtc.month, fromUtc.day, hour, minute);
    if (day.isBefore(fromUtc)) {
      day = DateTime.utc(
          fromUtc.year, fromUtc.month, fromUtc.day + 1, hour, minute);
    }
    final out = <DateTime>[];
    var cur = day;
    for (var i = 0; i < n; i++) {
      out.add(cur);
      cur = DateTime.utc(
          cur.year, cur.month, cur.day + 1, hour, minute);
    }
    return out;
  }

  if (kind == 'interval') {
    final minutes = _asInt(trigger['interval_minutes'], 60);
    final step = minutes < 1 ? 1 : minutes;
    final out = <DateTime>[];
    for (var i = 1; i <= n; i++) {
      out.add(fromUtc.add(Duration(minutes: step * i)));
    }
    return out;
  }

  if (kind == 'once') {
    final atMs = _asInt(trigger['at_ms'], 0);
    final at = DateTime.fromMillisecondsSinceEpoch(atMs, isUtc: true);
    return at.isAfter(fromUtc) ? <DateTime>[at] : <DateTime>[];
  }

  return <DateTime>[];
}
