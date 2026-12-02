// v5 插件生态批：P0-11/P0-12（dsh plugin-kit 兼容层）纯函数回归。
// 覆盖：parseDshManifest（必填/枚举/上限/id 模式/唯一性）、
// dshManifestToToolPkg（字段映射表 + unmapped 如实）、parseDshView
// （组件目录/绑定路径/深度统计）、fetchDshVersionMeta 与 tarball
// 链的注入式离线测试（HTTP 执行器桩，失败如实报）、P2-11 真 SHA-256。
library;
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' as ziparc;
import 'package:crypto/crypto.dart' as crypto;
import 'package:test/test.dart';

import 'package:agn_server/plugin_dsh.dart';
import 'package:agn_server/plugin_dsh_downloader.dart';
import 'package:agn_server/plugin_runtime.dart';

void main() {
  // ---- 测试夹具 ----
  Map<String, dynamic> _pkgJson({
    String name = 'dsh-demo',
    String version = '1.0.0',
    Map<String, dynamic>? dshGo,
  }) {
    return <String, dynamic>{
      'name': name,
      'version': version,
      'description': 'demo dsh plugin',
      'dshGo': dshGo ??
          <String, dynamic>{
            'v': 1,
            'title': 'Demo',
            'contributes': <String, dynamic>{
              'composer.tools': [
                {'id': 'demo_tool', 'label': 'Demo'},
              ],
              'message.actions': [
                {'id': 'act1', 'label': '动作一'},
                {'id': 'act2', 'label': '动作二'},
              ],
              'panels': [
                {
                  'id': 'panel1',
                  'title': '面板',
                  'view': 'views/main.json',
                },
              ],
            },
            'capabilities': ['files'],
          },
    };
  }

  group('P0-11 parseDshManifest', () {
    test('M1 合法 manifest 全量解析（贡献面/能力/面板）', () {
      final r = parseDshManifest(_pkgJson());
      expect(r['ok'], true, reason: '${r['errors']}');
      expect(r['name'], 'dsh-demo');
      expect(r['version'], '1.0.0');
      final surfaces = r['surfaces'] as Map<String, dynamic>;
      expect((surfaces['composer.tools'] as List).length, 1);
      expect((surfaces['message.actions'] as List).length, 2);
      expect((surfaces['panels'] as List).length, 1);
      expect(r['capabilities'], ['files']);
    });

    test('M2 缺 dshGo / 缺 contributes / v≠1 如实报错', () {
      final noDsh = <String, dynamic>{'name': 'x', 'version': '1.0.0'};
      expect(parseDshManifest(noDsh)['ok'], false);
      final noContributes = _pkgJson(dshGo: <String, dynamic>{
        'v': 1,
      });
      expect(parseDshManifest(noContributes)['ok'], false);
      final v2 = _pkgJson(dshGo: <String, dynamic>{
        'v': 2,
        'contributes': <String, dynamic>{},
      });
      final r = parseDshManifest(v2);
      expect(r['ok'], false);
      expect((r['errors'] as List).any((e) => e.toString().contains('v 必须为 1')),
          true);
    });

    test('M3 composer.tools 超上限 2 报错', () {
      final over = _pkgJson(dshGo: <String, dynamic>{
        'v': 1,
        'contributes': <String, dynamic>{
          'composer.tools': [
            for (var i = 0; i < 3; i++) {'id': 't$i', 'label': 'T$i'},
          ],
        },
      });
      final r = parseDshManifest(over);
      expect(r['ok'], false);
      expect((r['errors'] as List).any((e) => e.toString().contains('超过协议上限')),
          true);
    });

    test('M4 id 非法字符报错 + 同包 id 重复报错', () {
      final dup = _pkgJson(dshGo: <String, dynamic>{
        'v': 1,
        'contributes': <String, dynamic>{
          'composer.tools': [
            {'id': 'same', 'label': 'A'},
          ],
          'message.actions': [
            {'id': 'same', 'label': 'B'},
          ],
        },
      });
      final r = parseDshManifest(dup);
      expect(r['ok'], false);
      expect((r['errors'] as List).any((e) => e.toString().contains('重复')), true);
      final bad = _pkgJson(dshGo: <String, dynamic>{
        'v': 1,
        'contributes': <String, dynamic>{
          'composer.tools': [
            {'id': '非法 id!', 'label': 'A'},
          ],
        },
      });
      expect(parseDshManifest(bad)['ok'], false);
    });

    test('M5 非 Map 输入 / 大小超 16KiB 报错', () {
      expect(parseDshManifest('not a map')['ok'], false);
      final big = _pkgJson(dshGo: <String, dynamic>{
        'v': 1,
        'contributes': <String, dynamic>{
          'panels': [
            {
              'id': 'p1',
              'title': 'T',
              'view': 'v.json',
              // 塞超长字段撑过 16KiB。
              'description': 'x' * 20000,
            },
          ],
        },
      });
      final r = parseDshManifest(big);
      expect(r['ok'], false);
      expect((r['errors'] as List).any((e) => e.toString().contains('超过上限')),
          true);
    });
  });

  group('P0-11 dshManifestToToolPkg 字段映射', () {
    test('T1 映射表：tools/mounts/permissions + unmapped 如实', () {
      final parsed = parseDshManifest(_pkgJson());
      final mapped = dshManifestToToolPkg(parsed);
      final m = mapped['manifest'] as Map<String, dynamic>;
      expect(m['name'], 'dsh-demo');
      expect(m['version'], '1.0.0');
      expect(m['tools'], ['demo_tool']);
      expect(m['permissions'], ['file_read', 'file_write']);
      expect(m['mounts'], containsAll(['plusmenu', 'msgmenu', 'panel']));
      expect(m['risk'], 'medium');
      expect(m['source_kind'], 'dsh');
      // unmapped：wants/audio 类能力如实记录，不伪造。
      final unmapped = mapped['unmapped'] as Map;
      expect(unmapped['wants'] == null, true); // 本夹具无 wants
    });

    test('T2 纯 UI 插件 tools 空 → warning + unmapped 面记录', () {
      final parsed = parseDshManifest(_pkgJson(dshGo: <String, dynamic>{
        'v': 1,
        'contributes': <String, dynamic>{
          'overlays': [
            {'id': 'ov1', 'text': 'hi'},
          ],
          'media': [
            {'id': 'm1'},
          ],
        },
      }));
      final mapped = dshManifestToToolPkg(parsed);
      final m = mapped['manifest'] as Map<String, dynamic>;
      expect(m['tools'], isEmpty);
      expect((mapped['warnings'] as List).isNotEmpty, true);
      final unmapped = mapped['unmapped'] as Map;
      expect(unmapped['overlays'] != null, true);
      expect(unmapped['media'] != null, true);
    });

    test('T3 capabilities audio/voice/micro → unmapped（AGN 无对应权限）', () {
      final parsed = parseDshManifest(_pkgJson(dshGo: <String, dynamic>{
        'v': 1,
        'contributes': <String, dynamic>{},
        'capabilities': ['audio', 'voice'],
      }));
      final mapped = dshManifestToToolPkg(parsed);
      final unmapped = mapped['unmapped'] as Map;
      expect(unmapped['capability:audio'] != null, true);
      expect(unmapped['capability:voice'] != null, true);
      expect((mapped['manifest'] as Map)['permissions'], isEmpty);
    });
  });

  group('P0-12 parseDshView', () {
    test('V1 合法组件树（stack/text/metric/list + 绑定）', () {
      final r = parseDshView(<String, dynamic>{
        'type': 'stack',
        'title': '面板',
        'children': [
          {'type': 'text', 'text': 'hello'},
          {
            'type': 'metric',
            'label': {'\$': 'data.items[0].name'},
            'value': {'\$': 'data.items[0].count'},
          },
          {
            'type': 'list',
            'list': {'\$': 'data.rows'},
          },
        ],
      });
      expect(r['ok'], true, reason: '${r['errors']}');
      final stats = r['stats'] as Map;
      expect(stats['nodes'], greaterThan(1));
    });

    test('V2 未知组件 → warning 降级占位；缺 type → error', () {
      final r = parseDshView(<String, dynamic>{
        'type': 'stack',
        'children': [
          {'type': 'notAComponent'},
          {'text': 'no type'},
        ],
      });
      expect(r['ok'], false); // 缺 type 是 error
      expect((r['warnings'] as List).isNotEmpty, true);
    });

    test('V3 非法绑定路径 → error', () {
      final r = parseDshView(<String, dynamic>{
        'type': 'metric',
        'value': {'\$': 'notData.path'},
      });
      expect(r['ok'], false);
      expect((r['errors'] as List).any((e) => e.toString().contains('notData')),
          true);
    });
  });

  group('P0-12 npm 下载链（注入式离线）', () {
    test('N1 fetchDshVersionMeta 公网失败 → npmmirror 回落成功', () async {
      final metaJson = jsonEncode(<String, dynamic>{
        'dist': {
          'integrity': 'sha512-abc',
          'tarball': 'https://registry.example/tar.tgz',
          'unpackedSize': 1234,
        },
        '_npmUser': {'name': 'someone'},
      });
      Uri? firstUrl;
      final fetch = (Uri url) async {
        if (firstUrl == null) {
          firstUrl = url;
          return <String, dynamic>{'status': 504, 'body': Uint8List(0)};
        }
        return <String, dynamic>{
          'status': 200,
          'body': Uint8List.fromList(utf8.encode(metaJson)),
        };
      };
      final r = await fetchDshVersionMeta('dsh-demo', '1.0.0', fetch: fetch);
      expect(r['ok'], true);
      expect(r['registry'], 'https://registry.npmmirror.com');
      expect(firstUrl.toString(),
          'https://registry.npmjs.org/dsh-demo/1.0.0');
    });

    test('N2 两次都失败 → errors 含两个 registry 的真实原因', () async {
      final fetch = (Uri url) async => throw Exception('offline');
      final r = await fetchDshVersionMeta('x', '1.0.0', fetch: fetch);
      expect(r['ok'], false);
      expect((r['errors'] as List).length, 2);
      expect((r['errors'] as List).every((e) => e.toString().contains('offline')),
          true);
    });

    test('N3 tarball integrity 校验：正确摘要通过 / 篡改拒绝', () async {
      final body = Uint8List.fromList(utf8.encode('tarball-bytes'));
      final integrity =
          'sha512-${base64.encode(crypto.sha512.convert(body).bytes)}';
      final ok = await downloadDshTarball('https://x/t.tgz', integrity,
          fetch: (u) async => <String, dynamic>{'status': 200, 'body': body});
      expect(ok['ok'], true);
      expect(ok['verified'], true);
      final bad = await downloadDshTarball(
          'https://x/t.tgz', 'sha512-${base64.encode(List.filled(64, 1))}',
          fetch: (u) async => <String, dynamic>{'status': 200, 'body': body});
      expect(bad['ok'], false);
      expect(bad['verified'], false);
    });

    test('N4 extractDshPackage：tgz 解包 + view 提取 + 穿越拒绝', () {
      final pj = _pkgJson();
      final view = <String, dynamic>{
        'type': 'stack',
        'title': '面板',
        'children': [
          {'type': 'text', 'text': 'hi'},
        ],
      };
      // 手工构造 tar（archive 4.x TarEncoder 对连续小文件有内容并入
      // 文件名的打包怪癖且 size 编码不可靠——真实 npm tarball 由系统 tar
      // 打包不受影响。夹具走原始字节构造：标准 ustar 头（octal size +
      // NUL 终止 + 完整字段区）+ 512B 对齐 + 全零尾块）。
      Uint8List tarEntry(String name, List<int> content) {
        final nameBytes = utf8.encode(name);
        final sizeStr =
            content.length.toRadixString(8).padLeft(11, '0') + '\x00';
        final header = List<int>.filled(512, 0);
        header.setRange(0, nameBytes.length, nameBytes);
        header.setRange(100, 108, utf8.encode('0000644\x00'));
        header.setRange(108, 116, utf8.encode('0000000\x00'));
        header.setRange(116, 124, utf8.encode('0000000\x00'));
        header.setRange(124, 124 + sizeStr.length, utf8.encode(sizeStr));
        header.setRange(136, 148, utf8.encode('00000000000\x00'));
        header[156] = 0x30; // typeflag '0'（普通文件）。
        header.setRange(257, 263, utf8.encode('ustar\x00'));
        header.setRange(263, 265, utf8.encode('00'));
        var checksum = 0;
        for (var i = 0; i < 512; i++) {
          checksum += i >= 148 && i < 156 ? 0x20 : header[i];
        }
        final chkStr = checksum.toRadixString(8).padLeft(6, '0') + '\x00 ';
        header.setRange(148, 156, utf8.encode(chkStr));
        final pad = (512 - (content.length % 512)) % 512;
        return Uint8List.fromList(
            [...header, ...content, ...List<int>.filled(pad, 0)]);
      }

      final tar = BytesBuilder()
        ..add(tarEntry('package/package.json', utf8.encode(jsonEncode(pj))))
        ..add(tarEntry(
            'package/lib/index.js', utf8.encode('module.exports = {}')))
        ..add(tarEntry(
            'package/views/main.json', utf8.encode(jsonEncode(view))))
        ..add(tarEntry('package/../evil.txt', utf8.encode('evil')))
        ..add(Uint8List(1024)); // 两个全零尾块。
      final tgz =
          Uint8List.fromList(ziparc.GZipEncoder().encode(tar.takeBytes()));
      final r = extractDshPackage(tgz);
      expect(r['ok'], false); // 穿越路径报错（拒绝不吞）
      expect((r['errors'] as List).any((e) => e.toString().contains('穿越')),
          true);
      // 除穿越项外其余提取正常：packageJson 与 views 已就位。
      expect((r['packageJson'] as Map)['name'], 'dsh-demo');
      expect((r['views'] as Map)['panel1'], isNotNull);
      expect(r['scripts'], 'module.exports = {}');
    });
  });

  group('P2-11 真 SHA-256', () {
    test('S1 putPackage 登记真 sha256（64 hex，与 crypto 包一致）', () {
      final src = 'var x = 1;';
      final extras = PluginScriptStore.putPackage(
          <String, dynamic>{}, 'p', <String, String>{'t': src});
      final got = (extras['plugin_scripts'] as Map)['p']
          as Map;
      final sha = got['t']['sha256'].toString();
      expect(sha, crypto.sha256.convert(utf8.encode(src)).toString());
      expect(sha.length, 64);
      // 旧算法 FNV-1a 128bit 仍可独立计算（兼容旧数据核对）。
      expect(fnv1a128(src).length, 32);
      expect(fnv1a128(src) == sha, false);
    });

    test('S2 verifyIntegrity 兼容旧 FNV 登记（重装前不误杀）', () {
      final src = 'legacy script';
      final legacy = fnv1a128(src);
      final extras = <String, dynamic>{
        'plugin_scripts': <String, dynamic>{
          'p': <String, dynamic>{
            't': <String, dynamic>{'source': src, 'sha256': legacy},
          },
        },
      };
      expect(PluginScriptStore.verifyIntegrity(extras, 'p', 't', src), true);
      expect(
          PluginScriptStore.verifyIntegrity(extras, 'p', 't', 'tampered'),
          false);
    });
  });

  group('P1-27/P2-12 msgmenu 注册表', () {
    test('G1 dsh message.actions 贡献项注册（label ≤12）', () {
      // 直接构造 InstalledToolPkg.toJson 形状（collectPluginMsgMenu 消费面）。
      final installed = <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'dsh-demo',
          'manifest': <String, dynamic>{
            'mounts': ['msgmenu'],
            'dsh': _pkgJson()['dshGo'],
          },
        },
      ];
      final r = collectPluginMsgMenuDetailed(installed);
      final entries = r['entries'] as List;
      expect(entries.length, 2);
      expect(entries[0]['label'], '动作一');
      expect(entries[0]['kind'], 'dsh');
      expect(entries[0]['pkg'], 'dsh-demo');
      expect(entries[0]['id'], 'act1');
    });

    test('G2 AGNP 整包注册（description 为 label）+ 超长跳过', () {
      final installed = <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'agn-pkg',
          'manifest': <String, dynamic>{
            'mounts': ['msgmenu'],
            'description': '短描述',
          },
        },
        <String, dynamic>{
          'name': 'agn-long',
          'manifest': <String, dynamic>{
            'mounts': ['msgmenu'],
            'description': '这是一个超过十二个字符的超长描述',
          },
        },
      ];
      final r = collectPluginMsgMenuDetailed(installed);
      expect((r['entries'] as List).length, 1);
      expect((r['entries'] as List)[0]['kind'], 'agn');
      expect((r['skipped'] as List).isNotEmpty, true);
    });

    test('G3 非 msgmenu 挂载位不注册', () {
      final installed = <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'panel-only',
          'manifest': <String, dynamic>{
            'mounts': ['panel'],
            'dsh': _pkgJson()['dshGo'],
          },
        },
      ];
      expect(collectPluginMsgMenu(installed), isEmpty);
    });

    test('G4 mounts 已实现集合含 msgmenu（挂载位落地）', () {
      expect(kPluginMountsImplemented.contains('msgmenu'), true);
      expect(kPluginMountsImplemented.contains('panel'), true);
    });
  });
}
