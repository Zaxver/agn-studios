import 'dart:convert';
import 'dart:io';
import 'package:agn_server/balance.dart';
import 'package:agn_server/bootstrap.dart';

Future<void> main() async {
  final dir = await Directory.systemTemp.createTemp('agn-smoke145');
  final port = await AgnServer.start(dataDir: dir.path, port: 0, loopbackOnly: true);
  final hc = HttpClient();
  Future<(int, String)> get(String p) async {
    final r = await hc.getUrl(Uri.parse('http://127.0.0.1:$port$p')).then((x) => x.close());
    final b = await r.transform(utf8.decoder).join();
    return (r.statusCode, b);
  }
  final bal = await get('/api/providers/balance');
  print('balance: ${bal.$1} ${bal.$2}');
  final models = await get('/v1/models');
  print('v1/models: ${models.$1} ${models.$2}');
  final health = await get('/api/health');
  print('health: ${health.$1}');
  hc.close(force: true);
  BalanceProbe.dispose(); // 停掉轮询 Timer，进程才能退出
  await AgnServer.stop();
  await dir.delete(recursive: true);
  print('SMOKE OK');
}
