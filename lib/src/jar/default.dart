import 'dart:convert';

import 'package:meta/meta.dart';
import 'package:universal_io/io.dart' show Cookie;

import '../cookie_jar.dart';
import '../domain_policy.dart';
import '../serializable_cookie.dart';

/// [DefaultCookieJar] is a default cookie manager which implements the standard
/// cookie policy declared in RFC.
///
/// [DefaultCookieJar] saves the cookies in the memory, all cookies will be
/// cleared after the app exited.
///
/// In order to save cookies into storages, use [PersistCookieJar] instead.
class DefaultCookieJar implements CookieJar {
  DefaultCookieJar({
    this.ignoreExpires = false,
    this.maxCookiesPerDomain = 50,
    this.maxCookiesTotal = 3000,
    this.maxCookieSize = 4096,
    this.publicSuffixMatcher,
  }) {
    if (maxCookiesPerDomain != null && maxCookiesPerDomain! < 1) {
      throw ArgumentError.value(
        maxCookiesPerDomain,
        'maxCookiesPerDomain',
        'Must be >= 1 or null',
      );
    }
    if (maxCookiesTotal != null && maxCookiesTotal! < 1) {
      throw ArgumentError.value(
        maxCookiesTotal,
        'maxCookiesTotal',
        'Must be >= 1 or null',
      );
    }
    if (maxCookieSize != null && maxCookieSize! < 1) {
      throw ArgumentError.value(
        maxCookieSize,
        'maxCookieSize',
        'Must be >= 1 or null',
      );
    }
  }

  @override
  final bool ignoreExpires;

  /// Maximum cookies retained per domain or host (`null` disables the limit).
  final int? maxCookiesPerDomain;

  /// Maximum cookies retained across the entire jar (`null` disables the limit).
  final int? maxCookiesTotal;

  /// Maximum total UTF-8 byte length of cookie name, value, path, and domain
  /// (`null` disables the limit).
  final int? maxCookieSize;

  /// Optional predicate for matching multi-label public suffixes (for example
  /// using an external Public Suffix List package).
  ///
  /// Single-label top-level domains are always rejected automatically.
  final bool Function(String domain)? publicSuffixMatcher;

  int _accessSeq = 0;
  int _domainRevision = 0;

  @internal
  int get domainRevision => _domainRevision;

  /// An array to save cookies.
  ///
  /// [domains[0]] save the cookies with "domain" attribute.
  /// These cookie usually need to be shared among multiple domains.
  ///
  /// [domains[1]] save the cookies without "domain" attribute.
  /// These cookies are private for each host name.
  final List<
          Map<
              String, //domain or host
              Map<
                  String, //path
                  Map<
                      String, //cookie name
                      SerializableCookie //cookie
                      >>>> _cookies =
      <Map<String, Map<String, Map<String, SerializableCookie>>>>[
    <String, Map<String, Map<String, SerializableCookie>>>{},
    <String, Map<String, Map<String, SerializableCookie>>>{},
  ];

  Map<String, Map<String, Map<String, SerializableCookie>>> get domainCookies =>
      _cookies[0];

  Map<String, Map<String, Map<String, SerializableCookie>>> get hostCookies =>
      _cookies[1];

  /// If you set Path=/docs, these request paths match:
  ///     /docs
  ///     /docs/
  ///     /docs/Web/
  ///     /docs/Web/HTTP
  /// But these request paths don't:
  ///     /
  ///     /docsets
  ///     /fr/docs
  bool _isPathMatch(String urlPath, String cookiePath) {
    final urlPathLowerCase = urlPath.toLowerCase();
    final cookiePathLowerCase = cookiePath.toLowerCase();
    if ('/' == cookiePath || urlPathLowerCase == cookiePathLowerCase) {
      return true;
    }
    if (urlPathLowerCase.startsWith(cookiePathLowerCase)) {
      final temp = urlPathLowerCase.substring(
        cookiePathLowerCase.endsWith('/')
            ? cookiePathLowerCase.length - 1
            : cookiePathLowerCase.length,
      );
      return temp.startsWith('/');
    }
    return false;
  }

  /// If you set Domain=.mozilla.org, these request domains match:
  ///     mozilla.org
  ///     developer.mozilla.org
  /// But these request domains don't:
  ///     fakemozilla.org
  ///     mozilla.org.com
  bool _isDomainMatch(String urlDomain, String cookieDomain) {
    return isDomainMatch(urlDomain, cookieDomain);
  }

  @override
  Future<List<Cookie>> loadForRequest(Uri uri) async {
    final matched = <_MatchedCookie>[];
    final urlPath = uri.path;
    final hostname = uri.host.toLowerCase();
    if (hostname.isEmpty) {
      return <Cookie>[];
    }
    var order = 0;

    // Load cookies without "domain" attribute.
    for (final entry in hostCookies.entries) {
      if (entry.key.toLowerCase() == hostname) {
        final cookies = entry.value.cast<String, Map<String, dynamic>>();
        // Sort by best match (longer path first).
        final keys = cookies.keys.toList()
          ..sort((a, b) => b.length.compareTo(a.length));
        for (final path in keys) {
          if (_isPathMatch(urlPath, path)) {
            final values = cookies[path]!;
            for (final key in values.keys) {
              final SerializableCookie cookie = values[key];
              if (_check(uri.scheme, cookie)) {
                // Preserve cookies with the same name in different paths when requesting (as Chrome).
                matched.add(_MatchedCookie(path, true, order++, cookie));
              }
            }
          }
        }
      }
    }

    // Load cookies with "domain" attribute.
    domainCookies.forEach(
      (domain, cookies) {
        if (_isDomainMatch(hostname, domain)) {
          cookies.forEach(
            (path, values) {
              if (_isPathMatch(urlPath, path)) {
                values.forEach((key, v) {
                  if (_check(uri.scheme, v)) {
                    matched.add(_MatchedCookie(path, false, order++, v));
                  }
                });
              }
            },
          );
        }
      },
    );

    matched.sort((a, b) {
      final pathCmp = b.path.length.compareTo(a.path.length);
      if (pathCmp != 0) {
        return pathCmp;
      }
      final timeCmp =
          a.cookie.createTimeStamp.compareTo(b.cookie.createTimeStamp);
      if (timeCmp != 0) {
        return timeCmp;
      }
      if (a.isHostOnly != b.isHostOnly) {
        return a.isHostOnly ? -1 : 1;
      }
      return a.order.compareTo(b.order);
    });

    final nowSec = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toInt();
    return matched.map((e) {
      e.cookie.lastAccessTimeStamp = nowSec;
      e.cookie.accessOrder = ++_accessSeq;
      return e.cookie.cookie;
    }).toList();
  }

  @override
  Future<void> saveFromResponse(Uri uri, List<Cookie> cookies) async {
    final requestHost = uri.host.toLowerCase();
    if (requestHost.isEmpty) {
      return;
    }
    final secureRequest = isSecureScheme(uri.scheme);

    if (!ignoreExpires) {
      _purgeExpired();
    }

    var totalCookies = countTotalCookies();
    var needsGlobalEviction = false;

    for (final cookie in cookies) {
      if (cookie.secure && !secureRequest) {
        continue;
      }
      if (!hasValidCookiePrefixAttributes(
        cookie,
        isDomainCookie: false,
        requireSecureTransport: secureRequest,
      )) {
        continue;
      }

      final rawDomain = cookie.domain;
      final int index;
      final String domain;
      if (rawDomain == null || rawDomain.isEmpty) {
        // Save cookies without "domain" attribute as host-only.
        index = 1;
        domain = requestHost;
      } else {
        final normalized = normalizeCookieDomain(rawDomain);
        if (normalized == null) {
          continue;
        }
        if (isPublicSuffix(normalized)) {
          if (normalized == requestHost) {
            index = 1;
            domain = requestHost;
          } else {
            continue;
          }
        } else if (isIpAddress(requestHost) || isIpAddress(normalized)) {
          if (normalized == requestHost) {
            index = 1;
            domain = requestHost;
          } else {
            continue;
          }
        } else if (_isDomainMatch(requestHost, normalized)) {
          index = 0;
          domain = normalized;
        } else {
          continue;
        }
      }

      final rawPath = cookie.path;
      final String path;
      if (rawPath != null && rawPath.isNotEmpty && rawPath.startsWith('/')) {
        path = rawPath;
      } else {
        path = index == 0 ? '/' : _curDir(uri.path);
      }

      if (maxCookieSize != null) {
        final byteSize = utf8.encode(cookie.name).length +
            utf8.encode(cookie.value).length +
            utf8.encode(path).length +
            (rawDomain != null ? utf8.encode(rawDomain).length : 0);
        if (byteSize > maxCookieSize!) {
          continue;
        }
      }

      final mapDomain = _cookies[index][domain] ??
          <String, Map<String, SerializableCookie>>{};
      final map = mapDomain[path] ?? <String, SerializableCookie>{};
      final existing = map[cookie.name];
      if ((existing != null && existing.cookie.secure && !secureRequest) ||
          (!secureRequest &&
              _hasOverlappingSecureCookie(domain, path, cookie.name))) {
        continue;
      }

      final serializable = SerializableCookie(cookie)
        ..accessOrder = ++_accessSeq;

      if (_isExpired(serializable)) {
        final removed = map.remove(cookie.name);
        if (removed != null) {
          totalCookies--;
          _markMutated(index, domain);
        }
      } else {
        final isNewEntry = existing == null;
        if (isNewEntry) {
          final perDomainLimit = maxCookiesPerDomain;
          if (perDomainLimit != null &&
              _countCookiesInDomainMap(mapDomain) >= perDomainLimit &&
              !secureRequest &&
              !_hasNonSecureCandidateInDomain(mapDomain)) {
            continue;
          }
          final totalLimit = maxCookiesTotal;
          if (totalLimit != null &&
              totalCookies >= totalLimit &&
              !secureRequest &&
              !_hasNonSecureCandidateGlobal()) {
            continue;
          }
        }
        map[cookie.name] = serializable;
        _markMutated(index, domain);
        if (isNewEntry) {
          totalCookies++;
        }
      }

      if (map.isEmpty) {
        mapDomain.remove(path);
      } else {
        mapDomain[path] = map;
      }
      if (mapDomain.isEmpty) {
        _cookies[index].remove(domain);
      } else {
        _cookies[index][domain] = mapDomain;
      }

      final perDomainLimit = maxCookiesPerDomain;
      if (perDomainLimit != null &&
          mapDomain.isNotEmpty &&
          _countCookiesInDomainMap(mapDomain) > perDomainLimit) {
        while (_countCookiesInDomainMap(mapDomain) > perDomainLimit) {
          if (!_evictOldestInDomain(
            index,
            domain,
            allowEvictSecure: secureRequest,
          )) {
            break;
          }
          totalCookies--;
        }
      }

      final totalLimit = maxCookiesTotal;
      if (totalLimit != null && totalCookies > totalLimit) {
        needsGlobalEviction = true;
        // Bound temporary memory growth during very large single batches.
        if (totalCookies >= totalLimit + 256) {
          while (totalCookies > totalLimit) {
            if (!_evictOldestGlobal(allowEvictSecure: secureRequest)) {
              break;
            }
            totalCookies--;
          }
          needsGlobalEviction = false;
        }
      }
    }

    final totalLimit = maxCookiesTotal;
    if (needsGlobalEviction && totalLimit != null) {
      while (totalCookies > totalLimit) {
        if (!_evictOldestGlobal(allowEvictSecure: secureRequest)) {
          break;
        }
        totalCookies--;
      }
    }
  }

  /// Delete cookies for specified [uri].
  /// This API will delete all cookies for the `uri.host`, it will ignored the `uri.path`.
  ///
  /// [withDomainSharedCookie] `true` will delete the domain-shared cookies.
  @override
  Future<void> delete(Uri uri, [bool withDomainSharedCookie = false]) async {
    final host = uri.host.toLowerCase();
    hostCookies.remove(host);
    hostCookies.removeWhere((key, _) => key.toLowerCase() == host);
    if (withDomainSharedCookie) {
      final prevLen = domainCookies.length;
      domainCookies.removeWhere(
        (domain, _) => _isDomainMatch(host, domain),
      );
      if (domainCookies.length != prevLen) {
        _domainRevision++;
      }
    }
  }

  /// Delete all cookies stored in the memory.
  @override
  Future<void> deleteAll() async {
    if (domainCookies.isNotEmpty) {
      _domainRevision++;
    }
    domainCookies.clear();
    hostCookies.clear();
  }

  @protected
  bool isPublicSuffix(String domain) {
    if (isTopLevelDomain(domain)) {
      return true;
    }
    return publicSuffixMatcher?.call(domain) ?? false;
  }

  @protected
  bool isCookieExpired(SerializableCookie cookie) => _isExpired(cookie);

  @protected
  void onHostEvicted(String host) {}

  @protected
  int countTotalCookies() {
    var total = 0;
    for (final bucket in _cookies) {
      for (final domainMap in bucket.values) {
        total += _countCookiesInDomainMap(domainMap);
      }
    }
    return total;
  }

  @protected
  void enforceGlobalLimit() {
    final totalLimit = maxCookiesTotal;
    if (totalLimit == null) {
      return;
    }
    var total = countTotalCookies();
    while (total > totalLimit) {
      if (!_evictOldestGlobal(allowEvictSecure: true)) {
        break;
      }
      total--;
    }
  }

  void _markMutated(int index, String domain) {
    if (index == 0) {
      _domainRevision++;
    } else {
      onHostEvicted(domain);
    }
  }

  void _purgeExpired() {
    for (var index = 0; index < _cookies.length; index++) {
      final bucket = _cookies[index];
      final emptyDomains = <String>[];
      bucket.forEach((domain, paths) {
        final emptyPaths = <String>[];
        paths.forEach((path, cookies) {
          final expiredKeys = <String>[];
          cookies.forEach((name, sc) {
            if (_isExpired(sc)) {
              expiredKeys.add(name);
            }
          });
          if (expiredKeys.isNotEmpty) {
            for (final name in expiredKeys) {
              cookies.remove(name);
            }
            _markMutated(index, domain);
          }
          if (cookies.isEmpty) {
            emptyPaths.add(path);
          }
        });
        for (final path in emptyPaths) {
          paths.remove(path);
        }
        if (paths.isEmpty) {
          emptyDomains.add(domain);
        }
      });
      for (final domain in emptyDomains) {
        bucket.remove(domain);
      }
    }
  }

  int _countCookiesInDomainMap(
    Map<String, Map<String, SerializableCookie>> domainMap,
  ) {
    var count = 0;
    for (final cookies in domainMap.values) {
      count += cookies.length;
    }
    return count;
  }

  bool _hasNonSecureCandidateInDomain(
    Map<String, Map<String, SerializableCookie>> domainMap,
  ) {
    for (final cookies in domainMap.values) {
      for (final sc in cookies.values) {
        if (!sc.cookie.secure) {
          return true;
        }
      }
    }
    return false;
  }

  bool _hasNonSecureCandidateGlobal() {
    for (final bucket in _cookies) {
      for (final domainMap in bucket.values) {
        if (_hasNonSecureCandidateInDomain(domainMap)) {
          return true;
        }
      }
    }
    return false;
  }

  bool _evictOldestInDomain(
    int index,
    String domain, {
    required bool allowEvictSecure,
  }) {
    final domainMap = _cookies[index][domain];
    if (domainMap == null) {
      return false;
    }
    String? nonSecurePath;
    String? nonSecureName;
    SerializableCookie? nonSecureCookie;

    String? securePath;
    String? secureName;
    SerializableCookie? secureCookie;

    domainMap.forEach((path, cookies) {
      cookies.forEach((name, sc) {
        if (!sc.cookie.secure) {
          if (nonSecureCookie == null || _isOlderAccess(sc, nonSecureCookie!)) {
            nonSecureCookie = sc;
            nonSecurePath = path;
            nonSecureName = name;
          }
        } else if (allowEvictSecure) {
          if (secureCookie == null || _isOlderAccess(sc, secureCookie!)) {
            secureCookie = sc;
            securePath = path;
            secureName = name;
          }
        }
      });
    });

    if (nonSecurePath != null && nonSecureName != null) {
      _removeEntry(index, domain, nonSecurePath!, nonSecureName!);
      return true;
    }
    if (allowEvictSecure && securePath != null && secureName != null) {
      _removeEntry(index, domain, securePath!, secureName!);
      return true;
    }
    return false;
  }

  bool _evictOldestGlobal({required bool allowEvictSecure}) {
    int? nonSecureIndex;
    String? nonSecureDomain;
    String? nonSecurePath;
    String? nonSecureName;
    SerializableCookie? nonSecureCookie;

    int? secureIndex;
    String? secureDomain;
    String? securePath;
    String? secureName;
    SerializableCookie? secureCookie;

    for (var index = 0; index < _cookies.length; index++) {
      _cookies[index].forEach((domain, paths) {
        paths.forEach((path, cookies) {
          cookies.forEach((name, sc) {
            if (!sc.cookie.secure) {
              if (nonSecureCookie == null ||
                  _isOlderAccess(sc, nonSecureCookie!)) {
                nonSecureCookie = sc;
                nonSecureIndex = index;
                nonSecureDomain = domain;
                nonSecurePath = path;
                nonSecureName = name;
              }
            } else if (allowEvictSecure) {
              if (secureCookie == null || _isOlderAccess(sc, secureCookie!)) {
                secureCookie = sc;
                secureIndex = index;
                secureDomain = domain;
                securePath = path;
                secureName = name;
              }
            }
          });
        });
      });
    }

    if (nonSecureIndex != null &&
        nonSecureDomain != null &&
        nonSecurePath != null &&
        nonSecureName != null) {
      _removeEntry(
        nonSecureIndex!,
        nonSecureDomain!,
        nonSecurePath!,
        nonSecureName!,
      );
      return true;
    }
    if (allowEvictSecure &&
        secureIndex != null &&
        secureDomain != null &&
        securePath != null &&
        secureName != null) {
      _removeEntry(
        secureIndex!,
        secureDomain!,
        securePath!,
        secureName!,
      );
      return true;
    }
    return false;
  }

  bool _isOlderAccess(SerializableCookie a, SerializableCookie b) {
    final tsCmp = a.lastAccessTimeStamp.compareTo(b.lastAccessTimeStamp);
    if (tsCmp != 0) {
      return tsCmp < 0;
    }
    return a.accessOrder < b.accessOrder;
  }

  void _removeEntry(int index, String domain, String path, String name) {
    final domainMap = _cookies[index][domain];
    if (domainMap == null) {
      return;
    }
    final pathMap = domainMap[path];
    if (pathMap == null) {
      return;
    }
    final removed = pathMap.remove(name);
    if (removed != null) {
      _markMutated(index, domain);
    }
    if (pathMap.isEmpty) {
      domainMap.remove(path);
    }
    if (domainMap.isEmpty) {
      _cookies[index].remove(domain);
    }
  }

  bool _hasOverlappingSecureCookie(
    String targetDomain,
    String targetPath,
    String cookieName,
  ) {
    for (final entry in hostCookies.entries) {
      final host = entry.key.toLowerCase();
      if (_isDomainMatch(host, targetDomain) ||
          _isDomainMatch(targetDomain, host)) {
        if (_hasMatchingSecureCookieInPaths(
          entry.value,
          targetPath,
          cookieName,
        )) {
          return true;
        }
      }
    }
    for (final entry in domainCookies.entries) {
      final domain = entry.key.toLowerCase();
      if (_isDomainMatch(targetDomain, domain) ||
          _isDomainMatch(domain, targetDomain)) {
        if (_hasMatchingSecureCookieInPaths(
          entry.value,
          targetPath,
          cookieName,
        )) {
          return true;
        }
      }
    }
    return false;
  }

  bool _hasMatchingSecureCookieInPaths(
    Map<String, Map<String, SerializableCookie>> pathMap,
    String targetPath,
    String cookieName,
  ) {
    for (final pathEntry in pathMap.entries) {
      final existingPath = pathEntry.key;
      if (_isPathMatch(existingPath, targetPath) ||
          _isPathMatch(targetPath, existingPath)) {
        final sc = pathEntry.value[cookieName];
        if (sc != null && sc.cookie.secure && !_isExpired(sc)) {
          return true;
        }
      }
    }
    return false;
  }

  bool _isExpired(SerializableCookie cookie) {
    return ignoreExpires ? false : cookie.isExpired();
  }

  bool _check(String scheme, SerializableCookie cookie) {
    if (_isExpired(cookie)) {
      return false;
    }
    return !cookie.cookie.secure || isSecureScheme(scheme);
  }

  String _curDir(String path) {
    if (path.isEmpty || !path.startsWith('/')) {
      return '/';
    }
    final lastSlash = path.lastIndexOf('/');
    if (lastSlash <= 0) {
      return '/';
    }
    return path.substring(0, lastSlash);
  }
}

class _MatchedCookie {
  _MatchedCookie(this.path, this.isHostOnly, this.order, this.cookie);

  final String path;
  final bool isHostOnly;
  final int order;
  final SerializableCookie cookie;
}
