# CHANGELOG

## 4.1.0

- Harden `PersistCookieJar` deserialization so a single malformed or expired entry is skipped without wiping all cookies in `.domains` or host files, and use `lastIndexOf(';_crt=')` in `SerializableCookie.fromJson`.
- Add FIFO async serialization locks to `PersistCookieJar` and `FileStorage`, plus atomic temp-file writes and key path-traversal guards in `FileStorage`.
- Encode reserved/special `PersistCookieJar` host keys (such as `.domains`, `.index`, IPv6 addresses, and Windows reserved names) safely while retaining backwards-compatible reads for standard domains.
- Filter `domainCookies` when persisting during `PersistCookieJar.delete(..., true)` and honor `ignoreExpires` consistently during load and persistence filtering.
- Add configurable `maxCookiesPerDomain`, `maxCookiesTotal`, `maxCookieSize`, and `publicSuffixMatcher` options on `DefaultCookieJar` and `PersistCookieJar` with RFC 6265 LRU eviction.
- Add security warnings to `example/encryption.dart` and `README.md` against using placeholder XOR obfuscation in production.

## 4.0.10

- Validate `Set-Cookie` `Domain` against the request host per RFC 6265 to prevent cross-domain cookie injection.
- Reject single-label top-level domains (TLDs) and IP address suffix matching, and discard legacy TLD/IP/malformed `.domains` entries on load.
- Normalize domain case and reject malformed `Domain` attributes (empty after dot-stripping, multiple leading dots, trailing dots, invalid delimiters).
- Enforce HTTPS/WSS transport requirements for `Secure` cookies on both read and write, stop sending expired `Secure` cookies, and block insecure origins from shadowing existing `Secure` cookies.
- Enforce `__Secure-` and `__Host-` cookie prefix constraints per RFC 6265bis.
- Fix default path resolution for single-segment paths (`_curDir`) and sort matched cookies by path length across domain and host cookies.

## 4.0.9

- Fix `persistSession` parameter does not work as expected.

## 4.0.8

- Simply replace `\` to `/` rather than using `Uri` when parsing a storage base directory.

## 4.0.7

- Allow to configure whether to delete host cookies when load failed.
- Fix directory parsing for the file storage.
- Add `WebCookieJar` to convenient Web usages instead of throwing exceptions.

## 4.0.5

- Fixed problem with returning false if cookiePath end with '/'.

## 4.0.4

- Export `Cookie` from `universal_io`.

## 4.0.3

- Fix runtime type cast exception.

## 4.0.2

- Use `universal_io` to handle imports.
  This also bumps the minimum required SDK version to `2.15.0`.

## 4.0.1

- Clean codes and update documents.
- Support to compile on Web.

## 4.0.0

- Preserve all cookies that with same name but in different paths when request (as Chrome acts).
  For example, in request header: `Cookie: a=1; a=2; a=3`.
  Note: Cookies with same name will be sorted by path (longer path first)
  when return (`List<Cookie>` that `loadForRequest` returned).
- Fix path and domain match error (#30)
- Fix #31: Use the "directory" of request-uri as default path if there is no 'Path' component in Set-Cookie line
  (in 3.x, used root '/', it is not standard).

## 3.0.1

- refactor

## 3.0.0

- Change all APIs to async
- Add `delete` 、 `deleteAll` APIs in CookieJar class.
- Support custom cookie persistent storage。

## 2.0.1

- support nullsafety

## 1.0.1

- add `forceInit` method for PersistCookieJar
- handle  cookie name conflicts 

## 0.0.1

- Initial version, created by Stagehand
