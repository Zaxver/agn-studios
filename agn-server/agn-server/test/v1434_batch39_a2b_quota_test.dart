// v1.4.34 · 审计 A2b（第三十九批）：额度查询模板。
//
// 验证（自包含，纯本地）：
// T1) jsonPath 点分路径：$.data.credit 命中；
// T2) jsonPath 数组下标：$.items[1].remain、$[0].x 根数组；
// T3) jsonPath 引号键：$['a b'].c / $["x-y"] 双引号 / 混合 $['k'][0].v；
// T4) jsonPath 非法输入一律 null 不抛：越界 / 类型不匹配 / 空路径 /
//     纯字面量（无定位符）/ null 根；
// T5) buildBalanceRequest 模板变量替换：{key} {model} 在 url/headers 值/
//     body 深插值全支持；url 完整地址优先、path 相对 base 拼接兜底；
//     默认 Bearer + 模板头同名覆盖；
// T6) parseBalanceResponse happy path：$.data.credit → 123.45；
// T7) parseBalanceResponse 非法 JSON / 空 jsonpath / 路径无值 → null 不抛；
// I1) mock HTTP 集成：完整 url 模板 + {key}{model} 插值 + jsonpath 提取，
//     mock 收到的请求头/体确为模板替换后的内容（对标 Operit）；
// I2) 无模板走原 one-api 逻辑零回归（硬编码路径照常工作）。
library;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';
import 'package:agn_server/balance_template.dart';
import 'package:agn_server/balance.dart';
import 'package:agn_server/store.dart';

void main() {
  // ===== T1-T7 纯函数 =====
  test('T1 jsonPath 点分路径', () {
    final root = {
      'data': {'credit': 123.45, 'unit': 'CNY'},
    };
    expect(jsonPath(root, r'$.data.credit'), 123.45);
    expect(jsonPath(root, r'$.data.unit'), 'CNY');
    expect(jsonPath(root, r'$.data.nope'), isNull);
  });

  test('T2 jsonPath 数组下标', () {
    final root = {
      'items': [
        {'remain': 1.5},
        {'remain': 42.5},
      ],
    };
    expect(jsonPath(root, r'$.items[1].remain'), 42.5);
    expect(jsonPath(root, r'$.items[0].remain'), 1.5);
    expect(jsonPath(root, r'$.items[2].remain'), isNull); // 越界
    expect(jsonPath([{'x': 1}, {'x': 2}], r'$[1].x'), 2); // 根数组
  });

  test('T3 jsonPath 引号键（键名含 - 与空格）', () {
    final root = {
      'a b': {'c': 'hit'},
      'x-y': 'dash',
      'k': [
        {'v': 7},
      ],
    };
    expect(jsonPath(root, r"$['a b'].c"), 'hit');
    expect(jsonPath(root, r'$["x-y"]'), 'dash');
    expect(jsonPath(root, r"$['k'][0].v"), 7);
  });

  test('T4 jsonPath 非法输入一律 null 不抛', () {
    expect(jsonPath(null, r'$.a'), isNull); // null 根
    expect(jsonPath({}, ''), isNull); // 空路径
    expect(jsonPath({}, r'USD'), isNull); // 纯字面量无定位符
    expect(jsonPath({'a': 1}, r'$.a.b'), isNull); // 标量下钻
    expect(jsonPath({'a': []}, r'$.a[0]'), isNull); // 越界
    expect(jsonPath({'a': 'x'}, r'$.a[0]'), isNull); // 类型不匹配
    // '$' → 根本身（batch13 语义保持）
    final rootObj = <String, dynamic>{'k': 1};
    expect(identical(jsonPath(rootObj, r'$'), rootObj), isTrue);
  });

  test('T5 buildBalanceRequest 模板变量替换与优先级', () {
    final tpl = {
      'url': 'https://api.example.com/v1/balance?k={key}&m={model}',
      'method': 'POST',
      'headers': {'x-api-key': '{key}', 'x-model': '{model}'},
      'body': {
        'model': '{model}',
        'nested': {'token': '{key}'},
      },
    };
    final built = buildBalanceRequest(tpl,
        key: 'sk-abc', model: 'gpt-x', baseUrl: 'https://ignored.example.com');
    expect(built['method'], 'POST');
    expect(built['url'],
        'https://api.example.com/v1/balance?k=sk-abc&m=gpt-x');
    final headers = built['headers'] as Map<String, String>;
    expect(headers['authorization'], 'Bearer sk-abc');
    expect(headers['x-api-key'], 'sk-abc');
    expect(headers['x-model'], 'gpt-x');
    final bodyMap = jsonDecode(built['body'] as String) as Map;
    expect(bodyMap['model'], 'gpt-x');
    expect((bodyMap['nested'] as Map)['token'], 'sk-abc');
  });

  test('T5b buildBalanceRequest path 相对 base 拼接（batch13 兼容形态）', () {
    final tpl = {
      'path': '/v1/quota/{key}',
      'headers': {'x-k': '{key}'},
    };
    final built = buildBalanceRequest(tpl,
        key: 'rk', model: '', baseUrl: 'https://base.example.com/');
    expect(built['method'], 'GET');
    expect(built['url'], 'https://base.example.com/v1/quota/rk');
    expect((built['headers'] as Map)['x-k'], 'rk');
    expect(built['body'], isNull); // GET 无 body
  });

  test('T6 parseBalanceResponse happy path', () {
    const body = '{"data": {"credit": 123.45, "unit": "CNY"}}';
    expect(parseBalanceResponse(body, r'$.data.credit'), 123.45);
    expect(parseBalanceResponse(body, r'$.data.unit'), 'CNY');
  });

  test('T7 parseBalanceResponse 非法输入 → null 不抛', () {
    expect(parseBalanceResponse('not json', r'$.a'), isNull);
    expect(parseBalanceResponse('{"a": 1}', ''), isNull); // 空 jsonpath
    expect(parseBalanceResponse('{"a": 1}', r'$.b'), isNull); // 路径无值
    expect(parseBalanceResponse('123', r'$.a'), isNull); // 根为标量
  });

  // ===== I1-I2 mock HTTP 集成 =====
  test('I1 完整 url 模板端到端（{key}{model} 插值 + mock 收包验证）', () async {
    // mock 余额端点：验证收到的请求头/体确为模板替换后的内容
    final received = <String, String>{};
    String? receivedBody;
    late HttpServer server;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    final sub = server.listen((req) async {
      req.headers.forEach((name, values) {
        received[name] = values.join(',');
      });
      receivedBody = await utf8.decoder.bind(req).join();
      final res = req.response;
      res.statusCode = 200;
      res.headers.contentType = ContentType.json;
      res.write('{"data": {"credit": 88.8, "unit": "USD"}}');
      await res.close();
    });
    addTearDown(() async {
      await sub.cancel();
      await server.close(force: true);
    });
    // store + provider + key + 模板
    final dir = Directory.systemTemp.createTempSync('agn-a2b-i1-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = Store(dir.path)..seed();
    store.providers.add({
      'name': 'tpl-prov',
      'base': 'http://127.0.0.1:$port',
      'balance_template': {
        'url': 'http://127.0.0.1:$port/v1/balance?k={key}',
        'method': 'POST',
        'headers': {'x-model': '{model}'},
        'body': {'model': '{model}', 'token': '{key}'},
        'jsonpath': {'total': r'$.data.credit', 'unit': r'$.data.unit'},
      },
    });
    store.models.add({'id': 'demo-model', 'prov': 'tpl-prov'});
    store.keys.add({
      'kid': 'k1',
      'prov': 'tpl-prov',
      'realKey': 'sk-real',
      'status': 'ok',
    });
    store.markDirty();
    final r = await BalanceProbe.probe(store, store.providers.last);
    expect(r['state'], 'ok');
    expect(r['total'], 88.8);
    expect(r['unit'], 'USD');
    expect(r['template'], isTrue);
    // mock 收包验证：确为模板替换后的内容
    expect(received['x-model'], 'demo-model');
    expect(receivedBody, isNotNull);
    final bodyMap = jsonDecode(receivedBody!) as Map;
    expect(bodyMap['model'], 'demo-model');
    expect(bodyMap['token'], 'sk-real');
    expect(received['authorization'], 'Bearer sk-real');
  });

  test('I2 无模板走原 one-api 硬编码逻辑（零回归）', () async {
    // mock one-api 端点：/dashboard/billing/subscription + /usage
    late HttpServer server;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    var hits = 0;
    final sub = server.listen((req) async {
      hits++;
      final res = req.response;
      res.statusCode = 200;
      res.headers.contentType = ContentType.json;
      if (req.uri.path.contains('subscription')) {
        res.write('{"hard_limit_usd": 100.0}');
      } else {
        // one-api total_usage 单位为美分：2500 美分 = 25.0 美元
        res.write('{"total_usage": 2500.0}');
      }
      await res.close();
    });
    addTearDown(() async {
      await sub.cancel();
      await server.close(force: true);
    });
    final dir = Directory.systemTemp.createTempSync('agn-a2b-i2-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = Store(dir.path)..seed();
    store.providers.add({
      'name': 'plain-prov',
      'base': 'http://127.0.0.1:$port',
      // 无 balance_template → 走原 one-api 硬编码路径
    });
    store.keys.add({
      'kid': 'k2',
      'prov': 'plain-prov',
      'realKey': 'sk-plain',
      'status': 'ok',
    });
    store.markDirty();
    final r = await BalanceProbe.probe(store, store.providers.last);
    expect(r['state'], 'ok');
    expect(r['total'], 100.0);
    expect(r['used'], 25.0);
    expect(r['template'], isNull); // 非模板路径
    expect(hits, 2); // subscription + usage 两个请求
  });
}
