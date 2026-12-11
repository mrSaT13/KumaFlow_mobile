import 'dart:convert';

import 'feed_client.dart';
import 'models.dart';

/// A searchable podcast directory.
abstract class PodcastCatalog {
  Future<List<PodcastSearchResult>> search(String query);
}

/// Combines several catalogs, de-duplicating by feed URL.
class CompositePodcastCatalog implements PodcastCatalog {
  CompositePodcastCatalog(this.catalogs);

  final List<PodcastCatalog> catalogs;

  @override
  Future<List<PodcastSearchResult>> search(String query) async {
    if (query.trim().isEmpty) return [];
    final lists = await Future.wait(catalogs.map((c) => c.search(query)));
    final results = <PodcastSearchResult>[];
    final seen = <String>{};
    for (final list in lists) {
      for (final r in list) {
        if (r.feedUrl.isEmpty || seen.contains(r.feedUrl)) continue;
        seen.add(r.feedUrl);
        results.add(r);
      }
    }
    return results;
  }
}

/// iTunes Search API (no key required).
class ItunesPodcastCatalog implements PodcastCatalog {
  ItunesPodcastCatalog(this.client);

  final PodcastHttpClient client;

  @override
  Future<List<PodcastSearchResult>> search(String query) async {
    final encoded = Uri.encodeComponent(query.trim());
    final url =
        'https://itunes.apple.com/search?media=podcast&term=$encoded&limit=15&country=US&entity=podcast';
    try {
      final body = await client.getString(url,
          headers: const {'Accept': 'application/json'});
      final data = jsonDecode(body) as Map<String, dynamic>;
      final list = (data['results'] as List?) ?? [];
      return list
          .whereType<Map>()
          .map((e) => PodcastSearchResult.fromItunes(
              Map<String, dynamic>.from(e)))
          .where((r) => r.feedUrl.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }
}

/// podster.fm HTML search (scrapes the embedded `data-page` JSON).
class PodsterPodcastCatalog implements PodcastCatalog {
  PodsterPodcastCatalog(this.client);

  final PodcastHttpClient client;

  @override
  Future<List<PodcastSearchResult>> search(String query) async {
    try {
      final encoded = Uri.encodeComponent(query.trim());
      final htmlBody =
          await client.getString('https://podster.fm/search?query=$encoded');
      final m = RegExp(r'data-page="([^"]+)"').firstMatch(htmlBody);
      if (m == null) return [];
      String jstr = m.group(1)!;
      jstr = jstr
          .replaceAll('&quot;', '"')
          .replaceAll('&amp;', '&')
          .replaceAll('&#039;', "'")
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>');
      final j = jsonDecode(jstr) as Map<String, dynamic>;
      final props = j['props'] as Map<String, dynamic>?;
      if (props == null) return [];
      final pi = props['podcastsInitial'] as Map<String, dynamic>?;
      if (pi == null) return [];
      final dataList = (pi['data'] as List?) ?? [];
      return dataList
          .whereType<Map>()
          .map((raw) {
            final map = Map<String, dynamic>.from(raw);
            final cover = map['cover_image'] as Map<String, dynamic>?;
            final art = cover != null
                ? (cover['xl'] ?? cover['md'] ?? cover['sm'])?.toString() ?? ''
                : '';
            final authors = map['authors'] as List?;
            final author = (authors != null && authors.isNotEmpty)
                ? (authors.first['name']?.toString() ?? '')
                : '';
            return PodcastSearchResult(
              trackName: map['name']?.toString() ?? 'Unknown',
              artistName: author,
              feedUrl: map['rss_url']?.toString() ?? '',
              artworkUrl: art,
              trackViewUrl: map['show_url']?.toString(),
            );
          })
          .where((r) => r.feedUrl.isNotEmpty)
          .take(10)
          .toList();
    } catch (_) {
      return [];
    }
  }
}

/// podcast.ru / pc.st JSON search.
class PcStPodcastCatalog implements PodcastCatalog {
  PcStPodcastCatalog(this.client);

  final PodcastHttpClient client;

  @override
  Future<List<PodcastSearchResult>> search(String query) async {
    try {
      final encoded = Uri.encodeComponent(query.trim());
      final body = await client.getString('https://search.pc.st/?q=$encoded',
          headers: const {
            'Accept': 'application/json',
            'User-Agent': 'KumaFlow/1.0',
          });
      final data = jsonDecode(body) as Map<String, dynamic>;
      final list = (data['result'] as List?) ?? [];
      return list
          .whereType<Map>()
          .map((raw) {
            final m = Map<String, dynamic>.from(raw);
            return PodcastSearchResult(
              trackName: m['title']?.toString() ?? 'Unknown',
              artistName: '',
              feedUrl: m['rss']?.toString() ?? '',
              artworkUrl: m['artwork']?.toString() ?? '',
              trackViewUrl: null,
            );
          })
          .where((r) => r.feedUrl.isNotEmpty)
          .take(10)
          .toList();
    } catch (_) {
      return [];
    }
  }
}
