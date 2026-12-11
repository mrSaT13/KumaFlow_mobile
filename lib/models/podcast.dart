import 'package:kumaflow_podcast/kumaflow_podcast.dart';

import 'song.dart';

export 'package:kumaflow_podcast/kumaflow_podcast.dart'
    show Podcast, PodcastEpisode, PodcastSearchResult;

/// App-side bridge from a podcast episode to the player's [Song] model.
/// Kept outside the framework-agnostic package on purpose.
extension PodcastEpisodeSong on PodcastEpisode {
  /// Map to Song for player_provider queue. isLocal=true signals podcast mode.
  Song toSong(Podcast podcast) {
    final cover = imageUrl ?? podcast.imageUrl;
    return Song(
      id: 'podcast:$id',
      title: title,
      album: podcast.title,
      albumId: podcast.id,
      artist: podcast.author,
      artistId: podcast.id,
      genre: 'Podcast',
      coverArt: cover,
      duration: duration > 0 ? duration : null,
      isLocal: true,
      // store audio url in path for direct play, also suffix/contentType
      path: audioUrl,
      contentType: 'audio/mpeg',
      suffix: 'mp3',
    );
  }
}
