import 'dart:convert';

import 'package:universal_io/io.dart' show Cookie;

import '../domain_policy.dart';
import '../file_storage.dart';
import '../serializable_cookie.dart';
import '../storage.dart';
import 'default.dart';

/// [PersistCookieJar] is a cookie manager which implements
/// the standard cookie policy declared in RFC.
/// [PersistCookieJar] persists the cookies in files, if the application exit,
/// the cookies always exist unless user explicitly called [delete].
class PersistCookieJar extends DefaultCookieJar {
  /// [persistSession] is whether persisting the cookies that without
  /// "expires" or "max-age" attribute.
  /// If the value is false, the session cookies will be discarded.
  /// Otherwise, the session cookies will be persisted.
  ///
  /// [ignoreExpires] will determine whether to save/load expired cookies.
  ///
  /// [storage] defaults to [FileStorage].
  PersistCookieJar({
    this.persistSession = true,
    bool ignoreExpires = false,
    Storage? storage,
    this.deleteHostCookiesWhenLoadFailed = true,
  })  : storage = storage ?? FileStorage(),
        super(ignoreExpires: ignoreExpires);

  /// Whether persisting cookies without "expires" or "max-age" attribute.
  final bool persistSession;
  final Storage storage;
  final bool deleteHostCookiesWhenLoadFailed;

  static const _indexKey = '.index';
  static const _domainsKey = '.domains';

  Set<String> _hostSet = {};

  bool _initialized = false;

  Future<void> forceInit() => _checkInitialized(force: true);

  Future<void> _checkInitialized({bool force = false}) async {
    if (!force && _initialized) {
      return;
    }
    await storage.init(persistSession, ignoreExpires);
    // Load domain cookies.
    String? str = await storage.read(_domainsKey);
    if (str != null && str.isNotEmpty) {
      try {
        final Map<String, dynamic> jsonData = json.decode(str);
        var modifiedOnLoad = false;
        domainCookies.clear();
        jsonData.forEach((rawDomain, cookiesDynamic) {
          final normalized = normalizeCookieDomain(rawDomain);
          if (normalized == null ||
              isBuiltInPublicSuffix(normalized) ||
              isIpAddress(normalized) ||
              cookiesDynamic is! Map) {
            modifiedOnLoad = true;
            return;
          }
          if (normalized != rawDomain) {
            modifiedOnLoad = true;
          }
          final targetPaths = domainCookies.putIfAbsent(
            normalized,
            () => <String, Map<String, SerializableCookie>>{},
          );
          cookiesDynamic.forEach((rawPath, mapDynamic) {
            if (rawPath is! String || mapDynamic is! Map) {
              modifiedOnLoad = true;
              return;
            }
            final path = rawPath.isEmpty ? '/' : rawPath;
            final targetCookies = targetPaths.putIfAbsent(
              path,
              () => <String, SerializableCookie>{},
            );
            mapDynamic.forEach((cookieName, cookieValue) {
              if (cookieName is! String || cookieValue is! String) {
                modifiedOnLoad = true;
                return;
              }
              try {
                final sc = SerializableCookie.fromJson(cookieValue);
                if (!hasValidCookiePrefixAttributes(
                  sc.cookie,
                  isDomainCookie: true,
                )) {
                  modifiedOnLoad = true;
                  return;
                }
                targetCookies[cookieName] = sc;
              } catch (_) {
                modifiedOnLoad = true;
              }
            });
            if (targetCookies.isEmpty) {
              targetPaths.remove(path);
            }
          });
          if (targetPaths.isEmpty) {
            domainCookies.remove(normalized);
          }
        });
        if (modifiedOnLoad) {
          await _writeDomains();
        }
      } catch (e) {
        await storage.delete(_domainsKey);
      }
    }
    str = await storage.read(_indexKey);
    if (str != null && str.isNotEmpty) {
      try {
        final list = json.decode(str);
        _hostSet = Set<String>.from(
          (list as List).map((e) => (e as String).toLowerCase()),
        );
      } catch (e) {
        await storage.delete(_indexKey);
      }
    } else {
      _hostSet = <String>{};
    }
    _initialized = true;
  }

  @override
  Future<List<Cookie>> loadForRequest(Uri uri) async {
    await _checkInitialized();
    await _load(uri);
    return super.loadForRequest(uri);
  }

  @override
  Future<void> saveFromResponse(Uri uri, List<Cookie> cookies) async {
    await _checkInitialized();
    if (cookies.isNotEmpty) {
      await _load(uri);
      await super.saveFromResponse(uri, cookies);
      if (cookies.every((Cookie e) => e.domain == null)) {
        await _save(uri);
      } else {
        await _save(uri, true);
      }
    }
  }

  Map<String, Map<String, SerializableCookie>> _filter(
    Map<String, Map<String, SerializableCookie>> domain,
  ) {
    final filtered = <String, Map<String, SerializableCookie>>{};
    domain.forEach((path, cookies) {
      final entries = Map.fromEntries(
        _filterPathEntries(cookies),
      );
      if (entries.isNotEmpty) {
        filtered[path] = entries;
      }
    });
    return filtered;
  }

  Iterable<MapEntry<String, SerializableCookie>> _filterPathEntries(
    Map<String, SerializableCookie> cookies,
  ) sync* {
    for (final entry in cookies.entries) {
      final cookie = entry.value;

      final isSession =
          cookie.cookie.expires == null && cookie.cookie.maxAge == null;
      if (isSession && !persistSession) {
        continue;
      }
      if (cookie.isExpired()) {
        continue;
      }

      yield entry;
    }
  }

  /// Delete cookies for specified [uri].
  /// This API will delete all cookies for the `uri.host`, it will ignored the `uri.path`.
  ///
  /// [withDomainSharedCookie] `true` will delete the domain-shared cookies.
  @override
  Future<void> delete(Uri uri, [bool withDomainSharedCookie = false]) async {
    await _checkInitialized();
    await super.delete(uri, withDomainSharedCookie);
    final host = uri.host.toLowerCase();
    if (_hostSet.remove(host)) {
      await storage.write(_indexKey, json.encode(_hostSet.toList()));
    }
    await storage.delete(host);
    if (withDomainSharedCookie) {
      await _writeDomains();
    }
  }

  /// Delete all cookies files in the [storage] and the memory.
  @override
  Future<void> deleteAll() async {
    await _checkInitialized();
    await super.deleteAll();
    final keys = _hostSet.toList(growable: true)
      ..addAll([_indexKey, _domainsKey]);
    await storage.deleteAll(keys);
    _hostSet.clear();
  }

  Future<void> _save(Uri uri, [bool withDomainSharedCookie = false]) async {
    final host = uri.host.toLowerCase();
    if (host.isNotEmpty) {
      final cookies = hostCookies[host];
      final filtered = cookies != null ? _filter(cookies) : null;
      if (filtered == null || filtered.isEmpty) {
        if (_hostSet.remove(host)) {
          await storage.write(_indexKey, json.encode(_hostSet.toList()));
        }
        await storage.delete(host);
      } else {
        if (_hostSet.add(host)) {
          await storage.write(_indexKey, json.encode(_hostSet.toList()));
        }
        await storage.write(host, json.encode(filtered));
      }
    }
    if (withDomainSharedCookie) {
      await _writeDomains();
    }
  }

  Future<void> _writeDomains() async {
    final filterDomainCookies =
        <String, Map<String, Map<String, SerializableCookie>>>{};
    domainCookies.forEach((key, value) {
      final filtered = _filter(value);
      if (filtered.isNotEmpty) {
        filterDomainCookies[key] = filtered;
      }
    });
    await storage.write(_domainsKey, json.encode(filterDomainCookies));
  }

  Future<void> _load(Uri uri) async {
    final host = uri.host.toLowerCase();
    if (host.isEmpty || !_hostSet.contains(host) || hostCookies[host] != null) {
      return;
    }
    final str = await storage.read(host);
    if (str == null || str.isEmpty) {
      return;
    }
    try {
      final cookies = json.decode(str).cast<String, Map<String, dynamic>>();
      final parsedPaths = <String, Map<String, SerializableCookie>>{};
      cookies.forEach((String path, Map<String, dynamic> map) {
        final parsedCookies = <String, SerializableCookie>{};
        map.forEach((String k, dynamic v) {
          final sc = SerializableCookie.fromJson(v);
          if (hasValidCookiePrefixAttributes(
            sc.cookie,
            isDomainCookie: false,
          )) {
            parsedCookies[k] = sc;
          }
        });
        if (parsedCookies.isNotEmpty) {
          parsedPaths[path] = parsedCookies;
        }
      });
      hostCookies[host] = parsedPaths;
    } catch (e) {
      if (deleteHostCookiesWhenLoadFailed) {
        await storage.delete(host);
      }
      rethrow;
    }
  }
}
