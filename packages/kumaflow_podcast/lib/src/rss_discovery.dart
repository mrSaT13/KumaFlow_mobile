import 'dart:convert';

/// Finds an RSS/Atom URL inside an HTML page (podster, castbox, generic link).
class PodcastRssDiscovery {
  String? extractRssUrlFromHtml(String html, String baseUrl) {
    // 1. podster: data-page JSON contains rss_url
    try {
      final dataPageMatch =
          RegExp(r'data-page="([^"]+)"').firstMatch(html);
      if (dataPageMatch != null) {
        String jsonStr = dataPageMatch.group(1)!;
        jsonStr = jsonStr
            .replaceAll('&quot;', '"')
            .replaceAll('&amp;', '&')
            .replaceAll('&#039;', "'")
            .replaceAll('&lt;', '<')
            .replaceAll('&gt;', '>');
        final data = jsonDecode(jsonStr) as Map<String, dynamic>;
        final props = data['props'] as Map<String, dynamic>?;
        if (props != null) {
          final podcast = props['podcast'] as Map<String, dynamic>?;
          if (podcast != null && podcast['rss_url'] != null) {
            return podcast['rss_url'].toString();
          }
          final txt = jsonEncode(props);
          final m =
              RegExp(r'"rss_url"\s*:\s*"([^"]+)"').firstMatch(txt);
          if (m != null) return m.group(1)!.replaceAll(r'\/', '/');
        }
      }
    } catch (_) {}

    // 2. castbox: window.__INITIAL_STATE__ = "URI_ENCODED_JSON"
    try {
      final m = RegExp(r'window\.__INITIAL_STATE__\s*=\s*"([^"]+)"')
          .firstMatch(html);
      if (m != null) {
        final dec = Uri.decodeComponent(m.group(1)!);
        final j = jsonDecode(dec) as Map<String, dynamic>;
        final chInfo = (j['ch'] as Map?)?['chInfo'] as Map?;
        if (chInfo != null && chInfo['rss_url'] != null) {
          return chInfo['rss_url'].toString();
        }
        final m2 = RegExp(r'"rss_url"\s*:\s*"([^"]+)"').firstMatch(dec);
        if (m2 != null) return m2.group(1)!.replaceAll(r'\/', '/');
      }
    } catch (_) {}

    // 3. <link rel="alternate" type="application/rss+xml" href="...">
    try {
      final linkTags =
          RegExp(r'<link[^>]*>', caseSensitive: false).allMatches(html);
      for (final tag in linkTags) {
        final txt = tag.group(0)!.toLowerCase();
        if (txt.contains('application/rss+xml') ||
            txt.contains('application/atom+xml')) {
          final hrefMatch =
              RegExp(r'href="([^"]+)"').firstMatch(tag.group(0)!);
          final hrefMatch2 =
              RegExp("href='([^']+)'").firstMatch(tag.group(0)!);
          final href = hrefMatch?.group(1) ?? hrefMatch2?.group(1);
          if (href != null && href.isNotEmpty) {
            var resolved = href;
            if (!resolved.startsWith('http')) {
              resolved = Uri.parse(baseUrl).resolve(resolved).toString();
            }
            return resolved;
          }
        }
      }
    } catch (_) {}

    // 4. generic "rss":"https://..." (podcast.ru / pc.st)
    try {
      final m = RegExp(r'"rss"\s*:\s*"([^"]+)"').firstMatch(html);
      if (m != null) {
        final rss = m.group(1)!.replaceAll(r'\/', '/');
        if (rss.startsWith('http')) return rss;
      }
    } catch (_) {}
    return null;
  }
}
