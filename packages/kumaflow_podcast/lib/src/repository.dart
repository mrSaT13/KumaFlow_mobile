import 'dart:convert';

import 'catalog.dart';
import 'default_feeds.dart';
import 'feed_client.dart';
import 'ids.dart';
import 'models.dart';
import 'rss_discovery.dart';
import 'rss_parser.dart';
import 'storage.dart';

/// Podcast core: subscriptions, feed resolution, search and episode cache.
///
/// Storage/HTTP/catalog are injected, so the same code runs in the mobile app,
/// a desktop app or tests.
class PodcastRepository {
  PodcastRepository({
    required this.http,
    required this.store,
    PodcastRssParser? parser,
    PodcastRssDiscovery? discovery,
    PodcastCatalog? catalog,
    this.defaultFeeds = kDefaultPodcastFeeds,
  })  : parser = parser ?? PodcastRssParser(),
        discovery = discovery ?? PodcastRssDiscovery(),
        catalog = catalog ??
            CompositePodcastCatalog([
              ItunesPodcastCatalog(http),
              PodsterPodcastCatalog(http),
              PcStPodcastCatalog(http),
            ]);

  final PodcastHttpClient http;
  final KeyValueStore store;
  final PodcastRssParser parser;
  final PodcastRssDiscovery discovery;
  final PodcastCatalog catalog;
  final List<Map<String, String>> defaultFeeds;

  static const String keySubscriptions = 'podcast_subscriptions';
  static const String keyEpisodesPrefix = 'podcast_episodes_';

  // ---------- Persistence ----------
  Future<List<Podcast>> getSubscriptions() async {
    final raw = await store.getString(keySubscriptions);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List;
      return list
          .whereType<Map>()
          .map((e) => Podcast.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveSubscriptions(List<Podcast> pods) async {
    await store.setString(
      keySubscriptions,
      jsonEncode(pods.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> addSubscription(Podcast podcast) async {
    final list = await getSubscriptions();
    if (list.any((p) => p.feedUrl == podcast.feedUrl)) return;
    list.add(podcast);
    await _saveSubscriptions(list);
  }

  Future<void> removeSubscription(String podcastId, {String? feedUrl}) async {
    final list = await getSubscriptions();
    final removed = list
        .where((p) =>
            p.id == podcastId || (feedUrl != null && p.feedUrl == feedUrl))
        .toList();
    list.removeWhere(
        (p) => p.id == podcastId || (feedUrl != null && p.feedUrl == feedUrl));
    await _saveSubscriptions(list);
    await store.remove('$keyEpisodesPrefix$podcastId');
    if (feedUrl != null) {
      for (final r in removed) {
        await store.remove('$keyEpisodesPrefix${r.id}');
      }
    }
  }

  Future<void> updateSubscription(Podcast podcast) async {
    final list = await getSubscriptions();
    final idx = list.indexWhere((p) => p.id == podcast.id);
    if (idx != -1) {
      list[idx] = podcast;
      await _saveSubscriptions(list);
    }
  }

  // ---------- Feed resolution ----------
  /// Universal resolver: accepts an RSS URL or an HTML page URL
  /// (castbox/podster/mave).
  Future<({Podcast podcast, List<PodcastEpisode> episodes})> fetchPodcast(
      String inputUrl) async {
    final input = inputUrl.trim();
    if (input.isEmpty) throw Exception('Пустая ссылка');
    final content = await http.getString(input);
    final trimmed = content.trimLeft();

    if (parser.looksLikeRss(content) && !parser.looksLikeHtml(content)) {
      return _parseFeed(content, input);
    }

    if (parser.looksLikeHtml(content) ||
        trimmed.startsWith('<!DOCTYPE') ||
        trimmed.startsWith('<html')) {
      final discovered = discovery.extractRssUrlFromHtml(content, input);
      if (discovered != null && discovered.isNotEmpty) {
        try {
          final rssContent = await http.getString(discovered);
          if (parser.looksLikeRss(rssContent)) {
            return _parseFeed(rssContent, discovered);
          }
        } catch (e) {
          throw Exception(
              'На странице найден RSS $discovered, но не удалось загрузить: $e');
        }
      }
      throw Exception(
          'Страница не содержит прямой RSS. Если это podster.fm — RSS: '
          'https://podster.fm/rss.xml?pid=ID . Если castbox — откройте '
          'https://cloud.mave.digital/<ID> . Поддерживаем также прямую ссылку RSS.');
    }

    if (parser.looksLikeRss(content)) {
      return _parseFeed(content, input);
    }
    throw Exception(
        'Не удалось определить формат по ссылке. Вставьте прямую RSS-ссылку '
        '(заканчивается на .xml или /rss).');
  }

  ({Podcast podcast, List<PodcastEpisode> episodes}) _parseFeed(
      String content, String feedUrl) {
    final podcast = parser.parsePodcast(content, feedUrl);
    final episodes = parser.parseEpisodes(content, podcast.id);
    return (
      podcast: podcast.copyWith(episodeCount: episodes.length),
      episodes: episodes,
    );
  }

  Future<void> cacheEpisodes(
      String podcastId, List<PodcastEpisode> episodes) async {
    await store.setString(
      '$keyEpisodesPrefix$podcastId',
      jsonEncode(episodes.map((e) => e.toJson()).toList()),
    );
  }

  Future<List<PodcastEpisode>> getCachedEpisodes(String podcastId) async {
    final raw = await store.getString('$keyEpisodesPrefix$podcastId');
    if (raw == null) return [];
    try {
      final list = jsonDecode(raw) as List;
      return list
          .whereType<Map>()
          .map((e) => PodcastEpisode.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  // ---------- Search ----------
  Future<List<PodcastSearchResult>> searchPodcasts(String query) =>
      catalog.search(query);

  // ---------- Browse ----------
  Future<List<Podcast>> getFeaturedPodcasts() async {
    final subs = await getSubscriptions();
    if (subs.isNotEmpty) return subs;
    return defaultFeeds.map((f) {
      return Podcast(
        id: generatePodcastId(f['feedUrl']!),
        title: f['title']!,
        description: '',
        author: f['author']!,
        imageUrl: f['image'],
        feedUrl: f['feedUrl']!,
      );
    }).toList();
  }
}
