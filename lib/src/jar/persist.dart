import 'dart:async';
import 'dart:convert';

import 'package:universal_io/io.dart' show Cookie;

import '../async_lock.dart';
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
    int? maxCookiesPerDomain = 50,
    int? maxCookiesTotal = 3000,
    int? maxCookieSize = 4096,
    bool Function(String domain)? publicSuffixMatcher,
  })  : storage = storage ?? FileStorage(),
        super(
          ignoreExpires: ignoreExpires,
          maxCookiesPerDomain: maxCookiesPerDomain,
          maxCookiesTotal: maxCookiesTotal,
          maxCookieSize: maxCookieSize,
          publicSuffixMatcher: publicSuffixMatcher,
        );

  /// Whether persisting cookies without "expires" or "max-age" attribute.
  final bool persistSession;
  final Storage storage;
  final bool deleteHostCookiesWhenLoadFailed;

  static const _indexKey = '.index';
  static const _domainsKey = '.domains';

  static const Set<String> _windowsReservedNames = <String>{
    'con',
    'conin\$',
    'conout\$',
    'prn',
    'aux',
    'nul',
    'com1',
    'com2',
    'com3',
    'com4',
    'com5',
    'com6',
    'com7',
    'com8',
    'com9',
    'lpt1',
    'lpt2',
    'lpt3',
    'lpt4',
    'lpt5',
    'lpt6',
    'lpt7',
    'lpt8',
    'lpt9',
  };

  final AsyncLock _lock = AsyncLock();
  final Set<String> _dirtyHosts = <String>{};
  Set<String> _hostSet = <String>{};
  bool _initialized = false;
  String? _lastPersistedDomainsJson;
  String? _lastPersistedIndexJson;

  Future<T> _runStorageScoped<T>(FutureOr<T> Function() action) {
    final s = storage;
    if (s is FileStorage) {
      return s.runInScope(persistSession, ignoreExpires, action);
    }
    return Future<T>.sync(action);
  }

  Future<void> forceInit() {
    return _lock.synchronized(
      () => _runStorageScoped(() => _checkInitializedLocked(force: true)),
    );
  }

  Future<void> _checkInitializedLocked({bool force = false}) async {
    if (!force && _initialized) {
      return;
    }
    if (!force) {
      await storage.init(persistSession, ignoreExpires);
    }

    final loadedDomains =
        <String, Map<String, Map<String, SerializableCookie>>>{};
    var domainsModifiedOnLoad = false;
    bool deleteDomainsFile = false;

    final domainsStr = await storage.read(_domainsKey);
    if (domainsStr != null && domainsStr.isNotEmpty) {
      try {
        final decoded = json.decode(domainsStr);
        if (decoded is! Map<String, dynamic>) {
          deleteDomainsFile = true;
        } else {
          decoded.forEach((rawDomain, pathsDynamic) {
            final normalized = normalizeCookieDomain(rawDomain);
            if (normalized == null ||
                isPublicSuffix(normalized) ||
                isIpAddress(normalized) ||
                pathsDynamic is! Map) {
              domainsModifiedOnLoad = true;
              return;
            }
            if (normalized != rawDomain) {
              domainsModifiedOnLoad = true;
            }
            final targetPaths = loadedDomains.putIfAbsent(
              normalized,
              () => <String, Map<String, SerializableCookie>>{},
            );
            final parsedPaths = _parsePathsMap(
              pathsDynamic,
              isDomainCookie: true,
              onSkipped: () => domainsModifiedOnLoad = true,
            );
            parsedPaths.forEach((path, cookies) {
              final targetCookies = targetPaths.putIfAbsent(
                path,
                () => <String, SerializableCookie>{},
              );
              targetCookies.addAll(cookies);
            });
            if (targetPaths.isEmpty) {
              loadedDomains.remove(normalized);
            }
          });
        }
      } catch (_) {
        deleteDomainsFile = true;
      }
    }

    Set<String> loadedHostSet = <String>{};
    bool deleteIndexFile = false;
    final indexStr = await storage.read(_indexKey);
    if (indexStr != null && indexStr.isNotEmpty) {
      try {
        final decoded = json.decode(indexStr);
        if (decoded is! List) {
          deleteIndexFile = true;
        } else {
          loadedHostSet = decoded
              .whereType<String>()
              .map((h) => h.toLowerCase())
              .where((h) => h.isNotEmpty)
              .toSet();
        }
      } catch (_) {
        deleteIndexFile = true;
      }
    }

    // Commit loaded state atomically only after storage reads succeed.
    if (force) {
      hostCookies.clear();
      _dirtyHosts.clear();
    }
    domainCookies
      ..clear()
      ..addAll(loadedDomains);
    _hostSet = loadedHostSet;
    _lastPersistedDomainsJson =
        (domainsStr != null && !deleteDomainsFile && !domainsModifiedOnLoad)
            ? domainsStr
            : null;
    _lastPersistedIndexJson =
        (indexStr != null && !deleteIndexFile) ? indexStr : null;
    _initialized = true;

    if (deleteDomainsFile) {
      await storage.delete(_domainsKey);
      _lastPersistedDomainsJson = null;
    } else if (domainsModifiedOnLoad) {
      await _writeDomains(fileMayExist: true);
    }
    if (deleteIndexFile) {
      await storage.delete(_indexKey);
      _lastPersistedIndexJson = null;
    }
  }

  @override
  void onHostEvicted(String host) {
    _dirtyHosts.add(host.toLowerCase());
  }

  @override
  Future<List<Cookie>> loadForRequest(Uri uri) {
    return _lock.synchronized(
      () => _runStorageScoped(() async {
        await _checkInitializedLocked();
        await _loadLocked(uri);
        return super.loadForRequest(uri);
      }),
    );
  }

  @override
  Future<void> saveFromResponse(Uri uri, List<Cookie> cookies) {
    return _lock.synchronized(
      () => _runStorageScoped(() async {
        await _checkInitializedLocked();
        if (cookies.isEmpty) {
          return;
        }
        final host = uri.host.toLowerCase();
        if (host.isEmpty) {
          return;
        }
        await _loadLocked(uri);
        await _loadUnloadedHostsIfNearGlobalQuota();
        _dirtyHosts.clear();
        final domainRevBefore = domainRevision;
        await super.saveFromResponse(uri, cookies);
        final domainChanged = domainRevision != domainRevBefore;
        await _saveLocked(domainChanged);
      }),
    );
  }

  Future<void> _loadUnloadedHostsIfNearGlobalQuota() async {
    final totalLimit = maxCookiesTotal;
    if (totalLimit == null) {
      return;
    }
    var unloadedCount = 0;
    for (final h in _hostSet) {
      if (!hostCookies.containsKey(h)) {
        unloadedCount++;
      }
    }
    if (unloadedCount == 0) {
      return;
    }
    if (countTotalCookies() + unloadedCount >= totalLimit) {
      for (final h in _hostSet.toList()) {
        if (!hostCookies.containsKey(h)) {
          try {
            await _loadHostByNameLocked(h);
          } catch (_) {
            // Skip unreadable host during global quota inspection.
          }
        }
      }
    }
  }

  Map<String, Map<String, SerializableCookie>> _filter(
    Map<String, Map<String, SerializableCookie>> domain,
  ) {
    final filtered = <String, Map<String, SerializableCookie>>{};
    domain.forEach((path, cookies) {
      final entries = Map<String, SerializableCookie>.fromEntries(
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
      if (isCookieExpired(cookie)) {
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
  Future<void> delete(Uri uri, [bool withDomainSharedCookie = false]) {
    return _lock.synchronized(
      () => _runStorageScoped(() async {
        await _checkInitializedLocked();
        final domainRevBefore = domainRevision;
        await super.delete(uri, withDomainSharedCookie);
        final host = uri.host.toLowerCase();
        if (host.isNotEmpty) {
          if (_hostSet.remove(host)) {
            await _writeIndex();
          }
          await _deleteHostStorageKeys(host);
          _dirtyHosts.remove(host);
        }
        if (withDomainSharedCookie && domainRevision != domainRevBefore) {
          await _writeDomains();
        }
      }),
    );
  }

  /// Delete all cookies files in the [storage] and the memory.
  @override
  Future<void> deleteAll() {
    return _lock.synchronized(
      () => _runStorageScoped(() async {
        await _checkInitializedLocked();
        await super.deleteAll();
        final keys = <String>[
          for (final h in _hostSet) ...[
            _storageKeyForHost(h),
            if (_storageKeyForHost(h) != h && _isSafeLegacyReadKey(h)) h,
          ],
          _indexKey,
          _domainsKey,
        ];
        await storage.deleteAll(keys);
        _hostSet.clear();
        _dirtyHosts.clear();
        _lastPersistedDomainsJson = null;
        _lastPersistedIndexJson = null;
      }),
    );
  }

  Future<void> _saveLocked(bool withDomainSharedCookie) async {
    final hostsToSync = _dirtyHosts.toList();
    var indexChanged = false;

    for (final targetHost in hostsToSync) {
      final cookies = hostCookies[targetHost];
      final key = _storageKeyForHost(targetHost);
      if (cookies == null || cookies.isEmpty) {
        if (_hostSet.remove(targetHost)) {
          indexChanged = true;
        }
        await _deleteHostStorageKeys(targetHost);
      } else {
        final filtered = _filter(cookies);
        if (filtered.isEmpty) {
          if (_hostSet.remove(targetHost)) {
            indexChanged = true;
          }
          await _deleteHostStorageKeys(targetHost);
        } else {
          if (_hostSet.add(targetHost)) {
            indexChanged = true;
          }
          await storage.write(key, json.encode(filtered));
        }
      }
      _dirtyHosts.remove(targetHost);
    }

    if (indexChanged) {
      await _writeIndex();
    }
    if (withDomainSharedCookie) {
      await _writeDomains();
    }
  }

  Future<void> _writeIndex() async {
    final encoded = json.encode(_hostSet.toList());
    if (encoded == _lastPersistedIndexJson) {
      return;
    }
    await storage.write(_indexKey, encoded);
    _lastPersistedIndexJson = encoded;
  }

  Future<void> _writeDomains({bool fileMayExist = false}) async {
    final filterDomainCookies =
        <String, Map<String, Map<String, SerializableCookie>>>{};
    domainCookies.forEach((key, value) {
      final filtered = _filter(value);
      if (filtered.isNotEmpty) {
        filterDomainCookies[key] = filtered;
      }
    });
    if (filterDomainCookies.isEmpty) {
      if (_lastPersistedDomainsJson != null || fileMayExist) {
        await storage.delete(_domainsKey);
        _lastPersistedDomainsJson = null;
      }
      return;
    }
    final encoded = json.encode(filterDomainCookies);
    if (encoded == _lastPersistedDomainsJson) {
      return;
    }
    await storage.write(_domainsKey, encoded);
    _lastPersistedDomainsJson = encoded;
  }

  Future<void> _loadLocked(Uri uri) async {
    final host = uri.host.toLowerCase();
    await _loadHostByNameLocked(host);
  }

  Future<void> _loadHostByNameLocked(String host) async {
    if (host.isEmpty || !_hostSet.contains(host) || hostCookies[host] != null) {
      return;
    }
    final key = _storageKeyForHost(host);
    try {
      var str = await storage.read(key);
      if ((str == null || str.isEmpty) &&
          key != host &&
          _isSafeLegacyReadKey(host)) {
        str = await storage.read(host);
      }
      if (str == null || str.isEmpty) {
        return;
      }
      final decoded = json.decode(str);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid host cookies JSON');
      }
      hostCookies[host] = _parsePathsMap(
        decoded,
        isDomainCookie: false,
      );
    } catch (e) {
      if (deleteHostCookiesWhenLoadFailed) {
        await _deleteHostStorageKeys(host);
        if (_hostSet.remove(host)) {
          await _writeIndex();
        }
      }
      rethrow;
    }
  }

  Map<String, Map<String, SerializableCookie>> _parsePathsMap(
    Map<dynamic, dynamic> pathsDynamic, {
    required bool isDomainCookie,
    void Function()? onSkipped,
  }) {
    final parsedPaths = <String, Map<String, SerializableCookie>>{};
    pathsDynamic.forEach((rawPath, cookiesDynamic) {
      if (rawPath is! String || cookiesDynamic is! Map) {
        onSkipped?.call();
        return;
      }
      final path = rawPath.isEmpty ? '/' : rawPath;
      if (!path.startsWith('/')) {
        onSkipped?.call();
        return;
      }
      final parsedCookies = parsedPaths.putIfAbsent(
        path,
        () => <String, SerializableCookie>{},
      );
      cookiesDynamic.forEach((cookieName, cookieValue) {
        if (cookieName is! String || cookieValue is! String) {
          onSkipped?.call();
          return;
        }
        try {
          final sc = SerializableCookie.fromJson(cookieValue);
          if (!hasValidCookiePrefixAttributes(
                sc.cookie,
                isDomainCookie: isDomainCookie,
              ) ||
              isCookieExpired(sc)) {
            onSkipped?.call();
            return;
          }
          parsedCookies[cookieName] = sc;
        } catch (_) {
          onSkipped?.call();
        }
      });
      if (parsedCookies.isEmpty) {
        parsedPaths.remove(path);
      }
    });
    return parsedPaths;
  }

  Future<void> _deleteHostStorageKeys(String host) async {
    final key = _storageKeyForHost(host);
    await storage.delete(key);
    if (key != host && _isSafeLegacyReadKey(host)) {
      await storage.delete(host);
    }
  }

  static bool _isSafePlainHostKey(String host) {
    if (host.isEmpty ||
        host.length > 200 ||
        host.startsWith('.') ||
        host.endsWith('.') ||
        host.contains('..')) {
      return false;
    }
    final firstLabel = host.split('.').first;
    if (_windowsReservedNames.contains(firstLabel)) {
      return false;
    }
    for (var i = 0; i < host.length; i++) {
      final code = host.codeUnitAt(i);
      final isLowerAlpha = code >= 0x61 && code <= 0x7a;
      final isDigit = code >= 0x30 && code <= 0x39;
      final isDashOrDot = code == 0x2d || code == 0x2e;
      if (!isLowerAlpha && !isDigit && !isDashOrDot) {
        return false;
      }
    }
    return true;
  }

  static bool _isSafeLegacyReadKey(String host) {
    if (host.isEmpty ||
        host.length > 200 ||
        host == _indexKey ||
        host == _domainsKey ||
        host == '.' ||
        host == '..' ||
        host.startsWith('h_') ||
        host.startsWith('h2_') ||
        host.endsWith('.') ||
        host.trim() != host) {
      return false;
    }
    final firstLabel = host.split('.').first;
    if (_windowsReservedNames.contains(firstLabel)) {
      return false;
    }
    for (var i = 0; i < host.length; i++) {
      final code = host.codeUnitAt(i);
      if (code < 0x20 ||
          code == 0x7f ||
          code == 0x2f /* / */ ||
          code == 0x5c /* \ */ ||
          code == 0x3a /* : */) {
        return false;
      }
    }
    return true;
  }

  static String _storageKeyForHost(String host) {
    final lower = host.toLowerCase();
    if (_isSafePlainHostKey(lower)) {
      return lower;
    }
    final bytes = utf8.encode(lower);
    if (bytes.length <= 96) {
      final sb = StringBuffer('h_');
      for (final b in bytes) {
        sb.write(b.toRadixString(16).padLeft(2, '0'));
      }
      return sb.toString();
    }
    return 'h2_${_sha256Hex(bytes)}';
  }

  static String _sha256Hex(List<int> input) {
    const k = <int>[
      0x428a2f98,
      0x71374491,
      0xb5c0fbcf,
      0xe9b5dba5,
      0x3956c25b,
      0x59f111f1,
      0x923f82a4,
      0xab1c5ed5,
      0xd807aa98,
      0x12835b01,
      0x243185be,
      0x550c7dc3,
      0x72be5d74,
      0x80deb1fe,
      0x9bdc06a7,
      0xc19bf174,
      0xe49b69c1,
      0xefbe4786,
      0x0fc19dc6,
      0x240ca1cc,
      0x2de92c6f,
      0x4a7484aa,
      0x5cb0a9dc,
      0x76f988da,
      0x983e5152,
      0xa831c66d,
      0xb00327c8,
      0xbf597fc7,
      0xc6e00bf3,
      0xd5a79147,
      0x06ca6351,
      0x14292967,
      0x27b70a85,
      0x2e1b2138,
      0x4d2c6dfc,
      0x53380d13,
      0x650a7354,
      0x766a0abb,
      0x81c2c92e,
      0x92722c85,
      0xa2bfe8a1,
      0xa81a664b,
      0xc24b8b70,
      0xc76c51a3,
      0xd192e819,
      0xd6990624,
      0xf40e3585,
      0x106aa070,
      0x19a4c116,
      0x1e376c08,
      0x2748774c,
      0x34b0bcb5,
      0x391c0cb3,
      0x4ed8aa4a,
      0x5b9cca4f,
      0x682e6ff3,
      0x748f82ee,
      0x78a5636f,
      0x84c87814,
      0x8cc70208,
      0x90befffa,
      0xa4506ceb,
      0xbef9a3f7,
      0xc67178f2,
    ];
    final h = <int>[
      0x6a09e667,
      0xbb67ae85,
      0x3c6ef372,
      0xa54ff53a,
      0x510e527f,
      0x9b05688c,
      0x1f83d9ab,
      0x5be0cd19,
    ];

    final highBits = (input.length ~/ 0x20000000) & 0xffffffff;
    final lowBits = (input.length * 8) & 0xffffffff;
    final padded = List<int>.from(input)..add(0x80);
    while ((padded.length % 64) != 56) {
      padded.add(0);
    }
    for (var shift = 24; shift >= 0; shift -= 8) {
      padded.add((highBits >>> shift) & 0xff);
    }
    for (var shift = 24; shift >= 0; shift -= 8) {
      padded.add((lowBits >>> shift) & 0xff);
    }

    int rotr(int x, int n) =>
        (((x & 0xffffffff) >>> n) | (x << (32 - n))) & 0xffffffff;

    final w = List<int>.filled(64, 0);
    for (var offset = 0; offset < padded.length; offset += 64) {
      for (var i = 0; i < 16; i++) {
        final j = offset + i * 4;
        w[i] = ((padded[j] << 24) |
                (padded[j + 1] << 16) |
                (padded[j + 2] << 8) |
                padded[j + 3]) &
            0xffffffff;
      }
      for (var i = 16; i < 64; i++) {
        final s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
        final s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
      }

      var a = h[0];
      var b = h[1];
      var c = h[2];
      var d = h[3];
      var e = h[4];
      var f = h[5];
      var g = h[6];
      var hh = h[7];

      for (var i = 0; i < 64; i++) {
        final s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        final ch = (e & f) ^ ((~e & 0xffffffff) & g);
        final temp1 = (hh + s1 + ch + k[i] + w[i]) & 0xffffffff;
        final s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xffffffff;

        hh = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xffffffff;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xffffffff;
      }

      h[0] = (h[0] + a) & 0xffffffff;
      h[1] = (h[1] + b) & 0xffffffff;
      h[2] = (h[2] + c) & 0xffffffff;
      h[3] = (h[3] + d) & 0xffffffff;
      h[4] = (h[4] + e) & 0xffffffff;
      h[5] = (h[5] + f) & 0xffffffff;
      h[6] = (h[6] + g) & 0xffffffff;
      h[7] = (h[7] + hh) & 0xffffffff;
    }

    final sb = StringBuffer();
    for (final word in h) {
      sb.write(word.toRadixString(16).padLeft(8, '0'));
    }
    return sb.toString();
  }
}
