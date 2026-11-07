// v1.4.22 回归：/api/files/raw（历史消息附件原始字节预览）
// · 正常返回二进制与正确 content-type
// · 只允许 uploads/ 前缀，防目录穿越，文件不存在返回 404
import 'dart:io';
import 'dart:typed_data';

import 'package:agn_server/exec.dart';
import 'package:agn_server/store.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

void main() {
  late Directory root;
  late shelf.Handler handler;
  late List<int> pngBytes;

  setUp(() {
    root = Directory.systemTemp.createTempSync('agn_v1422_raw_');
    Directory('${root.path}/uploads').createSync(recursive: true);
    pngBytes = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3, 4]);
    File('${root.path}/uploads/pic.png').writeAsBytesSync(pngBytes);
    File('${root.path}/uploads/notes.txt').writeAsStringSync('hello agn');
    File('${root.path}/secret.txt').writeAsStringSync('should-not-leak');
    final store = Store('${root.path}/data')..config = <String, dynamic>{};
    handler = ExecService(store, root.path).router.call;
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  Future<shelf.Response> get(String path) async => await handler(
      shelf.Request('GET', Uri.parse('http://localhost$path')));

  test('图片返回原始字节与 image/png', () async {
    final r = await get('/files/raw?path=uploads/pic.png');
    expect(r.statusCode, 200);
    expect(r.headers['content-type'], 'image/png');
    expect(await r.read().expand((x) => x).toList(), pngBytes);
  });

  test('文本附件返回 octet-stream 且字节完整', () async {
    final r = await get('/files/raw?path=uploads/notes.txt');
    expect(r.statusCode, 200);
    expect(r.headers['content-type'], 'application/octet-stream');
    expect(String.fromCharCodes(await r.read().expand((x) => x).toList()),
        'hello agn');
  });

  test('非 uploads/ 路径一律 403，工作区其它文件不外泄', () async {
    expect((await get('/files/raw?path=secret.txt')).statusCode, 403);
    expect((await get('/files/raw?path=data/agn_data.json')).statusCode, 403);
    expect((await get('/files/raw?path=')).statusCode, 403);
  });

  test('目录穿越与不存在的文件不是 200', () async {
    expect((await get('/files/raw?path=uploads/../secret.txt')).statusCode,
        isNot(200));
    expect((await get('/files/raw?path=uploads/missing.png')).statusCode, 404);
  });
}
