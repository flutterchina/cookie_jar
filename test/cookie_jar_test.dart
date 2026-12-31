@TestOn('vm')
library cookie_jar_test;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:test/test.dart';

void main() async {
  final cookies = <Cookie>[
    Cookie('name', 'wendux'),
    Cookie('location', 'china'),
  ];
  final cookiesExpired = <Cookie>[
    Cookie('name', 'wendux'),
    Cookie('location', 'china'),
  ];
  cookiesExpired[0].maxAge = 1;
  cookiesExpired[1].expires = DateTime.now().add(const Duration(hours: 1));

  final dir = Directory('./cookies');
  await dir.create();

  group('read and save', () {
    test('DefaultCookieJar', () async {
      final cj = CookieJar();
      String domain = 'https://aa.com';
      await cj.saveFromResponse(Uri.parse('$domain/a'), cookies);
      List<Cookie> results = await cj.loadForRequest(Uri.parse('$domain/a'));
      expect(results.length, 2);
      results = await cj.loadForRequest(Uri.parse('$domain/a/b'));
      expect(results.length, 2);
      results = await cj.loadForRequest(Uri.parse('$domain/'));
      expect(results.length, 2);
      results = await cj.loadForRequest(Uri.parse(domain));
      expect(results.length, 2);

      domain = 'https://bb.com';
      await cj.saveFromResponse(Uri.parse('$domain/a/b'), cookies);
      results = await cj.loadForRequest(Uri.parse('$domain/a'));
      expect(results.length, 2);
      results = await cj.loadForRequest(Uri.parse('$domain/a/'));
      expect(results.length, 2);
      results = await cj.loadForRequest(Uri.parse('$domain/a/b'));
      expect(results.length, 2);
      results = await cj.loadForRequest(Uri.parse('$domain/a/b/c'));
      expect(results.length, 2);
      results = await cj.loadForRequest(Uri.parse('$domain/c'));
      expect(results.length, 0);

      //same key exists in different path
      domain = 'https://cc.com';
      await cj.saveFromResponse(Uri.parse(domain), [Cookie('a', '1')]);
      await cj.saveFromResponse(Uri.parse('$domain/a/b'), [Cookie('a', '2')]);
      results = await cj.loadForRequest(Uri.parse(domain));
      expect(results.length, 1);
      expect(results.first.value, '1');
      results = await cj.loadForRequest(Uri.parse('$domain/a/b'));
      expect(results.length, 2);
      expect(results.first.value, '2');
      expect(results.last.value, '1');
      results = await cj.loadForRequest(Uri.parse('$domain/a/b/c'));
      expect(results.length, 2);
      expect(results.first.value, '2');
      expect(results.last.value, '1');

      domain = 'https://dd.com';
      await cj.saveFromResponse(Uri.parse(domain), cookiesExpired);
      results = await cj.loadForRequest(Uri.parse(domain));
      expect(results.length, 2);
      await Future<void>.delayed(const Duration(seconds: 2), () async {
        results = await cj.loadForRequest(Uri.parse(domain));
        expect(results.length, 1);
      });
    });
    test('PersistCookieJar', () async {
      final domain = 'https://aa.com';
      // write
      final pcj = PersistCookieJar(storage: FileStorage('./test/cookies'));
      await pcj.saveFromResponse(Uri.parse('$domain/a'), cookies);

      // read
      final cj = PersistCookieJar(storage: FileStorage('./test/cookies'));
      List<Cookie> results = await cj.loadForRequest(Uri.parse('$domain/a'));
      expect(results.length, 2);
      results = await cj.loadForRequest(Uri.parse('$domain/a/b'));
      expect(results.length, 2);
      results = await cj.loadForRequest(Uri.parse('$domain/'));
      expect(results.length, 2);
      results = await cj.loadForRequest(Uri.parse(domain));
      expect(results.length, 2);
    });
    test('SharedCookie', () async {
      final cj = CookieJar();
      final cookies = <Cookie>[
        Cookie('name', 'wendux')..domain = '.facebook.com',
        Cookie('location', 'china')..domain = 'qq.com',
      ];
      await cj.saveFromResponse(
        Uri.parse('https://www.facebook.com/tt'),
        cookies,
      );
      final results =
          await cj.loadForRequest(Uri.parse('https://tt.facebook.com/xxx'));
      expect(results.length, 1);
      expect(results.first.name, 'name');
      expect(await cj.loadForRequest(Uri.parse('https://qq.com/')), isEmpty);
    });

    // test('SharedPathCookie', () async {
    //   final cj = CookieJar();
    //   final cookies = <Cookie>[
    //     Cookie('JSESSIONID', 'wendux')..path = '/docs',
    //   ];
    //   await cj.saveFromResponse(Uri.parse('http://www.mozilla.org/'), cookies);
    //
    //   final results1 =
    //       await cj.loadForRequest(Uri.parse('http://www.mozilla.org/docs'));
    //   expect(results1.length, 1);
    //
    //   final results2 =
    //       await cj.loadForRequest(Uri.parse('http://www.mozilla.org/docs/'));
    //   expect(results2.length, 1);
    //
    //   final results3 =
    //       await cj.loadForRequest(Uri.parse('http://www.mozilla.org/docs/Web'));
    //   expect(results3.length, 1);
    //
    //   final results4 = await cj
    //       .loadForRequest(Uri.parse('http://www.mozilla.org/docs/Web/HTTP'));
    //   expect(results4.length, 1);
    //
    //   final results5 =
    //       await cj.loadForRequest(Uri.parse('http://www.mozilla.org/docsets'));
    //   expect(results5.length, 0);
    //
    //   final results6 =
    //       await cj.loadForRequest(Uri.parse('http://www.mozilla.org/fr/docs'));
    //   expect(results6.length, 0);
    // });

    test('SharedDomainCookie', () async {
      final cj = CookieJar();
      final cookies = <Cookie>[
        Cookie('JSESSIONID', 'wendux')..domain = '.mozilla.org',
      ];
      await cj.saveFromResponse(Uri.parse('https://www.mozilla.org/'), cookies);

      final results1 =
          await cj.loadForRequest(Uri.parse('https://mozilla.org/'));
      expect(results1.length, 1);

      final results2 =
          await cj.loadForRequest(Uri.parse('https://developer.mozilla.org/'));
      expect(results2.length, 1);

      final results3 =
          await cj.loadForRequest(Uri.parse('https://fakemozilla.org/'));
      expect(results3.length, 0);

      final results4 =
          await cj.loadForRequest(Uri.parse('https://mozilla.org.com/'));
      expect(results4.length, 0);
    });

    test('DeleteDomainSharedCookie', () async {
      final cj = CookieJar();
      final cookies = <Cookie>[
        Cookie('JSESSIONID', 'wendux')..domain = '.mozilla.org',
      ];
      await cj.saveFromResponse(Uri.parse('https://www.mozilla.org/'), cookies);

      await cj.delete(Uri.parse('https://www.fakemozilla.org/'), true);
      final results1 =
          await cj.loadForRequest(Uri.parse('https://www.mozilla.org/'));
      expect(results1.length, 1);

      await cj.delete(Uri.parse('https://developer.mozilla.org/'), true);
      final results2 =
          await cj.loadForRequest(Uri.parse('https://www.mozilla.org/'));
      expect(results2.length, 0);
    });

    test('SharedCookiePersist', () async {
      final cj = PersistCookieJar(storage: FileStorage('./test/cookies'));
      await cj.deleteAll();
      final cookies = <Cookie>[
        Cookie('name', 'wendux')..domain = '.facebook.com',
        Cookie('location', 'china')..domain = 'qq.com',
      ];
      await cj.saveFromResponse(
        Uri.parse('https://www.facebook.com/tt'),
        cookies,
      );
      List<Cookie> results =
          await cj.loadForRequest(Uri.parse('https://tt.facebook.com/xxx'));
      expect(results.length, 1);
      await cj.delete(Uri.parse('https://www.facebook.com/'));
      results =
          await cj.loadForRequest(Uri.parse('https://tt.facebook.com/xxx'));
      expect(results.length, 1);
      expect(await cj.loadForRequest(Uri.parse('https://qq.com/')), isEmpty);
    });

    test('PersistCookieIgnoreExpires', () async {
      PersistCookieJar cj = PersistCookieJar(
        ignoreExpires: true,
        storage: FileStorage('./test/cookies'),
      );
      final uri = Uri.parse('https://xxx.com/');
      await cj.delete(uri);

      List<Cookie> results;
      final cookie = Cookie('test', 'hh')
        ..expires = DateTime.parse('1970-02-27 13:27:00');
      await cj.saveFromResponse(uri, <Cookie>[
        cookie,
      ]);
      results = await cj.loadForRequest(uri);
      expect(results.length, 1);
      cj = PersistCookieJar(
        ignoreExpires: false,
        storage: FileStorage('./test/cookies'),
      );
      results = await cj.loadForRequest(uri);
      expect(results.length, 0);
    });

    test('encryption', () async {
      final storage = FileStorage('./test/cookies/encryption')
        ..readPreHandler = (Uint8List list) {
          return utf8.decode(list.map<int>((e) => e ^ 2).toList());
        }
        ..writePreHandler = (String value) {
          return utf8.encode(value).map<int>((e) => e ^ 2).toList();
        };

      PersistCookieJar cj = PersistCookieJar(
        ignoreExpires: true,
        storage: storage,
      );

      final uri = Uri.parse('https://xxx.xxx.com/');
      await cj.delete(uri);
      List<Cookie> results;
      final cookie = Cookie('test', 'hh')
        ..expires = DateTime.parse('1970-02-27 13:27:00');
      await cj.saveFromResponse(uri, <Cookie>[
        cookie,
      ]);

      results = await cj.loadForRequest(uri);
      expect(results.length, 1);
      expect(results[0].value, 'hh');

      cj = PersistCookieJar(
        ignoreExpires: false,
        storage: storage,
      );

      results = await cj.loadForRequest(uri);
      expect(results.length, 0);
    });
  });

  test('DefaultCookieJar stores cookies isolated', () async {
    final uri = Uri.parse('https://www.baidu.com/xx');

    final cj = DefaultCookieJar();
    await cj.saveFromResponse(uri, cookies);
    final results = await cj.loadForRequest(uri);
    expect(results, isNotEmpty);

    final otherCj = DefaultCookieJar();
    final otherResults = await otherCj.loadForRequest(uri);
    expect(otherResults, isEmpty);
  });

  group('Test session cookies persistance', () {
    test('PersistCookieJar persists session cookies by default', () async {
      final uri = Uri.parse('https://session-default-test.com/');

      // Create session cookies (no expires or maxAge)
      final sessionCookies = <Cookie>[
        Cookie('session_cookie', 'session_value'),
        Cookie('another_session', 'another_value'),
      ];

      // Create non-session cookies (with expires)
      final persistentCookies = <Cookie>[
        Cookie('persistent_cookie', 'persistent_value')
          ..expires = DateTime.now().add(const Duration(days: 1)),
      ];

      // Mix of session and persistent cookies
      final mixedCookies = <Cookie>[
        ...sessionCookies,
        ...persistentCookies,
      ];

      // Test with default persistSession (should be true)
      PersistCookieJar cj = PersistCookieJar(
        storage: FileStorage('./test/cookies/session_default_test'),
      );

      await cj.delete(uri);
      await cj.saveFromResponse(uri, mixedCookies);

      // Create a new instance to verify persistence
      cj = PersistCookieJar(
        storage: FileStorage('./test/cookies/session_default_test'),
      );

      final results = await cj.loadForRequest(uri);

      // All cookies (session and persistent) should be loaded
      expect(results.length, 3);

      // Verify all cookies are present
      expect(results.any((c) => c.name == 'session_cookie'), true);
      expect(results.any((c) => c.name == 'another_session'), true);
      expect(results.any((c) => c.name == 'persistent_cookie'), true);

      // Verify values
      final sessionCookie =
          results.firstWhere((c) => c.name == 'session_cookie');
      expect(sessionCookie.value, 'session_value');

      final anotherSession =
          results.firstWhere((c) => c.name == 'another_session');
      expect(anotherSession.value, 'another_value');

      final persistentCookie =
          results.firstWhere((c) => c.name == 'persistent_cookie');
      expect(persistentCookie.value, 'persistent_value');
    });

    test(
        'PersistCookieJar does not persist session cookies when `persistSession` is false',
        () async {
      final uri = Uri.parse('https://session-test.com/');

      // Create session cookies (no expires or maxAge)
      final sessionCookies = <Cookie>[
        Cookie('session_cookie', 'session_value'),
        Cookie('another_session', 'another_value'),
      ];

      // Create non-session cookies (with expires)
      final persistentCookies = <Cookie>[
        Cookie('persistent_cookie', 'persistent_value')
          ..expires = DateTime.now().add(const Duration(days: 1)),
      ];

      // Mix of session and persistent cookies
      final mixedCookies = <Cookie>[
        ...sessionCookies,
        ...persistentCookies,
      ];

      // Test with persistSession = false
      PersistCookieJar cj = PersistCookieJar(
        persistSession: false,
        storage: FileStorage('./test/cookies/session_test'),
      );

      await cj.delete(uri);
      await cj.saveFromResponse(uri, mixedCookies);

      // Create a new instance to verify persistence
      cj = PersistCookieJar(
        persistSession: false,
        storage: FileStorage('./test/cookies/session_test'),
      );

      final results = await cj.loadForRequest(uri);

      // Only persistent cookies should be loaded
      expect(results.length, 1);
      expect(results[0].name, 'persistent_cookie');
      expect(results[0].value, 'persistent_value');

      // Verify session cookies are not present
      expect(results.any((c) => c.name == 'session_cookie'), false);
      expect(results.any((c) => c.name == 'another_session'), false);
    });
  });

  group('Cross-domain and domain validation', () {
    test('rejects arbitrary cross-domain Set-Cookie Domain attribute',
        () async {
      final cj = CookieJar();
      await cj.saveFromResponse(
        Uri.parse('https://evil.com/login'),
        [
          Cookie('sid', 'attacker')..domain = 'victim.com',
          Cookie('sid2', 'attacker2')..domain = '.victim.com',
          Cookie('sid3', 'attacker3')..domain = 'sub.victim.com',
          Cookie('sid4', 'attacker4')..domain = 'evil.com.cn',
        ],
      );
      expect(
        await cj.loadForRequest(Uri.parse('https://victim.com/')),
        isEmpty,
      );
      expect(
        await cj.loadForRequest(Uri.parse('https://sub.victim.com/')),
        isEmpty,
      );
      expect(
        await cj.loadForRequest(Uri.parse('https://evil.com.cn/')),
        isEmpty,
      );
      expect(await cj.loadForRequest(Uri.parse('https://evil.com/')), isEmpty);
    });

    test('PersistCookieJar rejects cross-domain cookies', () async {
      final storage = FileStorage('./test/cookies/cross_domain_persist');
      final cj = PersistCookieJar(storage: storage);
      await cj.deleteAll();
      await cj.saveFromResponse(
        Uri.parse('https://evil.com/'),
        [Cookie('sid', 'attacker')..domain = 'victim.com'],
      );

      final reloaded = PersistCookieJar(storage: storage);
      expect(
        await reloaded.loadForRequest(Uri.parse('https://victim.com/')),
        isEmpty,
      );
    });

    test(
        'PersistCookieJar discards legacy public-suffix and invalid domains on load',
        () async {
      final storage = FileStorage('./test/cookies/legacy_psl_cleanup');
      await storage.init(true, false);
      await storage.write(
        '.domains',
        json.encode({
          'com': {
            '/': {'bad': 'bad=1; Domain=.com; Path=/;_crt=1700000000'},
          },
          'co.uk': {
            '/': {'bad2': 'bad2=1; Domain=.co.uk; Path=/;_crt=1700000000'},
          },
          '..evil.com': {
            '/': {'bad3': 'bad3=1; Domain=..evil.com; Path=/;_crt=1700000000'},
          },
          '1.1': {
            '/': {'bad4': 'bad4=1; Domain=1.1; Path=/;_crt=1700000000'},
          },
          'example.com': {
            '/': {'ok': 'ok=1; Domain=.example.com; Path=/;_crt=4000000000'},
          },
        }),
      );

      final cj = PersistCookieJar(storage: storage);
      expect(
        await cj.loadForRequest(Uri.parse('https://victim.com/')),
        isEmpty,
      );
      expect(
        await cj.loadForRequest(Uri.parse('https://victim.co.uk/')),
        isEmpty,
      );
      expect(await cj.loadForRequest(Uri.parse('https://evil.com/')), isEmpty);
      expect(
        await cj.loadForRequest(Uri.parse('http://192.168.1.1/')),
        isEmpty,
      );
      final valid =
          await cj.loadForRequest(Uri.parse('https://sub.example.com/'));
      expect(valid.map((c) => c.name), ['ok']);
    });

    test('rejects public suffixes and TLDs across origins', () async {
      final cj = CookieJar();
      await cj.saveFromResponse(
        Uri.parse('https://attacker.com/'),
        [
          Cookie('c1', '1')..domain = 'com',
          Cookie('c2', '2')..domain = '.com',
        ],
      );
      await cj.saveFromResponse(
        Uri.parse('https://evil.co.uk/'),
        [Cookie('c3', '3')..domain = 'co.uk'],
      );
      await cj.saveFromResponse(
        Uri.parse('https://evil.com.cn/'),
        [Cookie('c4', '4')..domain = '.com.cn'],
      );
      await cj.saveFromResponse(
        Uri.parse('https://evil.github.io/'),
        [Cookie('c5', '5')..domain = 'github.io'],
      );
      await cj.saveFromResponse(
        Uri.parse('https://app.us-east-1.compute.amazonaws.com/'),
        [Cookie('c6', '6')..domain = 'us-east-1.compute.amazonaws.com'],
      );
      await cj.saveFromResponse(
        Uri.parse('https://school.district.k12.ca.us/'),
        [Cookie('c7', '7')..domain = 'district.k12.ca.us'],
      );

      expect(
        await cj.loadForRequest(Uri.parse('https://victim.com/')),
        isEmpty,
      );
      expect(
        await cj.loadForRequest(Uri.parse('https://victim.co.uk/')),
        isEmpty,
      );
      expect(
        await cj.loadForRequest(Uri.parse('https://victim.com.cn/')),
        isEmpty,
      );
      expect(
        await cj.loadForRequest(Uri.parse('https://victim.github.io/')),
        isEmpty,
      );
      expect(
        await cj.loadForRequest(
          Uri.parse('https://other.us-east-1.compute.amazonaws.com/'),
        ),
        isEmpty,
      );
      expect(
        await cj.loadForRequest(
          Uri.parse('https://other.district.k12.ca.us/'),
        ),
        isEmpty,
      );
    });

    test('downgrades exact-match public suffix or IP Domain to host-only',
        () async {
      final cj = CookieJar();
      await cj.saveFromResponse(
        Uri.parse('http://localhost/'),
        [Cookie('local', '1')..domain = 'localhost'],
      );
      await cj.saveFromResponse(
        Uri.parse('https://github.io/'),
        [Cookie('gh', '2')..domain = 'github.io'],
      );
      await cj.saveFromResponse(
        Uri.parse('http://127.0.0.1/'),
        [Cookie('ip', '3')..domain = '127.0.0.1'],
      );
      await cj.saveFromResponse(
        Uri.parse('http://sub.localhost/'),
        [Cookie('bad_local', '4')..domain = 'localhost'],
      );

      expect(
        await cj.loadForRequest(Uri.parse('http://localhost/')),
        hasLength(1),
      );
      expect(
        await cj.loadForRequest(Uri.parse('http://sub.localhost/')),
        isEmpty,
      );
      expect(
        await cj.loadForRequest(Uri.parse('https://github.io/')),
        hasLength(1),
      );
      expect(
        await cj.loadForRequest(Uri.parse('https://evil.github.io/')),
        isEmpty,
      );
      expect(
        await cj.loadForRequest(Uri.parse('http://127.0.0.1/')),
        hasLength(1),
      );
    });

    test('rejects IP suffix matching and IPv6 zone ID confusion', () async {
      final cj = CookieJar();
      await cj.saveFromResponse(
        Uri.parse('http://192.168.1.1/'),
        [Cookie('ip1', '1')..domain = '1.1'],
      );
      await cj.saveFromResponse(
        Uri.parse('http://10.127.0.0.1/'),
        [Cookie('ip2', '2')..domain = '127.0.0.1'],
      );
      await cj.saveFromResponse(
        Uri.parse('http://[::1%25eth0]/'),
        [Cookie('ip6', '3')..domain = 'eth0'],
      );

      expect(await cj.loadForRequest(Uri.parse('http://1.1/')), isEmpty);
      expect(await cj.loadForRequest(Uri.parse('http://127.0.0.1/')), isEmpty);
      expect(await cj.loadForRequest(Uri.parse('http://eth0/')), isEmpty);
    });

    test('normalizes case and rejects malformed Domain attributes', () async {
      final cj = CookieJar();
      await cj.saveFromResponse(
        Uri.parse('https://app.Example.COM/'),
        [
          Cookie('valid', '1')..domain = '.Example.COM',
          Cookie('host_empty', '2')..domain = '',
          Cookie('dot', '3')..domain = '.',
          Cookie('double_dot', '4')..domain = '..example.com',
          Cookie('trailing_dot', '5')..domain = 'example.com.',
          Cookie('with_port', '6')..domain = 'example.com:8080',
          Cookie('with_slash', '7')..domain = 'example.com/path',
        ],
      );

      final subResults =
          await cj.loadForRequest(Uri.parse('https://SUB.EXAMPLE.COM/'));
      expect(subResults.map((c) => c.name), ['valid']);

      final appResults =
          await cj.loadForRequest(Uri.parse('https://app.example.com/'));
      expect(
        appResults.map((c) => c.name),
        unorderedEquals(['valid', 'host_empty']),
      );

      expect(
        await cj.loadForRequest(Uri.parse('https://example.com./')),
        isEmpty,
      );
    });
  });

  group('Secure cookies and transport enforcement', () {
    test('are only sent over https and wss', () async {
      final cj = CookieJar();
      await cj.saveFromResponse(Uri.parse('https://secure.com/'), [
        Cookie('secure', '1')..secure = true,
        Cookie('plain', '2'),
      ]);

      List<Cookie> results =
          await cj.loadForRequest(Uri.parse('https://secure.com/'));
      expect(results.map((c) => c.name), unorderedEquals(['secure', 'plain']));

      results = await cj.loadForRequest(Uri.parse('wss://secure.com/'));
      expect(results.map((c) => c.name), unorderedEquals(['secure', 'plain']));

      results = await cj.loadForRequest(Uri.parse('http://secure.com/'));
      expect(results.map((c) => c.name), ['plain']);

      results = await cj.loadForRequest(Uri.parse('ws://secure.com/'));
      expect(results.map((c) => c.name), ['plain']);
    });

    test('are not sent over https once expired', () async {
      final cj = CookieJar();
      final uri = Uri.parse('https://secure-expired.com/');
      await cj.saveFromResponse(uri, [
        Cookie('secure', '1')
          ..secure = true
          ..maxAge = 1,
      ]);
      expect(await cj.loadForRequest(uri), hasLength(1));

      await Future<void>.delayed(const Duration(seconds: 2));
      expect(await cj.loadForRequest(uri), isEmpty);
    });

    test('are not loaded by PersistCookieJar once expired', () async {
      final storage = FileStorage('./test/cookies/secure_expired_test');
      final uri = Uri.parse('https://secure-persist.com/');
      PersistCookieJar cj = PersistCookieJar(storage: storage);
      await cj.delete(uri);
      await cj.saveFromResponse(uri, [
        Cookie('secure', '1')
          ..secure = true
          ..maxAge = 1,
      ]);

      await Future<void>.delayed(const Duration(seconds: 2));
      cj = PersistCookieJar(storage: storage);
      expect(await cj.loadForRequest(uri), isEmpty);
    });

    test('are only sent over https when ignoring expires', () async {
      final cj = DefaultCookieJar(ignoreExpires: true);
      final expires = DateTime.parse('1970-02-27 13:27:00');
      await cj.saveFromResponse(Uri.parse('https://secure-ignore.com/'), [
        Cookie('secure', '1')
          ..secure = true
          ..expires = expires,
        Cookie('plain', '2')..expires = expires,
      ]);

      List<Cookie> results =
          await cj.loadForRequest(Uri.parse('https://secure-ignore.com/'));
      expect(results.map((c) => c.name), unorderedEquals(['secure', 'plain']));

      results = await cj.loadForRequest(Uri.parse('http://secure-ignore.com/'));
      expect(results.map((c) => c.name), ['plain']);
    });

    test('rejects Secure cookies from insecure origins and blocks overwrite',
        () async {
      final cj = CookieJar();
      await cj.saveFromResponse(Uri.parse('http://example.com/'), [
        Cookie('from_http', 'bad')..secure = true,
      ]);
      expect(
        await cj.loadForRequest(Uri.parse('https://example.com/')),
        isEmpty,
      );

      await cj.saveFromResponse(Uri.parse('https://example.com/'), [
        Cookie('sid', 'good')
          ..secure = true
          ..domain = 'example.com'
          ..path = '/',
        Cookie('host_sid', 'good_host')
          ..secure = true
          ..path = '/',
      ]);

      // Insecure origin must not overwrite or expire Secure cookies.
      await cj.saveFromResponse(Uri.parse('http://example.com/'), [
        Cookie('sid', 'evil')
          ..domain = 'example.com'
          ..path = '/',
        Cookie('host_sid', 'evil_host')
          ..path = '/'
          ..maxAge = 0,
      ]);

      final results =
          await cj.loadForRequest(Uri.parse('https://example.com/'));
      expect(
        results.firstWhere((c) => c.name == 'sid').value,
        'good',
      );
      expect(
        results.firstWhere((c) => c.name == 'host_sid').value,
        'good_host',
      );

      // Secure origin CAN update its own Secure cookie.
      await cj.saveFromResponse(Uri.parse('https://example.com/'), [
        Cookie('host_sid', 'rotated')
          ..secure = true
          ..path = '/',
      ]);
      final updated =
          await cj.loadForRequest(Uri.parse('https://example.com/'));
      expect(
        updated.firstWhere((c) => c.name == 'host_sid').value,
        'rotated',
      );
    });
  });

  group('Cookie prefixes', () {
    test('enforces __Secure- and __Host- requirements case-insensitively',
        () async {
      final cj = CookieJar();
      // Insecure transport or missing Secure flag must be rejected.
      await cj.saveFromResponse(Uri.parse('http://example.com/'), [
        Cookie('__Secure-s', '1')..secure = true,
        Cookie('__Host-h', '2')
          ..secure = true
          ..path = '/',
      ]);
      await cj.saveFromResponse(Uri.parse('https://example.com/'), [
        Cookie('__secure-no_flag', '1'),
        Cookie('__HOST-with_domain', '2')
          ..secure = true
          ..domain = 'example.com'
          ..path = '/',
        Cookie('__Host-bad_path', '3')
          ..secure = true
          ..path = '/app',
        Cookie('__Host-no_path', '4')..secure = true,
        Cookie('__Secure-ok', '5')..secure = true,
        Cookie('__Host-ok', '6')
          ..secure = true
          ..path = '/',
      ]);

      final results =
          await cj.loadForRequest(Uri.parse('https://example.com/app'));
      expect(
        results.map((c) => c.name),
        unorderedEquals(['__Secure-ok', '__Host-ok']),
      );
    });
  });

  group('Default path and ordering', () {
    test('normalizes single-segment default path to / and sorts by path length',
        () async {
      final cj = CookieJar();
      await cj.saveFromResponse(
        Uri.parse('https://path.example.com/login'),
        [Cookie('a', '1')],
      );
      await cj.saveFromResponse(
        Uri.parse('https://path.example.com/'),
        [Cookie('a', '2')..path = '/'],
      );

      final rootCookies =
          await cj.loadForRequest(Uri.parse('https://path.example.com/other'));
      expect(rootCookies, hasLength(1));
      expect(rootCookies.first.value, '2');

      await cj.saveFromResponse(
        Uri.parse('https://sub.path.example.com/'),
        [
          Cookie('d', 'root')
            ..domain = 'path.example.com'
            ..path = '/',
          Cookie('d', 'deep')
            ..domain = 'path.example.com'
            ..path = '/a/b',
        ],
      );
      final ordered = await cj
          .loadForRequest(Uri.parse('https://sub.path.example.com/a/b/c'));
      final dValues =
          ordered.where((c) => c.name == 'd').map((c) => c.value).toList();
      expect(dValues, ['deep', 'root']);
    });
  });

  group('FileStorage', () {
    test('Parsed directory correctly', () async {
      final s1 = FileStorage.test('./test/cookies');
      final s2 = FileStorage.test('./test/cookies/');
      final s3 = FileStorage.test('/test/cookies');
      final s4 = FileStorage.test('/test/cookies/');
      final s5 = FileStorage.test('C:\\.cookies');
      await Future.wait([
        s1.init(true, false),
        s2.init(true, false),
        s3.init(true, false),
        s4.init(true, false),
        s5.init(true, false),
      ]);
      expect(s1.currentDirectory, './test/cookies/ie0_ps1/');
      expect(s2.currentDirectory, './test/cookies/ie0_ps1/');
      expect(s3.currentDirectory, '/test/cookies/ie0_ps1/');
      expect(s4.currentDirectory, '/test/cookies/ie0_ps1/');
      expect(s5.currentDirectory, 'C:/.cookies/ie0_ps1/');
    });
  });
}
