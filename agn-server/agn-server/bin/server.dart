/// AGN Server —— 独立进程入口
///
/// 用法：dart run bin/server.dart [port]（环境变量 AGN_PORT / AGN_DATA / AGN_WEBUI）
/// App 内嵌不经过这里：直接调用 package:agn_server/bootstrap.dart 的 AgnServer.start。
library;

import 'dart:io';

import 'package:agn_server/bootstrap.dart';

Future<void> main(List<String> args) async {
  final port = int.tryParse(
          args.isNotEmpty ? args[0] : Platform.environment['AGN_PORT'] ?? '') ??
      11828;
  final dataDir =
      Platform.environment['AGN_DATA'] ?? '${Directory.current.path}/data';
  final webuiDir = Platform.environment['AGN_WEBUI'];

  final bound = await AgnServer.start(
      dataDir: dataDir, port: port, webuiDir: webuiDir);
  print('AGN Server v1.4.24');
  print('  REST : http://0.0.0.0:$bound/api/health');
  print('  WS   : ws://0.0.0.0:$bound/ws');
  if (webuiDir != null) print('  WebUI: http://0.0.0.0:$bound/');
  print('  数据 : $dataDir');
}
