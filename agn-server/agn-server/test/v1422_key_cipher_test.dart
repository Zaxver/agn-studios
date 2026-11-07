// v1.4.22 回归：API Key 落盘轻量混淆（用户「随便弄一下就行」）
// · 密文 roundtrip、幂等、老明文兼容、篡改/错盐不产生乱码 Key
// · Store.flush 后文件里不含明文 realKey；重新 load 后内存恢复明文
// · flush 不污染内存（本次进程内后续请求仍拿得到真 Key）
// · 老版本数据文件（无 vault 字段、Key 为明文）平滑升级
import 'dart:convert';
import 'dart:io';

import 'package:agn_server/key_cipher.dart';
import 'package:agn_server/store.dart';
import 'package:test/test.dart';

void main() {
  group('KeyCipher 基础', () {
    final cipher = KeyCipher(List<int>.generate(16, (i) => i * 7 + 3));

    test('roundtrip：常见 Key / 中文 / 特殊字符 / 长串', () {
      final samples = <String>[
        'sk-proj-abcDEF1234567890',
        'sk-中文-密钥-🔑',
        'x'.padRight(4096, 'x'),
        'a=b&c?d#e%f/g+h',
        'line1\nline2\ttab',
      ];
      for (final s in samples) {
        final sealed = cipher.seal(s);
        expect(sealed, startsWith(KeyCipher.prefix));
        expect(sealed, isNot(equals(s)));
        expect(cipher.open(sealed), s);
      }
    });

    test('空串不加密；已是密文再 seal 保持幂等', () {
      expect(cipher.seal(''), '');
      final once = cipher.seal('sk-abc');
      expect(cipher.seal(once), once);
    });

    test('非密文（老明文）原样返回', () {
      expect(cipher.open('sk-plain-legacy-123'), 'sk-plain-legacy-123');
      expect(cipher.open(''), '');
    });

    test('篡改 / 截断 / 非法 base64 不抛异常且原样返回', () {
      final sealed = cipher.seal('sk-secret');
      final tampered = sealed.substring(0, sealed.length - 4) + 'AAAA';
      expect(cipher.open(tampered), tampered);
      expect(cipher.open('${KeyCipher.prefix}!!!'), '${KeyCipher.prefix}!!!');
      expect(cipher.open(KeyCipher.prefix), KeyCipher.prefix);
    });

    test('用错盐解不开时返回原串，绝不产出乱码 Key', () {
      final other = KeyCipher(List<int>.generate(16, (i) => 200 - i));
      final sealed = cipher.seal('sk-secret');
      expect(other.open(sealed), sealed);
    });

    test('toJson / fromJson 还原盐；损坏 vault 回退 fresh 不抛异常', () {
      final a = KeyCipher.fresh();
      final b = KeyCipher.fromJson(a.toJson());
      expect(b.salt, a.salt);
      final s = a.seal('sk-roundtrip');
      expect(b.open(s), 'sk-roundtrip');
      expect(KeyCipher.fromJson(null).salt.length, 16);
      expect(KeyCipher.fromJson({'salt': '!!!not-base64!!!'}).salt.length, 16);
    });
  });

  group('Store 集成', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('agn_v1422_'));
    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    Map<String, dynamic> readFile() =>
        jsonDecode(File('${dir.path}/agn_data.json').readAsStringSync())
            as Map<String, dynamic>;

    test('flush 后明文不出文件、盐随文件走，load 后恢复明文', () {
      final s1 = Store(dir.path)..seed();
      s1.keys.add({
        'kid': 'k1',
        'prov': 'p',
        'dname': '',
        'realKey': 'sk-super-secret-9527',
        'status': 'available',
      });
      s1.flush();

      final j = readFile();
      final stored = (j['keys'] as List).first['realKey'] as String;
      expect(stored, startsWith(KeyCipher.prefix));
      expect(jsonEncode(j), isNot(contains('sk-super-secret-9527')));
      expect((j['vault'] as Map)['salt'], isA<String>());
      // 关键：flush 不能把内存里的 Key 也换成密文
      expect(s1.keys.first['realKey'], 'sk-super-secret-9527');

      final s2 = Store(dir.path)..seed();
      expect(s2.keys.first['realKey'], 'sk-super-secret-9527');
    });

    test('老数据文件（无 vault、明文 Key）可直接读，下次 flush 自动转密文', () {
      File('${dir.path}/agn_data.json').writeAsStringSync(jsonEncode({
        'config': {},
        'conversations': [],
        'keys': [
          {
            'kid': 'old1',
            'prov': 'p',
            'dname': '',
            'realKey': 'sk-legacy-plaintext',
            'status': 'available',
          }
        ],
        'providers': [],
        'models': [],
        'personas': [],
        'memories': [],
        'skills': [],
        'stats': {},
      }));
      final s = Store(dir.path)..seed();
      expect(s.keys.first['realKey'], 'sk-legacy-plaintext');
      s.flush();
      final j = readFile();
      expect((j['keys'] as List).first['realKey'] as String,
          startsWith(KeyCipher.prefix));
      expect(jsonEncode(j), isNot(contains('sk-legacy-plaintext')));
      expect((j['vault'] as Map)['salt'], isA<String>());
    });

    test('多把 Key 全部加密且互不串扰；原子写无 .tmp 残留', () {
      final s = Store(dir.path)..seed();
      for (var i = 0; i < 5; i++) {
        s.keys.add({
          'kid': 'k$i',
          'prov': 'p',
          'dname': '',
          'realKey': 'sk-key-$i-abcdefghijklmnop',
          'status': 'available',
        });
      }
      s.flush();
      final j = readFile();
      final sealed = (j['keys'] as List)
          .map((k) => (k as Map)['realKey'] as String)
          .toList();
      expect(sealed.every((x) => x.startsWith(KeyCipher.prefix)), isTrue);
      expect(sealed.toSet().length, 5);
      expect(File('${dir.path}/agn_data.json.tmp').existsSync(), isFalse);
      final s2 = Store(dir.path)..seed();
      for (var i = 0; i < 5; i++) {
        expect(s2.keys[i]['realKey'], 'sk-key-$i-abcdefghijklmnop');
      }
    });
  });
}
