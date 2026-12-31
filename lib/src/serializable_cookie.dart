import 'package:meta/meta.dart';
import 'package:universal_io/io.dart' show Cookie;

/// This class is a wrapper for `Cookie` class.
/// Because the `Cookie` class doesn't  support Json serialization,
/// for the sake of persistence, we use this class instead of it.
class SerializableCookie {
  SerializableCookie(this.cookie) {
    final now = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toInt();
    createTimeStamp = now;
    lastAccessTimeStamp = now;
  }

  final Cookie cookie;
  int createTimeStamp = 0;

  @internal
  int lastAccessTimeStamp = 0;

  @internal
  int accessOrder = 0;

  /// Create an instance from JSON string.
  factory SerializableCookie.fromJson(String value) {
    final splitIndex = value.lastIndexOf(';_crt=');
    if (splitIndex <= 0) {
      throw FormatException('Invalid serialized cookie format', value);
    }
    final cookieStr = value.substring(0, splitIndex);
    final crtStr = value.substring(splitIndex + ';_crt='.length);
    final createdAt = int.parse(crtStr);
    return SerializableCookie(Cookie.fromSetCookieValue(cookieStr))
      ..createTimeStamp = createdAt
      ..lastAccessTimeStamp = createdAt;
  }

  /// Tells whether this cookie is expired.
  bool isExpired() {
    final now = DateTime.now();
    return (cookie.maxAge != null && cookie.maxAge! < 1) ||
        (cookie.maxAge != null &&
            (now.millisecondsSinceEpoch ~/ 1000).toInt() - createTimeStamp >=
                cookie.maxAge!) ||
        (cookie.expires != null && !cookie.expires!.isAfter(now));
  }

  /// Serialize the JSON string.
  String toJson() => toString();

  @override
  String toString() => '$cookie;_crt=$createTimeStamp';
}
