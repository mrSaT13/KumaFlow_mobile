/// Stable ID helpers.
///
/// Podcast ID = hash(feedUrl), episode ID = hash(podcastId + guid/audioUrl).
/// This is important for offline downloads: IDs must not change when the RSS
/// is re-fetched, otherwise the local file can't be found by the player.
String generatePodcastId(String feedUrl) {
  return 'podcast-${_fnv1a(feedUrl.trim().toLowerCase())}';
}

String generateEpisodeId(
  String podcastId,
  int index, {
  String? guid,
  String? audioUrl,
}) {
  final g = (guid ?? '').trim();
  final key = g.isNotEmpty ? g : (audioUrl ?? '').trim();
  if (key.isNotEmpty) {
    return 'ep-${_fnv1a('$podcastId|$key')}';
  }
  // Extremely rare: feed item without guid and audio (normally skipped).
  final stamp = DateTime.now().millisecondsSinceEpoch.toString();
  return 'ep-$podcastId-$index-${stamp.length > 9 ? stamp.substring(9) : stamp}';
}

String _fnv1a(String value) {
  var hash = 0x811c9dc5;
  for (final code in value.codeUnits) {
    hash ^= code;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash.toRadixString(36);
}
