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
  DefaultCookieJar({this.ignoreExpires = false});

  @override
  final bool ignoreExpires;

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

    return matched.map((e) => e.cookie.cookie).toList();
  }

  @override
  Future<void> saveFromResponse(Uri uri, List<Cookie> cookies) async {
    final requestHost = uri.host.toLowerCase();
    if (requestHost.isEmpty) {
      return;
    }
    final secureRequest = isSecureScheme(uri.scheme);

    for (final cookie in cookies) {
      if (cookie.secure && !secureRequest) {
        continue;
      }
      if (!hasValidCookiePrefixAttributes(
        cookie,
        isDomainCookie: false,
        requireSecureTransport: secureRequest,
      )) {
        // Still check __Host- specifically after resolving domain below? No:
        // __Host- forbids Domain attribute upfront, and __Secure- only checks
        // Secure + https/wss. Pass isDomainCookie=false here, and check
        // rawDomain inside hasValidCookiePrefixAttributes.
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
        if (isBuiltInPublicSuffix(normalized)) {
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

      final mapDomain =
          _cookies[index][domain]?.cast<String, Map<String, dynamic>>() ??
              <String, Map<String, dynamic>>{};
      final map = mapDomain[path] ?? <String, dynamic>{};
      final existing = map[cookie.name];
      if ((existing is SerializableCookie &&
              existing.cookie.secure &&
              !secureRequest) ||
          (!secureRequest &&
              _hasOverlappingSecureCookie(domain, path, cookie.name))) {
        continue;
      }
      final serializable = SerializableCookie(cookie);
      if (_isExpired(serializable)) {
        map.remove(cookie.name);
      } else {
        map[cookie.name] = serializable;
      }
      if (map.isEmpty) {
        mapDomain.remove(path);
      } else {
        mapDomain[path] = map.cast<String, SerializableCookie>();
      }
      if (mapDomain.isEmpty) {
        _cookies[index].remove(domain);
      } else {
        _cookies[index][domain] =
            mapDomain.cast<String, Map<String, SerializableCookie>>();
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
      domainCookies.removeWhere(
        (domain, _) => _isDomainMatch(host, domain),
      );
    }
  }

  /// Delete all cookies stored in the memory.
  @override
  Future<void> deleteAll() async {
    domainCookies.clear();
    hostCookies.clear();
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
