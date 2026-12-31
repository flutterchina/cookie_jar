/// Internal RFC 6265 / RFC 6265bis domain, IP, and transport helpers.
library cookie_jar.domain_policy;

import 'package:universal_io/io.dart' show Cookie;

/// Checks whether [scheme] represents a secure transport channel.
bool isSecureScheme(String scheme) {
  final normalized = scheme.toLowerCase();
  return normalized == 'https' || normalized == 'wss';
}

bool _hasDisallowedControlOrDelimiter(String value) {
  for (var i = 0; i < value.length; i++) {
    final code = value.codeUnitAt(i);
    if (code <= 0x20 || code == 0x7f) {
      return true;
    }
    if (code == 0x3b /* ; */ ||
        code == 0x2f /* / */ ||
        code == 0x5c /* \ */ ||
        code == 0x3f /* ? */ ||
        code == 0x23 /* # */ ||
        code == 0x40 /* @ */) {
      return true;
    }
  }
  return false;
}

bool _isAllDigits(String value) {
  if (value.isEmpty) {
    return false;
  }
  for (var i = 0; i < value.length; i++) {
    final code = value.codeUnitAt(i);
    if (code < 0x30 || code > 0x39) {
      return false;
    }
  }
  return true;
}

bool _hasNumericLastLabel(String host) {
  final lastDot = host.lastIndexOf('.');
  final lastLabel = lastDot == -1 ? host : host.substring(lastDot + 1);
  return _isAllDigits(lastLabel);
}

bool _isValidUnbracketedIp(String candidate) {
  if (candidate.isEmpty || _hasDisallowedControlOrDelimiter(candidate)) {
    return false;
  }
  try {
    Uri.parseIPv4Address(candidate);
    return true;
  } on FormatException {
    // Not IPv4.
  }

  var v6Candidate = candidate;
  final zoneIdx = v6Candidate.indexOf('%');
  if (zoneIdx != -1) {
    if (zoneIdx == 0 || zoneIdx == v6Candidate.length - 1) {
      return false;
    }
    final zone = v6Candidate.substring(zoneIdx + 1);
    for (var i = 0; i < zone.length; i++) {
      final code = zone.codeUnitAt(i);
      if (code == 0x25 /* % */ && i == 0) {
        continue;
      }
      if (code == 0x3a /* : */ ||
          code == 0x5b /* [ */ ||
          code == 0x5d /* ] */) {
        return false;
      }
    }
    v6Candidate = v6Candidate.substring(0, zoneIdx);
  }
  try {
    Uri.parseIPv6Address(v6Candidate);
    return true;
  } on FormatException {
    return false;
  }
}

/// Checks whether [host] is an IPv4 or IPv6 literal (including optional
/// brackets or an IPv6 zone identifier).
bool isIpAddress(String host) {
  if (host.isEmpty) {
    return false;
  }
  var candidate = host;
  if (candidate.startsWith('[') &&
      candidate.endsWith(']') &&
      candidate.length > 2) {
    candidate = candidate.substring(1, candidate.length - 1);
  }
  return _isValidUnbracketedIp(candidate);
}

/// Canonicalizes a non-empty `Domain` attribute per RFC 6265 §5.2.3.
///
/// Strips at most one leading `.`, lowercases ASCII characters, unwraps valid
/// bracketed IPv6 literals, and rejects malformed values (empty result, empty
/// labels like `..` or trailing `.`, whitespace/control characters, URI
/// structural delimiters, or non-canonical numeric-TLD/IPv4-like forms).
String? normalizeCookieDomain(String rawDomain) {
  final stripped =
      rawDomain.startsWith('.') ? rawDomain.substring(1) : rawDomain;
  if (stripped.isEmpty) {
    return null;
  }
  final lower = stripped.toLowerCase();
  if (_hasDisallowedControlOrDelimiter(lower)) {
    return null;
  }
  if (lower.startsWith('[') && lower.endsWith(']') && lower.length > 2) {
    final unwrapped = lower.substring(1, lower.length - 1);
    return _isValidUnbracketedIp(unwrapped) ? unwrapped : null;
  }
  if (_isValidUnbracketedIp(lower)) {
    return lower;
  }

  for (var i = 0; i < lower.length; i++) {
    final code = lower.codeUnitAt(i);
    if (code == 0x3a /* : */ || code == 0x5b /* [ */ || code == 0x5d /* ] */) {
      return null;
    }
  }

  final labels = lower.split('.');
  for (final label in labels) {
    if (label.isEmpty) {
      return null;
    }
  }
  // Reject non-canonical IPv4 literals (e.g. `0177.0.0.1`, `127.1`) and
  // invalid all-numeric top-level labels (RFC 1123/3696).
  if (_isAllDigits(labels.last)) {
    return null;
  }
  return lower;
}

/// Checks whether [urlDomain] domain-matches [cookieDomain] per RFC 6265 §5.1.3.
bool isDomainMatch(String urlDomain, String cookieDomain) {
  final u = urlDomain.toLowerCase();
  final c = cookieDomain.toLowerCase();
  if (u.isEmpty || c.isEmpty) {
    return false;
  }
  if (u == c) {
    return true;
  }
  if (isIpAddress(u) ||
      isIpAddress(c) ||
      _hasNumericLastLabel(u) ||
      _hasNumericLastLabel(c)) {
    return false;
  }
  if (u.endsWith(c)) {
    final prefix = u.substring(0, u.length - c.length);
    return prefix.length > 1 && prefix.endsWith('.');
  }
  return false;
}

/// Checks RFC 6265bis `__Secure-` and `__Host-` structural invariants.
///
/// When [requireSecureTransport] is provided (e.g. during `saveFromResponse`),
/// it is enforced alongside the `Secure` attribute.
bool hasValidCookiePrefixAttributes(
  Cookie cookie, {
  required bool isDomainCookie,
  bool? requireSecureTransport,
}) {
  final nameLower = cookie.name.toLowerCase();
  final secureTransportOk = requireSecureTransport ?? true;
  if (nameLower.startsWith('__secure-')) {
    return cookie.secure && secureTransportOk;
  }
  if (nameLower.startsWith('__host-')) {
    final rawDomain = cookie.domain;
    return !isDomainCookie &&
        cookie.secure &&
        secureTransportOk &&
        (rawDomain == null || rawDomain.isEmpty) &&
        cookie.path == '/';
  }
  return true;
}

/// Checks whether [domain] is a single-label top-level domain (no `.`).
///
/// Single-label domains (such as `com`, `org`, `localhost`) cannot be used as
/// shared wildcard `Domain` cookies.
bool isTopLevelDomain(String domain) {
  var d = domain.toLowerCase();
  if (d.isEmpty) {
    return true;
  }
  if (isIpAddress(d)) {
    return false;
  }
  if (d.endsWith('.')) {
    d = d.substring(0, d.length - 1);
  }
  return d.isEmpty || !d.contains('.');
}
