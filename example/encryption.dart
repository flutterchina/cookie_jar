import 'dart:convert';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';

/// Demonstrates how to wire custom byte-level encoding hooks into [FileStorage].
///
/// WARNING: The XOR transformation below (`e ^ 2`) is an **insecure toy
/// placeholder** solely to keep this standalone example free of extra crypto
/// dependencies. Do NOT use XOR in production.
///
/// In production applications, use authenticated encryption (such as AES-GCM or
/// ChaCha20-Poly1305 via `package:cryptography` or `package:encrypt`) with a key
/// stored in platform secure storage (such as `flutter_secure_storage`), or
/// implement a custom [Storage] backed by encrypted storage directly.
void main() async {
  final storage = FileStorage('./example/.cookies/encryption')
    ..readPreHandler = (Uint8List bytes) {
      // Replace with authenticated decryption (e.g., AES-GCM) in production.
      return utf8.decode(bytes.map<int>((e) => e ^ 2).toList());
    }
    ..writePreHandler = (String value) {
      // Replace with authenticated encryption (e.g., AES-GCM) in production.
      return utf8.encode(value).map<int>((e) => e ^ 2).toList();
    };

  final cj = PersistCookieJar(ignoreExpires: true, storage: storage);

  final uri = Uri.parse('https://xxx.xxx.com/');
  await cj.delete(uri);
  List<Cookie> results;
  final cookie = Cookie('test', 'hh')
    ..expires = DateTime.parse('1970-02-27 13:27:00');
  await cj.saveFromResponse(uri, <Cookie>[
    cookie,
  ]);

  results = await cj.loadForRequest(uri);
  assert(results.length == 1);
  assert(results[0].value == 'hh');
}
