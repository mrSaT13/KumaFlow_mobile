import 'dart:async';

import '../../models/song.dart';
import '../subsonic_service.dart';
import 'kumaflow_brain_mapper.dart';

/// Резолвер треков KumaFlow Brain -> играбельные Song.
/// Сервер теперь отдаёт external_id (Navidrome song id) — играем напрямую.
/// Legacy (без external_id): getSong(track_id) -> search("title artist").
/// Ненайденное НЕ рвёт очередь — возвращается в missing.
/// ПАРАЛЛЕЛЬНОСТЬ: чанки по 4 (бережём Navidrome), порядок сохраняется.
class KumaFlowBrainResolved {
  final Song song;
  final KumaFlowBrainTrack brain;
  const KumaFlowBrainResolved(this.song, this.brain);
}

class KumaFlowBrainWaveResolved {
  final List<KumaFlowBrainResolved> found;
  final List<KumaFlowBrainTrack> missing;
  const KumaFlowBrainWaveResolved({required this.found, required this.missing});
}

class KumaFlowBrainWaveResolver {
  final SubsonicService subsonic;
  KumaFlowBrainWaveResolver(this.subsonic);

  static const int _concurrency = 4;

  String _norm(String s) => s.trim().toLowerCase();

  bool _titleMatch(String songTitle, String brainTitle) {
    final a = _norm(songTitle);
    final b = _norm(brainTitle);
    if (a.isEmpty || b.isEmpty) return false;
    return a == b || a.contains(b) || b.contains(a);
  }

  /// Резолв одного трека (бывшее тело цикла). null = missing.
  Future<Song?> _resolveOne(KumaFlowBrainTrack t) async {
    Song? song;
    final tried = <String>{};

    Future<Song?> byId(String id) async {
      if (id.isEmpty || !tried.add(id)) return null;
      try {
        return await subsonic.getSong(id).timeout(const Duration(seconds: 12));
      } catch (_) {
        return null;
      }
    }

    // 0) external_id — точный путь.
    final ext = t.externalId;
    if (ext != null && ext.isNotEmpty) {
      song = await byId(ext);
      if (song != null) return song;
      // Не отдаём missing сразу: external_id мог быть устаревшим/чужим.
      // Пробуем track_id и title+artist, как в legacy-пути. Иначе один
      // битый external_id навсегда уводит трек в pendingExcludeIds.
    }
    // 1) legacy: прямой getSong(track_id).
    song = await byId(t.trackId);
    // 2) поиск по title + artist.
    if (song == null && (t.title.isNotEmpty || t.artist.isNotEmpty)) {
      try {
        final q = '${t.title} ${t.artist}'.trim();
        final res = await subsonic
            .search(q, songCount: 5, artistCount: 0, albumCount: 0)
            .timeout(const Duration(seconds: 12));
        if (res.songs.isNotEmpty) {
          Song? best;
          for (final s in res.songs) {
            if (_titleMatch(s.title, t.title)) {
              final sa = _norm(s.artist ?? '');
              final ba = _norm(t.artist);
              if (ba.isEmpty || sa.contains(ba) || ba.contains(sa)) {
                best = s;
                break;
              }
              best ??= s;
            }
          }
          song = best ?? res.songs.first;
        }
      } catch (_) {
        song = null;
      }
    }
    return song;
  }

  Future<KumaFlowBrainWaveResolved> resolve(
    List<KumaFlowBrainTrack> tracks, {
    int maxTracks = 30,
    Future<void> Function(int done, int total)? onProgress,
  }) async {
    final found = <KumaFlowBrainResolved>[];
    final missing = <KumaFlowBrainTrack>[];
    final list = tracks.take(maxTracks).toList();
    var done = 0;
    for (var i = 0; i < list.length; i += _concurrency) {
      final end = (i + _concurrency) < list.length ? i + _concurrency : list.length;
      final chunk = list.sublist(i, end);
      final settled = await Future.wait(chunk.map(_resolveOne));
      for (var j = 0; j < chunk.length; j++) {
        final song = settled[j];
        if (song != null) {
          found.add(KumaFlowBrainResolved(song, chunk[j]));
        } else {
          missing.add(chunk[j]);
        }
      }
      done += chunk.length;
      try {
        await onProgress?.call(done, list.length);
      } catch (_) {}
    }
    return KumaFlowBrainWaveResolved(found: found, missing: missing);
  }
}
