import 'package:kumaflow_podcast/kumaflow_podcast.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/podcast.dart';

/// Thin app adapter: the real podcast logic lives in the reusable
/// `kumaflow_podcast` package (packages/kumaflow_podcast).
class PodcastService {
  static final PodcastService _instance = PodcastService._internal();
  factory PodcastService() => _instance;

  PodcastService._internal() {
    _repo = PodcastRepository(
      http: IoPodcastHttpClient(),
      store: _PrefsKeyValueStore(),
    );
  }

  late final PodcastRepository _repo;

  static const List<Map<String, String>> defaultFeeds = kDefaultPodcastFeeds;

  // ---------- Persistence ----------
  Future<List<Podcast>> getSubscriptions() => _repo.getSubscriptions();

  Future<void> addSubscription(Podcast podcast) =>
      _repo.addSubscription(podcast);

  Future<void> removeSubscription(String podcastId, {String? feedUrl}) =>
      _repo.removeSubscription(podcastId, feedUrl: feedUrl);

  Future<void> updateSubscription(Podcast podcast) =>
      _repo.updateSubscription(podcast);

  // ---------- Feed / episodes ----------
  Future<({Podcast podcast, List<PodcastEpisode> episodes})> fetchPodcast(
          String inputUrl) =>
      _repo.fetchPodcast(inputUrl);

  Future<({Podcast podcast, List<PodcastEpisode> episodes})>
      fetchPodcastFromRss(String feedUrl) => _repo.fetchPodcast(feedUrl);

  Future<void> cacheEpisodes(String podcastId, List<PodcastEpisode> eps) =>
      _repo.cacheEpisodes(podcastId, eps);

  Future<List<PodcastEpisode>> getCachedEpisodes(String podcastId) =>
      _repo.getCachedEpisodes(podcastId);

  // ---------- Search / browse ----------
  Future<List<PodcastSearchResult>> searchPodcasts(String query) =>
      _repo.searchPodcasts(query);

  Future<List<Podcast>> getFeaturedPodcasts() => _repo.getFeaturedPodcasts();
}

class _PrefsKeyValueStore implements KeyValueStore {
  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  @override
  Future<String?> getString(String key) async => (await _prefs).getString(key);

  @override
  Future<void> setString(String key, String value) async {
    await (await _prefs).setString(key, value);
  }

  @override
  Future<void> remove(String key) async {
    await (await _prefs).remove(key);
  }
}
