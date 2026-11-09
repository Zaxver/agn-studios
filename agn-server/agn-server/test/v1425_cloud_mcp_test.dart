// v1.4.25 / 后端纯函数层回归：云同步（WebDAV / S3 SigV4）+ 备份计划 +
// 定时触发 + MCP 扩展（resources/prompts/分页/SSE/重连退避）。
import 'dart:convert';

import 'package:agn_server/cloud_sync.dart';
import 'package:agn_server/mcp_extensions.dart';
import 'package:test/test.dart';

const int _hourMs = 3600 * 1000;

String _sigOf(SyncRequest r) =>
    RegExp(r'Signature=([0-9a-f]+)').firstMatch(r.headers['authorization']!)!.group(1)!;

void main() {
  // ---------------------------------------------------------------- SyncTarget
  test('SyncTarget.fromMap 容错：未知 kind 回落 local，缺字段用缺省值', () {
    final a = SyncTarget.fromMap({});
    expect(a.kind, 'local');
    expect(a.region, 'us-east-1');
    expect(a.prefix, 'agn');
    expect(a.url, '');
    expect(a.password, '');

    final b = SyncTarget.fromMap({
      'kind': 'ftp',
      'url': 'https://h/dav/',
      'username': 'u',
      'password': 'p',
      'bucket': 'b',
      'region': 'eu-west-1',
      'accessKey': 'ak',
      'secretKey': 'sk',
      'prefix': 'backup',
    });
    expect(b.kind, 'local');
    expect(b.url, 'https://h/dav/');
    expect(b.region, 'eu-west-1');
    expect(b.prefix, 'backup');

    final c = SyncTarget.fromMap({
      'kind': 's3',
      'region': 123,
      'prefix': null,
      'keepCount': 'x',
    });
    expect(c.kind, 's3');
    expect(c.region, 'us-east-1');
    expect(c.prefix, 'agn');
  });

  test('SyncTarget.toMap 掩码 secretKey/password，toSecretMap 保留明文', () {
    final t = SyncTarget(
        kind: 's3',
        username: 'u',
        password: 'p@ss',
        accessKey: 'AKIA',
        secretKey: 'topsecret',
        bucket: 'b');
    final shown = t.toMap();
    expect(shown['password'], '***');
    expect(shown['secretKey'], '***');
    expect(shown['accessKey'], 'AKIA');
    expect(shown['kind'], 's3');
    expect(jsonEncode(shown), isNot(contains('p@ss')));
    expect(jsonEncode(shown), isNot(contains('topsecret')));

    final secret = t.toSecretMap();
    expect(secret['password'], 'p@ss');
    expect(secret['secretKey'], 'topsecret');
    expect(secret['prefix'], 'agn');
    expect(secret.length, 9);

    // 空密钥不产生明文，也不强制写入掩码
    expect(SyncTarget(kind: 'local').toMap()['password'], '');
  });

  // ------------------------------------------------------------------- WebDAV
  test('buildWebDavPut：路径按段编码、Basic 认证、content-length/type、body', () {
    final t = SyncTarget(
        kind: 'webdav',
        url: 'https://dav.example.com/remote.php/dav/files/u/',
        username: 'alice',
        password: 's3cr3t',
        prefix: 'agn');
    final bytes = [1, 2, 3, 4, 5];
    final r = buildWebDavPut(t, 'a b.json', bytes);

    expect(r.method, 'PUT');
    expect(r.uri.toString(),
        'https://dav.example.com/remote.php/dav/files/u/agn/a%20b.json');
    expect(r.uri.pathSegments.last, 'a b.json');
    expect(r.uri.path, contains('/agn/'));
    expect(r.headers['Authorization'], 'Basic YWxpY2U6czNjcjN0');
    // 大小写不敏感取值
    expect(r.headers['authorization'], 'Basic YWxpY2U6czNjcjN0');
    expect(
        utf8.decode(base64.decode(r.headers['AUTHORIZATION']!.substring(6))),
        'alice:s3cr3t');
    expect(r.headers['content-type'], 'application/octet-stream');
    expect(r.headers['content-length'], '5');
    // 键以小写存放，整体比较与任意大小写取值都成立
    expect(r.headers, equals({
      'authorization': 'Basic YWxpY2U6czNjcjN0',
      'content-type': 'application/octet-stream',
      'content-length': '5',
    }));
    expect(r.headers, containsPair('Authorization', 'Basic YWxpY2U6czNjcjN0'));
    expect(r.body, bytes);
  });

  test('buildWebDavPut：username 为空时省略 Authorization', () {
    final t = SyncTarget(kind: 'webdav', url: 'https://h/dav/', prefix: 'agn');
    final r = buildWebDavPut(t, 'x.json', [7]);
    expect(r.headers['authorization'], isNull);
    expect(r.headers['Authorization'], isNull);
    expect(r.headers['content-length'], '1');
    expect(r.uri.pathSegments.last, 'x.json');
  });

  test('buildWebDavGet：GET 同 URL、Basic 认证、无 body', () {
    final t = SyncTarget(
        kind: 'webdav',
        url: 'https://dav.example.com/dav/',
        username: 'alice',
        password: 's3cr3t',
        prefix: 'agn');
    final r = buildWebDavGet(t, 'a.json');
    expect(r.method, 'GET');
    expect(r.uri, buildWebDavPut(t, 'a.json', []).uri);
    expect(r.headers['authorization'], 'Basic YWxpY2U6czNjcjN0');
    expect(r.body, isNull);
  });

  test('buildWebDavList：PROPFIND + Depth: 1 + Basic', () {
    final t = SyncTarget(
        kind: 'webdav',
        url: 'https://dav.example.com/remote.php/dav/files/u/',
        username: 'alice',
        password: 's3cr3t',
        prefix: 'agn');
    final r = buildWebDavList(t);
    expect(r.method, 'PROPFIND');
    expect(r.headers['Depth'], '1');
    expect(r.headers['depth'], '1');
    expect(r.headers['authorization'], 'Basic YWxpY2U6czNjcjN0');
    expect(r.uri.path, endsWith('/agn'));
    expect(r.body, isNull);
  });

  test('parseWebDavList：抽 href、去 URL 前缀/目录项、解码、去空去重', () {
    const xml = '''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
  <d:response><d:href>/remote.php/dav/files/u/agn/</d:href></d:response>
  <d:response><d:href>https://host/remote.php/dav/files/u/agn/a.json</d:href></d:response>
  <d:response><d:href>/remote.php/dav/files/u/agn/b%20c.json</d:href></d:response>
  <d:response><href>/remote.php/dav/files/u/agn/a.json</href></d:response>
  <d:response><d:href></d:href></d:response>
  <D:HREF>/x/y/z.json</D:HREF>
</d:multistatus>''';
    expect(parseWebDavList(xml), 'a.json\nb c.json\nz.json');
  });

  test('parseWebDavList：畸形/空输入返回空结果且不抛', () {
    expect(parseWebDavList(''), '');
    expect(parseWebDavList('not xml at all'), '');
    expect(parseWebDavList('<d:href></d:href><d:href>/a/</d:href>'), '');
    expect(parseWebDavList('<d:href>/a/</d:href>'), '');
    expect(parseWebDavList('<d:href>/a/x?y=1#f</d:href>'), 'x');
    expect(() => parseWebDavList('<d:href>/a/%ZZ</d:href>'), returnsNormally);
  });

  // ---------------------------------------------------------------- S3 SigV4
  SyncTarget s3Target() => const SyncTarget(
      kind: 's3',
      bucket: 'mybucket',
      region: 'us-east-1',
      accessKey: 'AKIA123',
      secretKey: 'sekret',
      prefix: 'agn');

  DateTime fixedNow() => DateTime.utc(2024, 5, 6, 7, 8, 9);

  test('buildS3Put：uri/host/authorization 含 Credential 与 Signature', () {
    final r = buildS3Put(s3Target(), 'backup.json', [1, 2, 3], now: fixedNow());
    expect(r.method, 'PUT');
    expect(r.uri.scheme, 'https');
    expect(r.uri.host, 'mybucket.s3.us-east-1.amazonaws.com');
    expect(r.uri.path, '/agn/backup.json');
    expect(r.headers['host'], 'mybucket.s3.us-east-1.amazonaws.com');
    expect(r.headers['x-amz-date'], '20240506T070809Z');
    expect(r.headers['content-type'], 'application/octet-stream');
    expect(r.body, [1, 2, 3]);

    final auth = r.headers['authorization']!;
    expect(auth, startsWith('AWS4-HMAC-SHA256 '));
    expect(auth,
        contains('Credential=AKIA123/20240506/us-east-1/s3/aws4_request'));
    expect(auth,
        contains('SignedHeaders=host;x-amz-content-sha256;x-amz-date'));
    expect(_sigOf(r), matches(RegExp(r'^[0-9a-f]{64}$')));
  });

  test('buildS3Put：x-amz-content-sha256 为 body 的 sha256 十六进制（64 位）', () {
    final r = buildS3Put(s3Target(), 'backup.json', [1, 2, 3], now: fixedNow());
    final hex = r.headers['x-amz-content-sha256']!;
    expect(hex, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(hex,
        '039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81');
  });

  test('buildS3Put：固定 now 两次签名完全相同（确定性）', () {
    final a = buildS3Put(s3Target(), 'x.json', [1, 2, 3], now: fixedNow());
    final b = buildS3Put(s3Target(), 'x.json', [1, 2, 3], now: fixedNow());
    expect(_sigOf(a), _sigOf(b));
    expect(a.headers['authorization'], b.headers['authorization']);
    expect(a.headers['x-amz-content-sha256'],
        b.headers['x-amz-content-sha256']);
  });

  test('buildS3Put：不同 body 产生不同摘要与签名', () {
    final a = buildS3Put(s3Target(), 'x.json', [1, 2, 3], now: fixedNow());
    final b = buildS3Put(s3Target(), 'x.json', [1, 2, 4], now: fixedNow());
    expect(a.headers['x-amz-content-sha256'],
        isNot(b.headers['x-amz-content-sha256']));
    expect(_sigOf(a), isNot(_sigOf(b)));
  });

  test('buildS3Put：t.url 非空时作为 endpoint 前缀', () {
    const t = SyncTarget(
        kind: 's3',
        url: 'http://127.0.0.1:9000/',
        bucket: 'b',
        region: 'r',
        accessKey: 'a',
        secretKey: 's',
        prefix: 'p');
    final r = buildS3Put(t, 'k.json', [9], now: fixedNow());
    expect(r.uri.host, '127.0.0.1');
    expect(r.uri.path, '/p/k.json');
    expect(r.headers['host'], '127.0.0.1');
    expect(r.headers['authorization'], contains('Credential=a/20240506/r/s3/aws4_request'));
  });

  // -------------------------------------------------------------- BackupPlan
  test('BackupPlan.fromMap / toMap 缺省与容错', () {
    final p = BackupPlan.fromMap({});
    expect(p.enabled, isFalse);
    expect(p.intervalHours, 24);
    expect(p.keepCount, 7);
    expect(p.remind, isTrue);
    expect(p.lastBackupMs, 0);

    final q = BackupPlan.fromMap({
      'enabled': true,
      'intervalHours': '6',
      'keepCount': 3,
      'remind': false,
      'lastBackupMs': 1000,
    });
    expect(q.enabled, isTrue);
    expect(q.intervalHours, 6);
    expect(q.keepCount, 3);
    expect(q.remind, isFalse);
    expect(q.lastBackupMs, 1000);
    expect(q.toMap(), {
      'enabled': true,
      'intervalHours': 6,
      'keepCount': 3,
      'remind': false,
      'lastBackupMs': 1000,
    });
  });

  test('BackupPlan.shouldBackup 边界（>= 间隔、disabled、从未备份）', () {
    final p = BackupPlan(enabled: true, intervalHours: 24, lastBackupMs: 1000);
    expect(p.shouldBackup(1000 + 24 * _hourMs - 1), isFalse);
    expect(p.shouldBackup(1000 + 24 * _hourMs), isTrue);
    expect(p.shouldBackup(1000 + 24 * _hourMs + 1), isTrue);
    expect(p.shouldBackup(0), isFalse);
    expect(BackupPlan(enabled: true, lastBackupMs: 0).shouldBackup(0), isTrue);
    expect(BackupPlan(enabled: false, lastBackupMs: 0).shouldBackup(0), isFalse);
    expect(BackupPlan(enabled: false, intervalHours: 1, lastBackupMs: 0)
        .shouldBackup(99999999), isFalse);
  });

  test('BackupPlan.backupName 使用 UTC yyyyMMdd-HHmmss', () {
    final ms = DateTime.utc(2024, 5, 6, 7, 8, 9).millisecondsSinceEpoch;
    expect(BackupPlan().backupName(ms), 'agn-backup-20240506-070809.json');
    expect(BackupPlan().backupName(0), 'agn-backup-19700101-000000.json');
    expect(BackupPlan().backupName(ms), matches(RegExp(
        r'^agn-backup-\d{8}-\d{6}\.json$')));
  });

  test('BackupPlan.nextDueMs：从未备份返回 0，否则 last + interval', () {
    expect(BackupPlan(lastBackupMs: 0).nextDueMs(), 0);
    expect(BackupPlan(intervalHours: 24, lastBackupMs: 1000).nextDueMs(),
        1000 + 24 * _hourMs);
    expect(BackupPlan(intervalHours: 2, lastBackupMs: 5000).nextDueMs(),
        5000 + 2 * _hourMs);
  });

  // ------------------------------------------------------------ nextTriggers
  test('nextTriggers daily：今天已过则从明天（含跨天）', () {
    final from = DateTime.utc(2024, 1, 1, 10, 0);
    final ts = nextTriggers({'kind': 'daily', 'hour': 9, 'minute': 30}, from,
        count: 3);
    expect(ts, [
      DateTime.utc(2024, 1, 2, 9, 30),
      DateTime.utc(2024, 1, 3, 9, 30),
      DateTime.utc(2024, 1, 4, 9, 30),
    ]);
    expect(ts.every((d) => d.isUtc), isTrue);
  });

  test('nextTriggers daily：今天未过则含今天，且跨月/跨年正确', () {
    final ts = nextTriggers({'kind': 'daily', 'hour': 9, 'minute': 0},
        DateTime.utc(2024, 1, 1, 8, 0), count: 2);
    expect(ts, [DateTime.utc(2024, 1, 1, 9, 0), DateTime.utc(2024, 1, 2, 9, 0)]);

    final ts2 = nextTriggers({'kind': 'daily', 'hour': 9, 'minute': 0},
        DateTime.utc(2023, 12, 31, 10, 0), count: 2);
    expect(ts2,
        [DateTime.utc(2024, 1, 1, 9, 0), DateTime.utc(2024, 1, 2, 9, 0)]);
  });

  test('nextTriggers interval：from + n*minutes，升序且为 UTC', () {
    final ts = nextTriggers({'kind': 'interval', 'interval_minutes': 30},
        DateTime.utc(2024, 1, 1, 0, 0), count: 4);
    expect(ts, [
      DateTime.utc(2024, 1, 1, 0, 30),
      DateTime.utc(2024, 1, 1, 1, 0),
      DateTime.utc(2024, 1, 1, 1, 30),
      DateTime.utc(2024, 1, 1, 2, 0),
    ]);
    expect(ts.every((d) => d.isUtc), isTrue);
  });

  test('nextTriggers once：仅未来返回 1 条，过去/等于返回空', () {
    final from = DateTime.utc(2024, 1, 1, 0, 0);
    final future = DateTime.utc(2024, 1, 2, 0, 0).millisecondsSinceEpoch;
    final past = DateTime.utc(2023, 1, 1, 0, 0).millisecondsSinceEpoch;
    expect(nextTriggers({'kind': 'once', 'at_ms': future}, from),
        [DateTime.utc(2024, 1, 2, 0, 0)]);
    expect(nextTriggers({'kind': 'once', 'at_ms': past}, from), isEmpty);
    expect(
        nextTriggers(
            {'kind': 'once', 'at_ms': from.millisecondsSinceEpoch}, from),
        isEmpty);
    expect(nextTriggers({'kind': 'once'}, from), isEmpty);
  });

  test('nextTriggers 未知 kind / count<=0 返回空列表', () {
    expect(nextTriggers({'kind': 'cron'}, DateTime.utc(2024, 1, 1)), isEmpty);
    expect(nextTriggers({}, DateTime.utc(2024, 1, 1)), isEmpty);
    expect(nextTriggers({'kind': 42}, DateTime.utc(2024, 1, 1)), isEmpty);
    expect(
        nextTriggers({'kind': 'daily', 'hour': 9}, DateTime.utc(2024, 1, 1),
            count: 0),
        isEmpty);
  });

  // ------------------------------------------------------------- MCP request
  test('mcpRequest：带/不带 params，id 可指定', () {
    expect(mcpRequest('tools/list'),
        {'jsonrpc': '2.0', 'id': 1, 'method': 'tools/list'});
    expect(mcpRequest('resources/read', params: {'uri': 'file:///a'}, id: 7), {
      'jsonrpc': '2.0',
      'id': 7,
      'method': 'resources/read',
      'params': {'uri': 'file:///a'}
    });
    expect(mcpRequest('x', params: null).containsKey('params'), isFalse);
    expect(mcpRequest('x', params: 0)['params'], 0);
  });

  // -------------------------------------------------------- MCP 解析（正常/畸形）
  test('parseResourcesList 正常与畸形输入不抛', () {
    final out = parseResourcesList({
      'result': {
        'resources': [
          {
            'uri': 'file:///a',
            'name': 'A',
            'description': 'd',
            'mimeType': 'text/plain'
          },
          {'uri': 'mem://b'},
        ]
      }
    });
    expect(out.length, 2);
    expect(out[0], {
      'uri': 'file:///a',
      'name': 'A',
      'description': 'd',
      'mimeType': 'text/plain'
    });
    expect(out[1]['name'], '');
    expect(out[1]['mimeType'], '');

    expect(parseResourcesList({}), isEmpty);
    expect(parseResourcesList({'result': 'bad'}), isEmpty);
    expect(parseResourcesList({'result': {'resources': 'bad'}}), isEmpty);
    expect(parseResourcesList({
      'result': {
        'resources': [1, null, 'x']
      }
    }), isEmpty);
    expect(parseResourcesList({'result': null}), isEmpty);
  });

  test('parseResourceRead 正常（text/blob）与畸形输入不抛', () {
    final out = parseResourceRead({
      'result': {
        'contents': [
          {'uri': 'file:///a', 'mimeType': 'text/plain', 'text': 'hello'},
          {'uri': 'file:///b', 'mimeType': 'image/png', 'blob': 'AAA'},
        ]
      }
    });
    expect(out.length, 2);
    expect(out[0]['text'], 'hello');
    expect(out[0]['uri'], 'file:///a');
    expect(out[1]['text'], '');
    expect(out[1]['blob'], 'AAA');

    expect(parseResourceRead({}), isEmpty);
    expect(parseResourceRead({'result': {'contents': 42}}), isEmpty);
    expect(parseResourceRead({
      'result': {
        'contents': [1, 2]
      }
    }), isEmpty);
  });

  test('parsePromptsList 正常与畸形输入不抛', () {
    final out = parsePromptsList({
      'result': {
        'prompts': [
          {
            'name': 'review',
            'description': 'r',
            'arguments': [
              {'name': 'code', 'required': true}
            ]
          },
          {'name': 'plain'},
        ]
      }
    });
    expect(out.length, 2);
    expect(out[0]['name'], 'review');
    expect(out[0]['description'], 'r');
    expect((out[0]['arguments'] as List).length, 1);
    expect(out[1]['arguments'], isEmpty);

    expect(parsePromptsList({}), isEmpty);
    expect(parsePromptsList({'result': {'prompts': 'x'}}), isEmpty);
    expect(parsePromptsList({
      'result': {
        'prompts': [null, 5]
      }
    }), isEmpty);
  });

  test('parsePromptsGet content.text 兼容与畸形输入不抛', () {
    final out = parsePromptsGet({
      'result': {
        'description': 'd',
        'messages': [
          {
            'role': 'user',
            'content': {'type': 'text', 'text': 'hi'}
          },
          {'role': 'assistant', 'content': 'ok'},
          {'role': 'user'},
        ]
      }
    });
    expect(out['description'], 'd');
    final msgs = out['messages'] as List;
    expect(msgs.length, 3);
    expect(msgs[0]['role'], 'user');
    expect(msgs[0]['content'], 'hi');
    expect(msgs[1]['content'], 'ok');
    expect(msgs[2]['content'], '');

    expect(parsePromptsGet({}), isEmpty);
    expect(parsePromptsGet({'result': 'bad'}), isEmpty);
    expect(parsePromptsGet({'result': {}})['messages'], isEmpty);
    expect(parsePromptsGet({
      'result': {
        'messages': [1, 2]
      }
    })['messages'], isEmpty);
  });

  test('parseToolsList → OpenAI function schema，畸形输入不抛', () {
    const schema = {
      'type': 'object',
      'properties': {
        'q': {'type': 'string'}
      }
    };
    final out = parseToolsList({
      'result': {
        'tools': [
          {'name': 'search', 'description': 's', 'inputSchema': schema},
          {'name': 'bare'},
        ]
      }
    });
    expect(out.length, 2);
    expect(out[0]['type'], 'function');
    expect(out[0]['function']['name'], 'search');
    expect(out[0]['function']['description'], 's');
    expect(out[0]['function']['parameters']['type'], 'object');
    expect(out[1]['function']['name'], 'bare');
    expect(out[1]['function']['parameters']['type'], 'object');

    expect(parseToolsList({}), isEmpty);
    expect(parseToolsList({'result': {'tools': 'bad'}}), isEmpty);
    expect(parseToolsList({
      'result': {
        'tools': [1, 2]
      }
    }), isEmpty);
  });

  test('nextCursor：仅 result.nextCursor 为字符串时返回', () {
    expect(nextCursor({'result': {'nextCursor': 'abc'}}), 'abc');
    expect(nextCursor({'result': {}}), isNull);
    expect(nextCursor({}), isNull);
    expect(nextCursor({'result': {'nextCursor': 5}}), isNull);
    expect(nextCursor({'result': 'bad'}), isNull);
  });

  // ------------------------------------------------------ streamable-http / SSE
  test('parseStreamableHttpResponse：SSE 逐行解析 data 并取最后 jsonrpc', () {
    const sse = 'event: message\n'
        'data: {"jsonrpc":"2.0","id":1,"result":{"tools":[]}}\n'
        '\n'
        'event: message\n'
        'data: {"jsonrpc":"2.0","id":1,"result":{"ok":true}}\n'
        '\n'
        'data: [DONE]\n';
    final out = parseStreamableHttpResponse(sse,
        contentType: 'application/text/event-stream; charset=utf-8');
    expect((out['events'] as List).length, 2);
    expect(out['jsonrpc'], isA<Map>());
    expect((out['jsonrpc'] as Map)['result']['ok'], isTrue);

    // 无 contentType 但 body 以 data: 开头也按 SSE 处理
    final out2 = parseStreamableHttpResponse('data: {"result":1}\n\n');
    expect((out2['events'] as List).length, 1);
    expect((out2['jsonrpc'] as Map)['result'], 1);
  });

  test('parseStreamableHttpResponse：纯 JSON 走整段解码', () {
    final out = parseStreamableHttpResponse(
        '{"jsonrpc":"2.0","id":1,"result":{}}',
        contentType: 'application/json');
    expect(out['events'], isEmpty);
    expect(out['jsonrpc'], isA<Map>());
    expect((out['jsonrpc'] as Map)['id'], 1);
  });

  test('parseStreamableHttpResponse：非法输入返回空结果且不抛', () {
    final a = parseStreamableHttpResponse('not json at all');
    expect(a['events'], isEmpty);
    expect(a['jsonrpc'], isNull);
    expect(parseStreamableHttpResponse('')['jsonrpc'], isNull);
    final b = parseStreamableHttpResponse('data: {bad json}\n\n',
        contentType: 'text/event-stream');
    expect(b['events'], isEmpty);
    expect(b['jsonrpc'], isNull);
    expect(() => parseStreamableHttpResponse('\x00\x01'), returnsNormally);
  });

  // ------------------------------------------------------------ 重连 / 退避
  test('shouldReconnect：重连状态码与断线错误文本', () {
    for (final c in const [401, 403, 404, 429, 500, 502, 503, 504]) {
      expect(shouldReconnect(statusCode: c), isTrue, reason: 'status $c');
    }
    expect(shouldReconnect(statusCode: 200), isFalse);
    expect(shouldReconnect(statusCode: 400), isFalse);
    expect(shouldReconnect(errorText: 'Connection closed'), isTrue);
    expect(shouldReconnect(errorText: 'Broken Pipe'), isTrue);
    expect(shouldReconnect(errorText: 'read EOF'), isTrue);
    expect(shouldReconnect(errorText: 'socket timeout'), isTrue);
    expect(shouldReconnect(errorText: 'invalid json'), isFalse);
  });

  test('backoffMs：指数增长、attempt clamp 0..10、maxMs 封顶', () {
    expect(backoffMs(0), 300);
    expect(backoffMs(1), 600);
    expect(backoffMs(2), 1200);
    expect(backoffMs(3), 2400);
    expect(backoffMs(5), 9600);
    expect(backoffMs(-5), 300);
    expect(backoffMs(99), 10000);
    expect(backoffMs(6), 10000);
    expect(backoffMs(5, baseMs: 100, maxMs: 1000), 1000);
    expect(backoffMs(0, baseMs: 50000, maxMs: 10000), 10000);
    expect(backoffMs(2, baseMs: 100, maxMs: 100000), 400);
  });
}
