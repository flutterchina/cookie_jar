/// Internal RFC 6265 / RFC 6265bis domain, IP, and public-suffix helpers.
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

/// Checks whether [domain] is a known public suffix or top-level domain.
///
/// Any single-label domain (no `.`) is treated as a public suffix.
/// Multi-label domains are checked against a curated ICANN + major shared-host
/// Public Suffix List subset and common wildcard patterns.
bool isBuiltInPublicSuffix(String domain) {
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
  if (d.isEmpty || !d.contains('.')) {
    return true;
  }
  if (_publicSuffixes.contains(d) || _wildcardPublicSuffixParents.contains(d)) {
    return true;
  }
  final parts = d.split('.');
  // Wildcard PSL patterns: *.<suffix>
  if (parts.length >= 2) {
    final parent = parts.sublist(1).join('.');
    if (_wildcardPublicSuffixParents.contains(parent)) {
      return true;
    }
  }
  // Regional AWS patterns:
  // - execute-api.<region>.amazonaws.com
  // - s3.<region>.amazonaws.com / s3-website.<region>.amazonaws.com / s3-website-<region>.amazonaws.com
  if (parts.length == 4 &&
      parts[2] == 'amazonaws' &&
      parts[3] == 'com' &&
      (parts[0] == 'execute-api' ||
          parts[0] == 's3' ||
          parts[0] == 's3-website')) {
    return true;
  }
  if (parts.length == 3 &&
      parts[1] == 'amazonaws' &&
      parts[2] == 'com' &&
      parts[0].startsWith('s3-website-')) {
    return true;
  }
  // US state & institutional PSL patterns:
  // - <state>.us
  // - (k12|lib|state|cc|tec|pvt).<state>.us
  // - <district>.(k12|lib|state).<state>.us
  if (parts.last == 'us') {
    if (parts.length == 2 && _usStates.contains(parts[0])) {
      return true;
    }
    if (parts.length == 3 &&
        _usStates.contains(parts[1]) &&
        _usStateSubSuffixes.contains(parts[0])) {
      return true;
    }
    if (parts.length == 4 &&
        _usStates.contains(parts[2]) &&
        (parts[1] == 'k12' || parts[1] == 'lib' || parts[1] == 'state')) {
      return true;
    }
  }
  return false;
}

const Set<String> _wildcardPublicSuffixParents = <String>{
  'compute.amazonaws.com',
  'compute-1.amazonaws.com',
  'elb.amazonaws.com',
  'execute-api.amazonaws.com',
  's3.amazonaws.com',
  's3-website.amazonaws.com',
};

const Set<String> _usStateSubSuffixes = <String>{
  'cc',
  'k12',
  'lib',
  'pvt',
  'state',
  'tec',
};

const Set<String> _usStates = <String>{
  'ak',
  'al',
  'ar',
  'as',
  'az',
  'ca',
  'co',
  'ct',
  'dc',
  'de',
  'fl',
  'ga',
  'gu',
  'hi',
  'ia',
  'id',
  'il',
  'in',
  'ks',
  'ky',
  'la',
  'ma',
  'md',
  'me',
  'mi',
  'mn',
  'mo',
  'mp',
  'ms',
  'mt',
  'nc',
  'nd',
  'ne',
  'nh',
  'nj',
  'nm',
  'nv',
  'ny',
  'oh',
  'ok',
  'or',
  'pa',
  'pr',
  'ri',
  'sc',
  'sd',
  'tn',
  'tx',
  'ut',
  'va',
  'vi',
  'vt',
  'wa',
  'wi',
  'wv',
  'wy',
};

const Set<String> _publicSuffixes = <String>{
  // United Kingdom (.uk)
  'ac.uk', 'co.uk', 'gov.uk', 'ltd.uk', 'me.uk', 'mod.uk', 'net.uk', 'nhs.uk',
  'org.uk', 'plc.uk', 'police.uk', 'sch.uk',
  // China (.cn / .tw / .hk / .mo)
  'ac.cn', 'com.cn', 'edu.cn', 'gov.cn', 'mil.cn', 'net.cn', 'org.cn',
  'ah.cn', 'bj.cn', 'cq.cn', 'fj.cn', 'gd.cn', 'gs.cn', 'gx.cn', 'gz.cn',
  'ha.cn', 'hb.cn', 'he.cn', 'hi.cn', 'hk.cn', 'hl.cn', 'hn.cn', 'jl.cn',
  'js.cn', 'jx.cn', 'ln.cn', 'mo.cn', 'nm.cn', 'nx.cn', 'qh.cn', 'sc.cn',
  'sd.cn', 'sh.cn', 'sn.cn', 'sx.cn', 'tj.cn', 'tw.cn', 'xj.cn', 'xz.cn',
  'yn.cn', 'zj.cn',
  'club.tw', 'com.tw', 'ebiz.tw', 'edu.tw', 'game.tw', 'gov.tw', 'idv.tw',
  'net.tw', 'org.tw',
  'com.hk', 'edu.hk', 'gov.hk', 'idv.hk', 'net.hk', 'org.hk',
  'com.mo', 'edu.mo', 'gov.mo', 'net.mo', 'org.mo',
  // Japan (.jp)
  'ac.jp', 'ad.jp', 'co.jp', 'ed.jp', 'go.jp', 'gr.jp', 'lg.jp', 'ne.jp',
  'or.jp', 'aichi.jp', 'fukuoka.jp', 'hokkaido.jp', 'kanagawa.jp', 'kyoto.jp',
  'osaka.jp', 'tokyo.jp',
  // Australia (.au)
  'asn.au', 'com.au', 'csiro.au', 'edu.au', 'gov.au', 'id.au', 'net.au',
  'org.au',
  // South Korea (.kr)
  'ac.kr', 'co.kr', 'es.kr', 'go.kr', 'hs.kr', 'kg.kr', 'mil.kr', 'ms.kr',
  'ne.kr', 'or.kr', 'pe.kr', 're.kr', 'sc.kr',
  // Singapore (.sg)
  'com.sg', 'edu.sg', 'gov.sg', 'net.sg', 'org.sg', 'per.sg',
  // India (.in)
  'ac.in', 'co.in', 'edu.in', 'firm.in', 'gen.in', 'gov.in', 'ind.in',
  'mil.in', 'net.in', 'nic.in', 'org.in', 'res.in',
  // Brazil (.br)
  'art.br', 'blog.br', 'com.br', 'dev.br', 'eco.br', 'edu.br', 'emp.br',
  'eng.br', 'etc.br', 'far.br', 'flog.br', 'fm.br', 'g12.br', 'gov.br',
  'imb.br', 'ind.br', 'inf.br', 'jor.br', 'jus.br', 'leg.br', 'log.br',
  'med.br', 'mil.br', 'mus.br', 'net.br', 'nom.br', 'not.br', 'ntr.br',
  'odo.br', 'org.br', 'ppg.br', 'pro.br', 'psc.br', 'psi.br', 'qsl.br',
  'radio.br', 'rec.br', 'srv.br', 'taxi.br', 'teo.br', 'tmp.br', 'trd.br',
  'tur.br', 'tv.br', 'vet.br', 'vlog.br', 'wiki.br', 'zlg.br',
  // New Zealand (.nz)
  'ac.nz', 'co.nz', 'geek.nz', 'gen.nz', 'govt.nz', 'iwi.nz', 'kiwi.nz',
  'maori.nz', 'mil.nz', 'net.nz', 'org.nz', 'parliament.nz', 'school.nz',
  // South Africa (.za)
  'ac.za', 'co.za', 'edu.za', 'gov.za', 'law.za', 'mil.za', 'net.za',
  'nom.za', 'org.za', 'school.za', 'web.za',
  // Mexico, Argentina, Colombia, Peru, Venezuela, Uruguay, Chile, etc.
  'com.mx', 'edu.mx', 'gob.mx', 'net.mx', 'org.mx',
  'com.ar', 'edu.ar', 'gob.ar', 'gov.ar', 'int.ar', 'mil.ar', 'net.ar',
  'org.ar', 'tur.ar',
  'com.co', 'edu.co', 'gov.co', 'mil.co', 'net.co', 'nom.co', 'org.co',
  'com.pe', 'edu.pe', 'gob.pe', 'mil.pe', 'net.pe', 'nom.pe', 'org.pe',
  'co.ve', 'com.ve', 'edu.ve', 'gob.ve', 'gov.ve', 'net.ve', 'org.ve',
  'web.ve',
  'com.uy', 'com.ec', 'com.py', 'com.bo', 'com.do', 'com.gt', 'com.hn',
  'com.ni', 'com.pa', 'com.sv', 'com.pr', 'co.cr',
  // Turkey, Russia, Ukraine, Poland, Europe
  'av.tr', 'bbs.tr', 'bel.tr', 'biz.tr', 'com.tr', 'dr.tr', 'edu.tr',
  'gen.tr', 'gov.tr', 'info.tr', 'k12.tr', 'mil.tr', 'name.tr', 'net.tr',
  'org.tr', 'pol.tr', 'tsk.tr', 'web.tr',
  'com.ru', 'msk.ru', 'net.ru', 'org.ru', 'pp.ru', 'spb.ru',
  'co.ua', 'com.ua', 'edu.ua', 'gov.ua', 'kiev.ua', 'kyiv.ua', 'net.ua',
  'org.ua',
  'biz.pl', 'com.pl', 'edu.pl', 'gov.pl', 'info.pl', 'net.pl', 'org.pl',
  'waw.pl',
  'com.es', 'edu.es', 'gob.es', 'nom.es', 'org.es',
  'asso.fr', 'com.fr', 'gouv.fr', 'nom.fr', 'prd.fr', 'presse.fr', 'tm.fr',
  'co.it', 'edu.it', 'gov.it',
  'com.pt', 'edu.pt', 'gov.pt', 'net.pt', 'org.pt',
  'ac.at', 'co.at', 'gv.at', 'or.at', 'priv.at',
  'co.nl', 'co.no', 'gov.ie',
  'ac.im', 'co.gg', 'co.im', 'co.je', 'gov.im', 'net.gg', 'net.im', 'net.je',
  'org.gg', 'org.im', 'org.je',
  // Middle East, Africa, Southeast Asia, South Asia
  'ac.il', 'co.il', 'gov.il', 'idf.il', 'k12.il', 'muni.il', 'net.il', 'org.il',
  'ac.id', 'biz.id', 'co.id', 'go.id', 'mil.id', 'my.id', 'net.id', 'or.id',
  'sch.id', 'web.id',
  'com.my', 'edu.my', 'gov.my', 'mil.my', 'name.my', 'net.my', 'org.my',
  'com.ph', 'edu.ph', 'gov.ph', 'mil.ph', 'net.ph', 'ngo.ph', 'org.ph',
  'ac.vn', 'biz.vn', 'com.vn', 'edu.vn', 'gov.vn', 'health.vn', 'info.vn',
  'int.vn', 'name.vn', 'net.vn', 'org.vn', 'pro.vn',
  'ac.th', 'co.th', 'go.th', 'in.th', 'mi.th', 'net.th', 'or.th',
  'biz.pk', 'com.pk', 'edu.pk', 'fam.pk', 'gov.pk', 'net.pk', 'org.pk',
  'web.pk',
  'ac.bd', 'com.bd', 'edu.bd', 'gov.bd', 'mil.bd', 'net.bd', 'org.bd',
  'com.eg', 'edu.eg', 'eun.eg', 'gov.eg', 'mil.eg', 'net.eg', 'org.eg',
  'sci.eg',
  'com.ng', 'edu.ng', 'gov.ng', 'name.ng', 'net.ng', 'org.ng', 'sch.ng',
  'com.sa', 'edu.sa', 'gov.sa', 'med.sa', 'net.sa', 'org.sa', 'pub.sa',
  'sch.sa',
  'ac.ae', 'co.ae', 'gov.ae', 'mil.ae', 'net.ae', 'org.ae', 'sch.ae',
  'ac.ke', 'co.ke', 'go.ke', 'info.ke', 'me.ke', 'mobi.ke', 'ne.ke', 'or.ke',
  'sc.ke',
  // Canada & US
  'ab.ca', 'bc.ca', 'gc.ca', 'mb.ca', 'nb.ca', 'nf.ca', 'nl.ca', 'ns.ca',
  'nt.ca', 'nu.ca', 'on.ca', 'pe.ca', 'qc.ca', 'sk.ca', 'yk.ca',
  'dni.us', 'fed.us', 'gov.us', 'isa.us', 'kids.us', 'nsn.us',
  // CentralNic & major public-suffix registries / shared multi-tenant hosts
  'ae.org', 'ar.com', 'br.com', 'cn.com', 'de.com', 'eu.com', 'eu.org',
  'gb.com', 'gb.net', 'hu.com', 'jp.net', 'js.org', 'kr.com', 'no.com',
  'qc.com', 'ru.com', 'sa.com', 'se.com', 'se.net', 'uk.com', 'uk.net',
  'us.com', 'uy.com', 'za.com',
  'a.run.app', 'appspot.com', 'azurecontainerapps.io', 'azurestaticapps.net',
  'azurewebsites.net', 'bitbucket.io', 'blob.core.windows.net',
  'blogspot.ca', 'blogspot.co.uk', 'blogspot.com', 'blogspot.com.au',
  'blogspot.com.br', 'blogspot.de', 'blogspot.fr', 'blogspot.in',
  'blogspot.jp', 'cloudapp.azure.com', 'cloudfront.net', 'ddns.net',
  'duckdns.org', 'elb.amazonaws.com', 'execute-api.amazonaws.com',
  'firebaseapp.com', 'fly.dev', 'github.io', 'gitlab.io', 'glitch.me',
  'herokuapp.com', 'herokudns.com', 'hf.space', 'myshopify.com',
  'netlify.app', 'ngrok-free.app', 'ngrok-free.dev', 'ngrok.app', 'ngrok.io',
  'no-ip.org', 'now.sh', 'onrender.com', 'pages.dev', 'r2.dev',
  'railway.app', 'repl.co', 'replit.app', 'replit.dev', 's3.amazonaws.com',
  'trycloudflare.com', 'up.railway.app', 'vercel.app', 'web.app',
  'wixsite.com', 'workers.dev',
};
