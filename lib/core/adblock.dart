/// 去广告第一层：域名黑名单匹配。
/// 来源：TVBox 配置自带的 ads 字段 + 应用内置的常见广告/统计域名。
/// 同一实现同时供 HTTP 请求拦截与 WebView 嗅探（二期）使用。
library;

class AdBlocker {
  final Set<String> domains;

  AdBlocker(Iterable<String> extra)
      : domains = {
          ...builtinAdDomains,
          ...extra.map(_normalize),
        };

  static const builtinAdDomains = <String>{
    'doubleclick.net',
    'googlesyndication.com',
    'googleadservices.com',
    'google-analytics.com',
    'googletagmanager.com',
    'adservice.google.com',
    'hm.baidu.com',
    'cnzz.com',
    'umeng.com',
    'miaozhen.com',
    'gdt.qq.com',
    'e.qq.com',
    'tanx.com',
    'alimama.com',
    'pos.baidu.com',
    'cpro.baidu.com',
    'mobads.baidu.com',
    'sentry.io',
  };

  static String _normalize(String d) {
    var s = d.trim().toLowerCase();
    if (s.startsWith('http://')) s = s.substring(7);
    if (s.startsWith('https://')) s = s.substring(8);
    if (s.startsWith('*.')) s = s.substring(2);
    final slash = s.indexOf('/');
    if (slash >= 0) s = s.substring(0, slash);
    return s;
  }

  /// host 等于黑名单域名或为其子域名时拦截。
  bool isBlocked(Uri uri) {
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;
    if (domains.contains(host)) return true;
    for (final d in domains) {
      if (d.isNotEmpty && host.endsWith('.$d')) return true;
    }
    return false;
  }

  bool isBlockedUrl(String url) {
    final u = Uri.tryParse(url);
    return u != null && isBlocked(u);
  }
}
