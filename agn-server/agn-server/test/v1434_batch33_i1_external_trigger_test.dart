// v1.4.34 · 审计 I1：外部触发上报（第三十三批）。
//
// 验证（自包含，纯本地）：
//  T1) source 白名单：external / boot / boot_variant 通过，未知 source 400；
//  T2) 外部触发落收件箱：字段完整（id/at/title/body/trigger_id/source/read）；
//  T3) 100 条上限：塞满后最旧被挤出；
//  T4) trigger_id / title / body 缺省默认值兜底；
//  T5) 同一 trigger_id 重复上报不去重（外部事件语义：每次都记录）；
import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart';
import 'package:test/test.dart';
import 'package:agn_server/api_extras.dart';
import 'package:agn_server/store.dart';

void main() {
  Store seedStore() {
    final dir = Directory.systemTemp.createTempSync('agn-i1-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = Store(dir.path)..seed();
    return s;
  }

  Future<Map<String, dynamic>> callApi(ApiExtras api, String method,
      String path,
      {Map<String, dynamic>? body}) async {
    final router = Router();
    api.register(router);
    final resp = await router.call(shelf.Request(
      method,
      Uri.parse('http://localhost$path'),
      body: body == null ? null : jsonEncode(body),
    ));
    return jsonDecode(await resp.readAsString()) as Map<String, dynamic>;
  }

  test('T1 source 白名单', () async {
    final api = ApiExtras(seedStore());
    for (final src in const ['external', 'boot', 'boot_variant']) {
      final r = await callApi(api, 'POST', '/api/triggers/external',
          body: <String, dynamic>{'source': src, 'trigger_id': 't-$src'});
      expect(r['ok'], isTrue, reason: '$src 应通过');
    }
    final bad = await callApi(api, 'POST', '/api/triggers/external',
        body: <String, dynamic>{'source': 'evil'});
    expect(bad['ok'], isFalse, reason: '未知 source 应 400');
    expect(bad['error'].toString(), contains('external / boot / boot_variant'));
  });

  test('T2 落收件箱字段完整', () async {
    final s = seedStore();
    final api = ApiExtras(s);
    final r = await callApi(api, 'POST', '/api/triggers/external',
        body: <String, dynamic>{
          'source': 'external',
          'trigger_id': 'tasker-1',
          'title': 'Tasker 触发',
          'body': '回家模式开启',
        });
    expect(r['ok'], isTrue);
    expect(r['inbox_count'], 1);
    final e = s.config['extras'] as Map<String, dynamic>;
    final inbox = e['inbox'] as List;
    final item = inbox.first as Map<String, dynamic>;
    expect(item['trigger_id'], 'tasker-1');
    expect(item['title'], 'Tasker 触发');
    expect(item['body'], '回家模式开启');
    expect(item['source'], 'external');
    expect(item['read'], isFalse);
    expect(item['id'].toString(), startsWith('ext-'));
    expect(item['at'], isNotNull);
  });

  test('T3 100 条上限最旧挤出', () async {
    final s = seedStore();
    final api = ApiExtras(s);
    for (var i = 0; i < 103; i++) {
      await callApi(api, 'POST', '/api/triggers/external',
          body: <String, dynamic>{
            'source': 'external',
            'trigger_id': 't-$i',
          });
    }
    final e = s.config['extras'] as Map<String, dynamic>;
    final inbox = e['inbox'] as List;
    expect(inbox.length, 100, reason: '上限 100 条');
    expect((inbox.first as Map)['trigger_id'], 't-102',
        reason: '最新在前');
    expect((inbox.last as Map)['trigger_id'], 't-3',
        reason: '最旧（t-0/1/2）被挤出');
  });

  test('T4 缺省默认值兜底', () async {
    final s = seedStore();
    final api = ApiExtras(s);
    final r = await callApi(api, 'POST', '/api/triggers/external',
        body: <String, dynamic>{'source': 'boot'});
    expect(r['ok'], isTrue);
    final e = s.config['extras'] as Map<String, dynamic>;
    final item = (e['inbox'] as List).first as Map<String, dynamic>;
    expect(item['trigger_id'], '');
    expect(item['title'], '外部触发');
    expect(item['body'], '外部 Intent 触发');
    expect(item['source'], 'boot');
  });

  test('T5 重复 trigger_id 不去重', () async {
    final s = seedStore();
    final api = ApiExtras(s);
    for (var i = 0; i < 2; i++) {
      await callApi(api, 'POST', '/api/triggers/external',
          body: <String, dynamic>{
            'source': 'external',
            'trigger_id': 'same-id',
          });
    }
    final e = s.config['extras'] as Map<String, dynamic>;
    final inbox = e['inbox'] as List;
    expect(inbox.length, 2, reason: '外部事件每次都记录，不去重');
  });
}