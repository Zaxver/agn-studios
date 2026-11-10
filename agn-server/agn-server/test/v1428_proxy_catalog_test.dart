// 纯配置/数据层；真实代理应用与每日拉取由主 agent 接线；内置快照非实时。
//
// v1.4.28 独立模块回归：http_proxy.dart（代理配置解析/校验/URI/凭据/护栏/诊断）
// 与 models_dev_catalog.dart（内置静态目录 + 查询 + live 合并）的全部纯函数。
// 全部为纯逻辑测试，不依赖网络、不写文件、不触碰既有业务代码。
library;

import 'dart:convert';

import 'package:test/test.dart';
import 'package:agn_server/http_proxy.dart';
import 'package:agn_server/models_dev_catalog.dart';

ProxyConfig _cfg({
  String host = 'proxy.example.com',
  int port = 8080,
  String? username,
  String? password,
  bool enabled = true,
  List<String> noProxy = const <String>[],
}) =>
    ProxyConfig(
      host: host,
      port: port,
      username: username,
      password: password,
      enabled: enabled,
      noProxy: noProxy,
    );

List<Map<String, dynamic>> _miniBuiltin() => <Map<String, dynamic>>[
      <String, dynamic>{
        'provider': 'openai',
        'id': 'gpt-4o',
        'name': 'GPT-4o',
        'contextWindow': 128000,
        'capabilities': <String>['tool_call'],
        'source': 'builtin-snapshot',
      },
      <String, dynamic>{
        'provider': 'openai',
        'id': 'gpt-4o-mini',
        'name': 'GPT-4o mini',
        'contextWindow': 128000,
        'capabilities': <String>['tool_call'],
        'source': 'builtin-snapshot',
      },
    ];

void main() {
  // -------------------------------------------------------------------------
  group('parseProxyConfig · 字段别名与合法输入', () {
    test('完整配置解析出全部字段', () {
      final ProxyConfig? c = parseProxyConfig(<String, dynamic>{
        'host': 'proxy.example.com',
        'port': 8080,
        'username': 'alice',
        'password': 's3cr3t',
        'enabled': true,
        'noProxy': <String>['localhost', '*.internal'],
      });
      expect(c, isNotNull);
      expect(c!.host, 'proxy.example.com');
      expect(c.port, 8080);
      expect(c.username, 'alice');
      expect(c.password, 's3cr3t');
      expect(c.enabled, isTrue);
      expect(c.noProxy, <String>['localhost', '*.internal']);
    });

    test('host 别名 addr / server', () {
      expect(parseProxyConfig(<String, dynamic>{
        'addr': 'a.example.com',
        'port': 3128,
      })!.host, 'a.example.com');
      expect(parseProxyConfig(<String, dynamic>{
        'server': 'b.example.com',
        'port': 3128,
      })!.host, 'b.example.com');
      // 优先级：host 先于 addr/server
      expect(parseProxyConfig(<String, dynamic>{
        'host': 'first',
        'addr': 'second',
        'server': 'third',
        'port': 1,
      })!.host, 'first');
    });

    test('凭据别名 user / pass / token', () {
      final ProxyConfig c1 = parseProxyConfig(<String, dynamic>{
        'host': 'h',
        'port': 1,
        'user': 'u1',
        'pass': 'p1',
      })!;
      expect(c1.username, 'u1');
      expect(c1.password, 'p1');
      final ProxyConfig c2 = parseProxyConfig(<String, dynamic>{
        'host': 'h',
        'port': 1,
        'user': 'u2',
        'token': 'tok',
      })!;
      expect(c2.username, 'u2');
      expect(c2.password, 'tok');
    });

    test('noProxy 别名 bypass / exclude', () {
      expect(
          parseProxyConfig(<String, dynamic>{
            'host': 'h',
            'port': 1,
            'bypass': <String>['a.com'],
          })!.noProxy,
          <String>['a.com']);
      expect(
          parseProxyConfig(<String, dynamic>{
            'host': 'h',
            'port': 1,
            'exclude': <String>['b.com'],
          })!.noProxy,
          <String>['b.com']);
    });

    test('enabled=false 保留，缺省为 true', () {
      expect(
          parseProxyConfig(<String, dynamic>{
            'host': 'h',
            'port': 1,
            'enabled': false,
          })!.enabled,
          isFalse);
      expect(
          parseProxyConfig(<String, dynamic>{
            'host': 'h',
            'port': 1,
          })!.enabled,
          isTrue);
      expect(
          parseProxyConfig(<String, dynamic>{
            'host': 'h',
            'port': 1,
            'enabled': 'no',
          })!.enabled,
          isFalse);
    });

    test('noProxy 逗号分隔字符串', () {
      expect(
          parseProxyConfig(<String, dynamic>{
            'host': 'h',
            'port': 1,
            'noProxy': 'a.com, *.b.com , , c.com',
          })!.noProxy,
          <String>['a.com', '*.b.com', 'c.com']);
    });

    test('port 字符串可解析、num 可解析', () {
      expect(
          parseProxyConfig(<String, dynamic>{
            'host': 'h',
            'port': '8080',
          })!.port,
          8080);
      expect(
          parseProxyConfig(<String, dynamic>{
            'host': 'h',
            'port': 8080.0,
          })!.port,
          8080);
    });
  });

  // -------------------------------------------------------------------------
  group('parseProxyConfig · 非法输入返回 null', () {
    test('非 Map 输入（null / 字符串 / List / 数字）返回 null', () {
      expect(parseProxyConfig(null), isNull);
      expect(parseProxyConfig('proxy.example.com'), isNull);
      expect(parseProxyConfig(<int>[1, 2]), isNull);
      expect(parseProxyConfig(42), isNull);
    });

    test('空 / 空白 / 非法 host 返回 null', () {
      expect(parseProxyConfig(<String, dynamic>{'host': '', 'port': 8080}),
          isNull);
      expect(parseProxyConfig(<String, dynamic>{'host': '   ', 'port': 8080}),
          isNull);
      expect(parseProxyConfig(<String, dynamic>{'port': 8080}), isNull);
      expect(
          parseProxyConfig(<String, dynamic>{
            'host': 'http://proxy.example.com',
            'port': 8080,
          }),
          isNull);
      expect(
          parseProxyConfig(<String, dynamic>{
            'host': 'bad host',
            'port': 8080,
          }),
          isNull);
    });

    test('port 越界（0 / 65536 / 70000 / 负数）返回 null', () {
      for (final dynamic p in <dynamic>[0, 65536, 70000, -1]) {
        expect(parseProxyConfig(<String, dynamic>{'host': 'h', 'port': p}),
            isNull,
            reason: 'port=$p 应判非法');
      }
    });

    test('port 缺失 / 无法解析返回 null（不伪造默认端口）', () {
      expect(parseProxyConfig(<String, dynamic>{'host': 'h'}), isNull);
      expect(parseProxyConfig(<String, dynamic>{'host': 'h', 'port': 'abc'}),
          isNull);
      expect(parseProxyConfig(<String, dynamic>{'host': 'h', 'port': null}),
          isNull);
    });
  });

  // -------------------------------------------------------------------------
  group('ProxyConfig.toJson', () {
    test('toJson 往返可重新解析且字段一致', () {
      final ProxyConfig c = _cfg(
        host: 'p.example.com',
        port: 3128,
        username: 'u',
        password: 'p',
        noProxy: <String>['localhost'],
      );
      final Map<String, dynamic> json = c.toJson();
      expect(json['host'], 'p.example.com');
      expect(json['port'], 3128);
      expect(json['username'], 'u');
      expect(json['password'], 'p');
      expect(json['enabled'], isTrue);
      expect(json['noProxy'], <String>['localhost']);
      final ProxyConfig? back = parseProxyConfig(json);
      expect(back, isNotNull);
      expect(back!.host, c.host);
      expect(back.port, c.port);
      expect(back.username, c.username);
      expect(back.password, c.password);
      expect(back.noProxy, c.noProxy);
    });
  });

  // -------------------------------------------------------------------------
  group('proxyUri', () {
    test('无凭据不带 @，形如 http://host:port', () {
      expect(proxyUri(_cfg()), 'http://proxy.example.com:8080');
      expect(proxyUri(_cfg())!.contains('@'), isFalse);
    });

    test('有凭据逐段 percent-encode', () {
      expect(
        proxyUri(_cfg(username: 'a b', password: 'p@ss:word')),
        'http://a%20b:p%40ss%3Aword@proxy.example.com:8080',
      );
    });

    test('仅用户名（密码为空）仍带 @，形如 user:@host:port', () {
      expect(proxyUri(_cfg(host: 'h', port: 1, username: 'alice')),
          'http://alice:@h:1');
    });

    test('非法 host / 越界 port 返回 null', () {
      expect(proxyUri(_cfg(host: '', port: 8080)), isNull);
      expect(proxyUri(_cfg(host: 'h', port: 0)), isNull);
      expect(proxyUri(_cfg(host: 'h', port: 70000)), isNull);
    });
  });

  // -------------------------------------------------------------------------
  group('basicAuthHeader', () {
    test('无凭据返回 null', () {
      expect(basicAuthHeader(_cfg()), isNull);
    });

    test('标准 user:pass → Basic dXNlcjpwYXNz', () {
      expect(basicAuthHeader(_cfg(username: 'user', password: 'pass')),
          'Basic dXNlcjpwYXNz');
    });

    test('空密码 → user: 的 Base64', () {
      expect(basicAuthHeader(_cfg(username: 'user', password: '')),
          'Basic dXNlcjo=');
    });

    test('手写 base64/UTF-8 与 dart:convert 结果一致（含非 ASCII、补齐边界）', () {
      const List<List<String>> cases = <List<String>>[
        <String>['', ''],
        <String>['x', ''],
        <String>['xy', ''],
        <String>['x', 'y'],
        <String>['user', 'pass'],
        <String>['用户', '密'],
        <String>['a🔑', 'b/c:'],
        <String>['alice', 's3cr3t!'],
      ];
      for (final List<String> c in cases) {
        final String u = c[0];
        final String p = c[1];
        final String expected =
            'Basic ${base64.encode(utf8.encode('$u:$p'))}';
        expect(basicAuthHeader(_cfg(username: u, password: p)), expected,
            reason: 'u=$u p=$p');
      }
    });
  });

  // -------------------------------------------------------------------------
  group('shouldBypassProxy · 回环强制直连护栏', () {
    final ProxyConfig c = _cfg(); // 未配置任何 noProxy
    test('localhost / 127.* / ::1 即使无 noProxy 也直连', () {
      expect(shouldBypassProxy(c, 'localhost'), isTrue);
      expect(shouldBypassProxy(c, '127.0.0.1'), isTrue);
      expect(shouldBypassProxy(c, '127.0.0.2'), isTrue);
      expect(shouldBypassProxy(c, '::1'), isTrue);
    });

    test('大小写 / 末尾点 / 带端口 / 方括号 IPv6 归一化后仍直连', () {
      expect(shouldBypassProxy(c, 'LOCALHOST'), isTrue);
      expect(shouldBypassProxy(c, 'localhost.'), isTrue);
      expect(shouldBypassProxy(c, 'localhost:8080'), isTrue);
      expect(shouldBypassProxy(c, '127.0.0.1:3000'), isTrue);
      expect(shouldBypassProxy(c, '[::1]:3000'), isTrue);
    });

    test('外部主机未配置 noProxy 时不直连', () {
      expect(shouldBypassProxy(c, 'api.example.com'), isFalse);
      expect(shouldBypassProxy(c, 'example.org'), isFalse);
    });
  });

  group('shouldBypassProxy · noProxy 白名单', () {
    test('精确匹配（大小写不敏感）', () {
      final ProxyConfig c = _cfg(noProxy: <String>['internal.example.com']);
      expect(shouldBypassProxy(c, 'internal.example.com'), isTrue);
      expect(shouldBypassProxy(c, 'INTERNAL.EXAMPLE.COM'), isTrue);
      expect(shouldBypassProxy(c, 'other.com'), isFalse);
    });

    test('*.example.com 通配匹配子域 / 多级子域 / 裸域', () {
      final ProxyConfig c = _cfg(noProxy: <String>['*.example.com']);
      expect(shouldBypassProxy(c, 'api.example.com'), isTrue);
      expect(shouldBypassProxy(c, 'a.b.example.com'), isTrue);
      expect(shouldBypassProxy(c, 'example.com'), isTrue);
      expect(shouldBypassProxy(c, 'notexample.com'), isFalse);
      expect(shouldBypassProxy(c, 'example.org'), isFalse);
    });

    test('前导点 .example.com 等价通配', () {
      final ProxyConfig c = _cfg(noProxy: <String>['.example.com']);
      expect(shouldBypassProxy(c, 'api.example.com'), isTrue);
      expect(shouldBypassProxy(c, 'example.org'), isFalse);
    });

    test('* 全放行', () {
      final ProxyConfig c = _cfg(noProxy: <String>['*']);
      expect(shouldBypassProxy(c, 'anything.com'), isTrue);
      expect(shouldBypassProxy(c, 'localhost'), isTrue);
    });

    test('精确条目不匹配子域', () {
      final ProxyConfig c = _cfg(noProxy: <String>['example.com']);
      expect(shouldBypassProxy(c, 'example.com'), isTrue);
      expect(shouldBypassProxy(c, 'api.example.com'), isFalse);
    });
  });

  // -------------------------------------------------------------------------
  group('proxyDiagnostics', () {
    test('null 配置：configured=false 且 note 如实', () {
      final Map<String, dynamic> d = proxyDiagnostics(null);
      expect(d['configured'], isFalse);
      expect(d['host'], isNull);
      expect(d['port'], isNull);
      expect(d['hasAuth'], isFalse);
      expect(d['bypassCount'], 0);
      expect(d['note'] as String, contains('仅配置层'));
      expect(d['note'] as String, contains('真实连接由调用方应用'));
    });

    test('已配置：host/port/hasAuth/bypassCount 正确且 note 如实', () {
      final Map<String, dynamic> d = proxyDiagnostics(_cfg(
        host: 'p.example.com',
        port: 3128,
        username: 'u',
        password: 'p',
        noProxy: <String>['a.com', '*.b.com'],
      ));
      expect(d['configured'], isTrue);
      expect(d['host'], 'p.example.com');
      expect(d['port'], 3128);
      expect(d['hasAuth'], isTrue);
      expect(d['bypassCount'], 2);
      expect(d['note'] as String, contains('真实连接由调用方应用'));
    });
  });

  // -------------------------------------------------------------------------
  group('内置静态目录 · 数据完整性', () {
    test('≥10 家 provider，且含主流厂商', () {
      final List<String> providers = catalogProviders();
      expect(providers.length, greaterThanOrEqualTo(10));
      for (final String p in <String>[
        'openai',
        'anthropic',
        'google',
        'deepseek',
        'moonshot',
        'zhipu',
        'qwen',
        'groq',
        'mistral',
        'ollama',
      ]) {
        expect(providers, contains(p));
      }
    });

    test('每条含必需字段、类型正确、source 恒为 builtin-snapshot', () {
      final List<Map<String, dynamic>> all = builtinModelCatalog();
      expect(all.length, greaterThanOrEqualTo(20));
      for (final Map<String, dynamic> m in all) {
        expect(m.containsKey('provider'), isTrue);
        expect(m.containsKey('id'), isTrue);
        expect(m.containsKey('name'), isTrue);
        expect(m.containsKey('contextWindow'), isTrue);
        expect(m.containsKey('capabilities'), isTrue);
        expect(m.containsKey('source'), isTrue);
        expect(m['provider'] is String && (m['provider'] as String).isNotEmpty,
            isTrue);
        expect(m['id'] is String && (m['id'] as String).isNotEmpty, isTrue);
        expect(m['contextWindow'], isA<int>());
        expect(m['contextWindow'] as int, greaterThan(0));
        expect(m['capabilities'], isA<List>());
        for (final dynamic c in m['capabilities'] as List) {
          expect(c, isA<String>());
        }
        expect(m['source'], 'builtin-snapshot');
      }
    });

    test('不含任何价格/费用字段（不伪造实时价格）', () {
      for (final Map<String, dynamic> m in builtinModelCatalog()) {
        for (final String k in m.keys) {
          final String lk = k.toLowerCase();
          expect(lk.contains('price') || lk.contains('cost'), isFalse,
              reason: '不应出现价格字段 $k');
        }
      }
    });

    test('builtinModelCatalog 返回防御性副本', () {
      final List<Map<String, dynamic>> a = builtinModelCatalog();
      a[0]['name'] = 'MUTATED';
      (a[0]['capabilities'] as List).add('mutated-cap');
      a.removeLast();
      final List<Map<String, dynamic>> b = builtinModelCatalog();
      expect(b[0]['name'], isNot('MUTATED'));
      expect(b[0]['capabilities'], isNot(contains('mutated-cap')));
      expect(b.length, greaterThan(a.length));
    });
  });

  // -------------------------------------------------------------------------
  group('目录查询 · catalogProviders / catalogModels / searchCatalog', () {
    test('catalogProviders 去重、非空、保持顺序', () {
      final List<String> ps = catalogProviders();
      expect(ps.toSet().length, ps.length);
      expect(ps.first, 'openai');
      for (final String p in ps) {
        expect(p.trim().isNotEmpty, isTrue);
      }
    });

    test('catalogModels 大小写不敏感，未知/空返回空', () {
      final List<Map<String, dynamic>> oa = catalogModels('openai');
      expect(oa, isNotEmpty);
      for (final Map<String, dynamic> m in oa) {
        expect(m['provider'], 'openai');
      }
      expect(catalogModels('OpenAI').length, oa.length);
      expect(catalogModels(''), isEmpty);
      expect(catalogModels('no-such-provider'), isEmpty);
    });

    test('searchCatalog 命中 id / name，大小写不敏感', () {
      final List<Map<String, dynamic>> hit = searchCatalog('gpt');
      expect(hit.length, greaterThanOrEqualTo(3));
      for (final Map<String, dynamic> m in hit) {
        final bool ok = (m['provider'] as String).toLowerCase().contains('gpt') ||
            (m['id'] as String).toLowerCase().contains('gpt') ||
            (m['name'] as String).toLowerCase().contains('gpt');
        expect(ok, isTrue);
      }
      final List<Map<String, dynamic>> prov = searchCatalog('ANTHROPIC');
      expect(prov, isNotEmpty);
      for (final Map<String, dynamic> m in prov) {
        expect(m['provider'], 'anthropic');
      }
    });

    test('searchCatalog 空 query 返回全部，无命中返回空', () {
      expect(searchCatalog('').length, builtinModelCatalog().length);
      expect(searchCatalog('   ').length, builtinModelCatalog().length);
      expect(searchCatalog('zzzz-no-match-xyz'), isEmpty);
    });
  });

  // -------------------------------------------------------------------------
  group('mergeCatalogWithLive', () {
    test('live 为 null：原样返回 builtin，hasLive=false，etag 透传', () {
      final List<Map<String, dynamic>> builtin = builtinModelCatalog();
      final Map<String, dynamic> res =
          mergeCatalogWithLive(builtin, null, etag: 'W/"e1"');
      expect(res['hasLive'], isFalse);
      expect(res['models'], equals(builtin));
      expect((res['models'] as List).length, builtin.length);
      expect(res['providers'], contains('openai'));
      expect(res['etag'], 'W/"e1"');
      expect(res['note'] as String, contains('非实时'));
      expect(res['note'] as String, contains('不含实时价格'));
    });

    test('live 覆盖同 provider+id：字段覆盖 + source=live + 未命中项保留', () {
      final Map<String, dynamic> live = <String, dynamic>{
        'models': <Map<String, dynamic>>[
          <String, dynamic>{
            'provider': 'openai',
            'id': 'gpt-4o',
            'name': 'GPT-4o (live)',
            'contextWindow': 256000,
          },
        ],
      };
      final Map<String, dynamic> res =
          mergeCatalogWithLive(_miniBuiltin(), live, etag: 'abc');
      expect(res['hasLive'], isTrue);
      expect(res['etag'], 'abc');
      final List<Map<String, dynamic>> models =
          (res['models'] as List).cast<Map<String, dynamic>>();
      expect(models.length, 2);
      final Map<String, dynamic> gpt =
          models.firstWhere((Map<String, dynamic> m) => m['id'] == 'gpt-4o');
      expect(gpt['name'], 'GPT-4o (live)');
      expect(gpt['contextWindow'], 256000);
      expect(gpt['capabilities'], <String>['tool_call']); // 沿用 builtin
      expect(gpt['source'], 'live');
      final Map<String, dynamic> mini = models.firstWhere(
          (Map<String, dynamic> m) => m['id'] == 'gpt-4o-mini');
      expect(mini['source'], 'builtin-snapshot');
      expect(res['note'] as String, contains('非实时'));
    });

    test('live 独有模型追加到末尾，providers 同步更新', () {
      final Map<String, dynamic> live = <String, dynamic>{
        'models': <Map<String, dynamic>>[
          <String, dynamic>{
            'provider': 'newvendor',
            'id': 'newmodel',
            'name': 'New Model',
            'contextWindow': 8192,
            'capabilities': <String>['vision'],
          },
        ],
      };
      final Map<String, dynamic> res = mergeCatalogWithLive(_miniBuiltin(), live);
      final List<Map<String, dynamic>> models =
          (res['models'] as List).cast<Map<String, dynamic>>();
      expect(models.length, 3);
      expect(models.last['provider'], 'newvendor');
      expect(models.last['source'], 'live');
      expect(res['providers'], contains('openai'));
      expect(res['providers'], contains('newvendor'));
    });

    test('providers 分组形态（parseModelsDevSnapshot 风格）可展平覆盖', () {
      final Map<String, dynamic> live = <String, dynamic>{
        'providers': <String, dynamic>{
          'openai': <String, dynamic>{
            'models': <Map<String, dynamic>>[
              <String, dynamic>{'id': 'gpt-4o', 'name': 'GPT-4o grouped'},
            ],
          },
        },
      };
      final Map<String, dynamic> res = mergeCatalogWithLive(_miniBuiltin(), live);
      expect(res['hasLive'], isTrue);
      final List<Map<String, dynamic>> models =
          (res['models'] as List).cast<Map<String, dynamic>>();
      final Map<String, dynamic> gpt =
          models.firstWhere((Map<String, dynamic> m) => m['id'] == 'gpt-4o');
      expect(gpt['name'], 'GPT-4o grouped');
      expect(gpt['source'], 'live');
    });

    test('etag 为 null 时透传 null', () {
      final Map<String, dynamic> res =
          mergeCatalogWithLive(_miniBuiltin(), <String, dynamic>{
        'models': <Map<String, dynamic>>[
          <String, dynamic>{'provider': 'openai', 'id': 'gpt-4o', 'name': 'L'},
        ],
      });
      expect(res['etag'], isNull);
      expect(res['hasLive'], isTrue);
    });

    test('容错：畸形 live / 空快照 / 空 builtin 均不抛异常', () {
      expect(
          () => mergeCatalogWithLive(_miniBuiltin(), <String, dynamic>{
                'models': <dynamic>[
                  null,
                  42,
                  'str',
                  <String, dynamic>{
                    'provider': 'openai',
                    'id': 'gpt-4o',
                    'name': 'X',
                  },
                ],
              }),
          returnsNormally);
      final Map<String, dynamic> weird = mergeCatalogWithLive(
          _miniBuiltin(), <String, dynamic>{
        'models': <dynamic>[
          null,
          42,
          <String, dynamic>{
            'provider': 'openai',
            'id': 'gpt-4o',
            'name': 'X',
          },
        ],
      });
      final List<Map<String, dynamic>> wmodels =
          (weird['models'] as List).cast<Map<String, dynamic>>();
      expect(wmodels.firstWhere((Map<String, dynamic> m) => m['id'] == 'gpt-4o')['name'],
          'X');

      final Map<String, dynamic> emptyLive =
          mergeCatalogWithLive(_miniBuiltin(), <String, dynamic>{});
      expect(emptyLive['hasLive'], isFalse);
      expect((emptyLive['models'] as List).length, 2);

      final Map<String, dynamic> emptyBuiltin =
          mergeCatalogWithLive(<Map<String, dynamic>>[], null);
      expect(emptyBuiltin['models'], isEmpty);
      expect(emptyBuiltin['providers'], isEmpty);
      expect(emptyBuiltin['hasLive'], isFalse);
    });
  });
}
