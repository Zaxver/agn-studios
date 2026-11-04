// v1.4.6 冒烟：AgnServer 在独立 isolate 中启动/健康检查/优雅停止
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:agn_server/bootstrap.dart';

class BootMsg {
  final String dataDir;
  final int port;
  final bool loopbackOnly;
  final SendPort reply;
  BootMsg(this.dataDir, this.port, this.loopbackOnly, this.reply);
}

void isolateMain(BootMsg msg) {
  final ctrl = ReceivePort();
  msg.reply.send({'type': 'ctrl', 'port': ctrl.sendPort});
  AgnServer.start(
          dataDir: msg.dataDir, port: msg.port, loopbackOnly: msg.loopbackOnly)
      .then((bound) => msg.reply.send({'type': 'ready', 'port': bound}));
  ctrl.listen((m) {
    if (m == 'stop') {
      AgnServer.stop().whenComplete(() => Isolate.current.kill());
    }
  });
}

Future<void> main() async {
  final dir = await Directory.systemTemp.createTemp('agn-iso');
  final ready = ReceivePort();
  final exit = ReceivePort();
  SendPort? ctrl;
  final done = Completer<int>();
  ready.listen((m) {
    final map = Map<String, dynamic>.from(m as Map);
    if (map['type'] == 'ctrl') ctrl = map['port'] as SendPort;
    if (map['type'] == 'ready' && !done.isCompleted) {
      done.complete((map['port'] as num).toInt());
    }
  });
  await Isolate.spawn(
    isolateMain,
    BootMsg(dir.path, 0, true, ready.sendPort),
    onExit: exit.sendPort,
  );
  final port = await done.future.timeout(const Duration(seconds: 10));
  final hc = HttpClient();
  final r = await hc
      .getUrl(Uri.parse('http://127.0.0.1:$port/api/health'))
      .then((x) => x.close());
  final body = await r.transform(utf8.decoder).join();
  print('health: ${r.statusCode} $body');
  hc.close(force: true);
  ctrl!.send('stop');
  await exit.first.timeout(const Duration(seconds: 5));
  print('ISO SMOKE OK (port=$port, graceful stop done)');
  await dir.delete(recursive: true);
}
