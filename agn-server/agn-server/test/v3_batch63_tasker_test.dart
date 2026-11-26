// 审计 v3 §三 #9（第六十三批）：P2+ Tasker 集成测试。
//
// Tasker「HTTP Request」动作直连 POST /api/tasker/trigger（body:
// {event, data?}），事件落收件箱（source=tasker），与 I1 批
// ExternalTriggerReceiver 广播链路互补。验证（自包含，纯本地）：
//  T1) 触发落收件箱：POST 后 store 直查 inbox 首条 source=tasker、
//      字段完整（id/at/title/body/trigger_id/source/read）；
//  T2) 缺 event 参数如实 400（含空串 / 空白串 / 完全缺字段）；
//  T3) data 为空 / 带 data 边界：data 缺省空串、data 透传、
//      message 字段兜底、data 非字符串如 .toString() 落库。
import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf_router/shelf_router.dart';
import 'package:test/test.dart';
import 'package:agn_server/api_extras.dart';
import 'package:agn_server/store.dart';

void main() {
  Store seedStore() {
    final dir = Directory.systemTemp.createTempSync('agn-b63-');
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

  Map<String, dynamic> firstInboxItem(Store s) =>
      ((s.config['extras'] as Map<String, dynamic>)['inbox'] as List)
          .first as Map<String, dynamic>;

  test('T1 Tasker 触发落收件箱（source=tasker 字段完整）', () async {
    final s = seedStore();
    final api = ApiExtras(s);
    final r = await callApi(api, 'POST', '/api/tasker/trigger',
        body: <String, dynamic>{
          'event': 'home_mode_on',
          'data': '回家模式开启：开灯+播报',
        });
    expect(r['ok'], isTrue);
    expect(r['inbox_count'], 1);
    expect(r['source'], 'tasker');
    expect(r['event'], 'home_mode_on');
    // store 直查：inbox 首条即本事件
    final item = firstInboxItem(s);
    expect(item['source'], 'tasker');
    expect(item['title'], 'home_mode_on');
    expect(item['body'], '回家模式开启：开灯+播报');
    expect(item['trigger_id'], 'tasker-home_mode_on');
    expect(item['read'], isFalse);
    expect(item['id'].toString(), startsWith('tasker-'));
    expect(item['at'], isNotNull);
  });

  test('T2 缺 event 参数如实 400', () async {
    final api = ApiExtras(seedStore());
    // 完全缺字段
    final r1 = await callApi(api, 'POST', '/api/tasker/trigger',
        body: <String, dynamic>{'data': 'no event here'});
    expect(r1['ok'], isFalse);
    expect(r1['error'].toString(), contains('event'));
    // 空串
    final r2 = await callApi(api, 'POST', '/api/tasker/trigger',
        body: <String, dynamic>{'event': ''});
    expect(r2['ok'], isFalse);
    expect(r2['error'].toString(), contains('event'));
    // 空白串（trim 后为空，同为缺参）
    final r3 = await callApi(api, 'POST', '/api/tasker/trigger',
        body: <String, dynamic>{'event': '   '});
    expect(r3['ok'], isFalse);
    expect(r3['error'].toString(), contains('event'));
  });

  test('T3 data 为空/带 data 边界', () async {
    final s = seedStore();
    final api = ApiExtras(s);
    // data 缺省：body 落空串（而非 "null"）
    final r1 = await callApi(api, 'POST', '/api/tasker/trigger',
        body: <String, dynamic>{'event': 'evt-no-data'});
    expect(r1['ok'], isTrue);
    expect(firstInboxItem(s)['body'], '');
    // 带 data：透传
    final r2 = await callApi(api, 'POST', '/api/tasker/trigger',
        body: <String, dynamic>{
          'event': 'evt-with-data',
          'data': '{"battery":15,"charging":false}',
        });
    expect(r2['ok'], isTrue);
    expect(firstInboxItem(s)['body'], '{"battery":15,"charging":false}');
    expect(firstInboxItem(s)['source'], 'tasker');
    // data 缺省但带 message：兜底透传（与 external trigger 同构）
    final r3 = await callApi(api, 'POST', '/api/tasker/trigger',
        body: <String, dynamic>{'event': 'evt-msg', 'message': '消息兜底'});
    expect(r3['ok'], isTrue);
    expect(firstInboxItem(s)['body'], '消息兜底');
    // data 非字符串：如 .toString() 落库，不抛异常
    final r4 = await callApi(api, 'POST', '/api/tasker/trigger',
        body: <String, dynamic>{
          'event': 'evt-num',
          'data': 42,
        });
    expect(r4['ok'], isTrue);
    expect(firstInboxItem(s)['body'], '42');
    // 收件箱 4 条：最新在前（evt-num / evt-msg / evt-with-data / evt-no-data）
    final inbox = (s.config['extras'] as Map<String, dynamic>)['inbox'] as List;
    expect(inbox.length, 4);
    expect((inbox.first as Map)['title'], 'evt-num');
  });
}
