import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../models/ml/ml_types.dart';
import 'ml_json_store.dart';

Future<List<String>> _encodeMlParts(
  Map<String, TrackRating> ratings,
  MLProfile profile,
  List<PlayEvent> history,
) {
  return Isolate.run<List<String>>(() {
    return <String>[
      jsonEncode(ratings.map((k, v) => MapEntry(k, v.toJson()))),
      jsonEncode(profile.toJson()),
      jsonEncode(history.map((e) => e.toJson()).toList()),
    ];
  });
}

class MLStore {
  late SharedPreferences _prefs;
  Map<String, TrackRating> _ratings = {};
  MLProfile _profile = MLProfile();
  final List<PlayEvent> _listeningHistory = [];

  /// Большие данные (рейтинги/профиль/история) живут в файлах, а не в prefs:
  /// запись 35k рейтингов в SharedPreferences блокировала плеер на 42 с.
  final MlJsonStore _ratingsStore = MlJsonStore('ml_ratings', prefsKey: 'ml_ratings');
  final MlJsonStore _profileStore = MlJsonStore('ml_profile', prefsKey: 'ml_profile');
  final MlJsonStore _historyStore = MlJsonStore('ml_history', prefsKey: 'ml_history');

  /// Сейвы после каждого события копятся в один: иначе на каждое
  /// прослушивание кодируется вся база.
  Timer? _saveDebounce;
  static const Duration _saveDebounceDelay = Duration(milliseconds: 1500);

  /// Bulk-режим для серверного импорта: десятки тысяч importLike/
  /// importPlayCount подряд, каждый звал _save() — а это ТРИ полных
  /// jsonEncode всей базы + 3 записи prefs. На большой библиотеке один
  /// сейв — секунды CPU, тысячи подряд — 15-20с фриз главного потока
  /// (факт 15.10.2026: Skipped 1399 frames). В bulk сейвы глушатся,
  /// в конце — один. Плюс коалесцировка: параллельные _save не
  /// кодируют одновременно, а ставят один повторный.
  int _bulkDepth = 0;
  bool _saveQueued = false;
  bool _saveInFlight = false;

  void beginBulk() => _bulkDepth++;
  Future<void> endBulk() async {
    if (_bulkDepth > 0) _bulkDepth--;
    if (_bulkDepth == 0 && _saveQueued) {
      _saveQueued = false;
      await _saveNow();
    }
  }

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    // Каталог для файлов — один раз; на Android это app support dir.
    try {
      final dir = await getApplicationSupportDirectory();
      _ratingsStore.attachDirectory(dir.path);
      _profileStore.attachDirectory(dir.path);
      _historyStore.attachDirectory(dir.path);
    } catch (e) {
      debugPrint('[MLStore] support dir unavailable: $e');
    }
    await _load();
  }

  Map<String, TrackRating> get ratings => _ratings;
  MLProfile get profile => _profile;
  List<PlayEvent> get listeningHistory => List.unmodifiable(_listeningHistory);

  Future<void> _load() async {
    try {
      final ratingsJson = await _ratingsStore.read(_prefs);
      final profileJson = await _profileStore.read(_prefs);
      final historyJson = await _historyStore.read(_prefs);
      // Декод 35k рейтингов на главном изоляте — это секунды до первого кадра
      // (Boot: ml 8.4с). Разбираем в фоновом изоляте, объекты приезжают копией.
      ({Map<String, TrackRating>? ratings, MLProfile? profile,
          List<PlayEvent>? history}) parsed;
      try {
        parsed = await Isolate.run(() {
          Map<String, TrackRating>? ratings;
          if (ratingsJson != null) {
            final decoded = jsonDecode(ratingsJson) as Map<String, dynamic>;
            ratings = decoded.map((k, v) =>
                MapEntry(k, TrackRating.fromJson(v as Map<String, dynamic>)));
          }
          MLProfile? profile;
          if (profileJson != null) {
            profile =
                MLProfile.fromJson(jsonDecode(profileJson) as Map<String, dynamic>);
          }
          List<PlayEvent>? history;
          if (historyJson != null) {
            final decoded = jsonDecode(historyJson) as List;
            history = decoded
                .map((e) => PlayEvent.fromJson(e as Map<String, dynamic>))
                .toList();
          }
          return (ratings: ratings, profile: profile, history: history);
        });
      } catch (e) {
        debugPrint('[MLStore] isolate decode failed, inline: $e');
        final decoded = ratingsJson == null
            ? null
            : jsonDecode(ratingsJson) as Map<String, dynamic>;
        final profileDecoded =
            profileJson == null ? null : jsonDecode(profileJson) as Map<String, dynamic>;
        final historyDecoded = historyJson == null ? null : jsonDecode(historyJson) as List;
        parsed = (
          ratings: decoded?.map((k, v) =>
              MapEntry(k, TrackRating.fromJson(v as Map<String, dynamic>))),
          profile: profileDecoded == null ? null : MLProfile.fromJson(profileDecoded),
          history: historyDecoded
              ?.map((e) => PlayEvent.fromJson(e as Map<String, dynamic>))
              .toList(),
        );
      }

      if (parsed.ratings != null) _ratings = parsed.ratings!;
      if (parsed.profile != null) _profile = parsed.profile!;
      if (parsed.history != null) _listeningHistory.addAll(parsed.history!);
    } catch (_) {}
  }

  /// Плановый сейв: схлопывает серию изменений в одну запись.
  void _save() {
    if (_bulkDepth > 0) {
      _saveQueued = true;
      return;
    }
    _saveDebounce?.cancel();
    _saveDebounce = Timer(_saveDebounceDelay, () => _saveNow());
  }

  /// Немедленный сейв (конец bulk-импорта, выход из приложения).
  Future<void> _saveNow() async {
    _saveDebounce?.cancel();
    if (_bulkDepth > 0) {
      _saveQueued = true;
      return;
    }
    if (_saveInFlight) {
      _saveQueued = true;
      return;
    }
    _saveInFlight = true;
    try {
      final sw = Stopwatch()..start();
      // Файлы вместо prefs: prefs переписывают весь XML на каждую запись,
      // из-за чего 35k рейтингов = 42 секунды фриза.
      //
      // ВАЖНО: jsonEncode 34 892 рейтингов на главном изоляте занимал 24 с —
      // UI не мог обработать MotionEvent 10 с и ловил ANR «Input dispatching
      // timed out» (факт 14.12.2026 15:47). Кодируем в фоновом изоляте:
      // снимок данных копируется, строка собирается вне UI-потока.
      final ratings = Map<String, TrackRating>.from(_ratings);
      final profile = _profile;
      final history = List<PlayEvent>.from(_listeningHistory);
      List<String> parts;
      try {
        // Отдельная top-level функция: замыкание внутри метода-инстанса
        // захватывало контекст MLStore с Timer/_saveDebounce, а он не
        // отправляется в изолят → encode падал inline на главный поток
        // (2–2.6с фриза на 59k рейтингов).
        parts = await _encodeMlParts(ratings, profile, history);
      } catch (e) {
        // Изолят недоступен (web/ограничения) — старый путь, но не теряем данные.
        debugPrint('[MLStore] isolate encode failed, inline: $e');
        parts = <String>[
          jsonEncode(ratings.map((k, v) => MapEntry(k, v.toJson()))),
          jsonEncode(profile.toJson()),
          jsonEncode(history.map((e) => e.toJson()).toList()),
        ];
      }
      await _ratingsStore.write(parts[0]);
      await _profileStore.write(parts[1]);
      await _historyStore.write(parts[2]);
      sw.stop();
      if (sw.elapsedMilliseconds > 500) {
        debugPrint('[MLStore] _save took ${sw.elapsedMilliseconds}ms for ${_ratings.length} ratings');
      }
    } catch (e) {
      debugPrint('[MLStore] save failed: $e');
    } finally {
      _saveInFlight = false;
      if (_saveQueued) {
        _saveQueued = false;
        // Не рекурсия, а следующий тик: не блокируем кадр длинной цепочкой.
        Future<void>(() => _saveNow());
      }
    }
  }

  Future<void> rateSong(String songId, bool? like, Map<String, String>? songInfo) async {
    final rating = _ratings[songId] ?? TrackRating(songId: songId, songInfo: songInfo);
    rating.like = like;

    if (like == true) {
      rating.score += 100;
      if (!_profile.likedSongs.contains(songId)) _profile.likedSongs.add(songId);
      _profile.dislikedSongs.remove(songId);
    } else if (like == false) {
      rating.score -= 100;
      if (!_profile.dislikedSongs.contains(songId)) _profile.dislikedSongs.add(songId);
      _profile.likedSongs.remove(songId);
    }

    _ratings[songId] = rating;
    _save();
  }

  void incrementPlayCount(String songId, double? playProgress) {
    var rating = _ratings[songId];
    // Раньше первый плей без prior rateSong терялся (return), а
    // RecommendationService уже считал — рассинхрон локального ML и KumaFlow Brain.
    rating ??= TrackRating(songId: songId);
    _ratings[songId] = rating;

    rating.playCount++;
    rating.score += 10;
    rating.lastPlayed = DateTime.now().toIso8601String();

    final hour = DateTime.now().hour;
    rating.hourPlayed.add(hour);
    if (rating.hourPlayed.length > 500) rating.hourPlayed.removeAt(0);

    final day = DateTime.now().weekday;
    rating.dayPlayed.add(day);
    if (rating.dayPlayed.length > 500) rating.dayPlayed.removeAt(0);

    if (rating.firstHeard == null) {
      rating.firstHeard = DateTime.now().toIso8601String();
    }

    if (playProgress != null && playProgress > 0.9) {
      rating.score += 15;
    }

    _ratings[songId] = rating;
    _save();
  }

  void incrementSkipCount(String songId, int? skipTime) {
    var rating = _ratings[songId];
    rating ??= TrackRating(songId: songId);
    _ratings[songId] = rating;

    rating.skipCount++;
    rating.lastSkipTime = skipTime ?? DateTime.now().millisecondsSinceEpoch;

    if (skipTime != null && skipTime < 30) {
      rating.score -= 15;
    } else {
      rating.score -= 5;
    }

    if (rating.skipCount >= 3 && rating.like != false) {
      rating.like = false;
      if (!_profile.dislikedSongs.contains(songId)) _profile.dislikedSongs.add(songId);
      _profile.likedSongs.remove(songId);
    }

    _ratings[songId] = rating;
    _save();
  }

  void recordReplay(String songId) {
    final rating = _ratings[songId];
    if (rating == null) return;

    rating.replayCount++;
    rating.score += 50;
    _ratings[songId] = rating;
    _save();
  }

  /// User seeked significantly backwards — re-listening, strong interest.
  void recordSeekBack(String songId) {
    var rating = _ratings[songId];
    rating ??= TrackRating(songId: songId);
    rating.seekBackCount++;
    rating.score += 30;
    rating.lastPlayed = DateTime.now().toIso8601String();
    _ratings[songId] = rating;
    _save();
  }

  /// Track left behind at 5–80% without an explicit skip. Soft negative.
  void recordAbandon(String songId) {
    var rating = _ratings[songId];
    rating ??= TrackRating(songId: songId);
    rating.abandonCount++;
    rating.score -= 8;
    _ratings[songId] = rating;
    _save();
  }

  void importLike(String songId, bool like, {Map<String, dynamic>? songInfo}) {
    Map<String, String>? si;
    if (songInfo != null) { si = {}; songInfo.forEach((k,v){ if(v!=null) si![k]=v.toString();}); }
    final rating = _ratings[songId] ?? TrackRating(songId: songId, songInfo: si);
    if (rating.like == like) return;
    rating.like = like;
    if (like) {
      rating.score += 50;
    } else {
      rating.score -= 50;
    }
    _ratings[songId] = rating;
    _save();
  }

  void importPlayCount(String songId, int serverPlayCount, {String? playedIso}) {    final rating = _ratings[songId];
    if (rating == null) {
      _ratings[songId] = TrackRating(songId: songId, songInfo: null)
        ..playCount = serverPlayCount
        ..score = serverPlayCount * 10
        ..lastPlayed = playedIso ?? DateTime.now().toIso8601String()
        ..firstHeard ??= playedIso ?? DateTime.now().toIso8601String();
      _save();
      return;
    }
    if (serverPlayCount <= rating.playCount) return;
    final delta = serverPlayCount - rating.playCount;
    rating.playCount = serverPlayCount;
    rating.score += delta * 10;
    if (playedIso != null) rating.lastPlayed = playedIso;
    _ratings[songId] = rating;
    _save();
  }

  /// Seed taste profile from cold-start onboarding (genres, artists, liked
  /// songs). Mirrors MLService.seedTaste so both ML stores stay in sync.
  /// Genre keys are lowercased to match TrackScorer lookups.
  Future<void> seedTaste({
    required Set<String> genres,
    required Map<String, double> artistWeights,
    List<String>? likedSongs,
    Iterable<String>? bannedArtists,
  }) async {
    for (final g in genres) {
      final key = g.trim().toLowerCase();
      if (key.isEmpty) continue;
      _profile.preferredGenres[key] = (_profile.preferredGenres[key] ?? 0) + 1.0;
    }
    artistWeights.forEach((id, weight) {
      if (id.isEmpty) return;
      _profile.preferredArtists[id] =
          (_profile.preferredArtists[id] ?? 0) + weight;
    });
    if (likedSongs != null) {
      for (final id in likedSongs) {
        if (!_profile.likedSongs.contains(id)) _profile.likedSongs.add(id);
        _profile.dislikedSongs.remove(id);
      }
    }
    if (bannedArtists != null) {
      for (final a in bannedArtists) {
        final name = a.trim();
        if (name.isEmpty) continue;
        if (!_profile.bannedArtists.contains(name)) {
          _profile.bannedArtists.add(name);
        }
      }
    }
    _save();
  }

  /// Clear all ML data (used by full reset).
  Future<void> reset() async {
    _ratings.clear();
    _profile = MLProfile();
    _listeningHistory.clear();
    _save();
  }

  double calculateTrackScore(String songId, {double timeBonus = 0}) {
    final rating = _ratings[songId];
    if (rating == null) return timeBonus;

    double score = rating.score.toDouble();
    if (rating.like == true) score += 100;
    if (rating.like == false) score -= 100;
    score += rating.replayCount * 50;
    score += rating.seekBackCount * 30;
    score -= rating.abandonCount * 8;
    if (rating.skipCount > 1) score -= rating.skipCount * 10;
    score += rating.playCount * 10;
    score += timeBonus;

    return score;
  }

  double calculateNoveltyScore(String songId) {
    final rating = _ratings[songId];
    if (rating == null) return 1.0;
    if (rating.lastPlayed == null) return 1.0;

    final lastPlayed = DateTime.tryParse(rating.lastPlayed!);
    if (lastPlayed == null) return 1.0;

    final daysSince = DateTime.now().difference(lastPlayed).inDays;
    return (daysSince / 30).clamp(0.0, 1.0);
  }

  void updateLastPlayed(String songId) {
    final rating = _ratings[songId];
    if (rating == null) return;
    rating.lastPlayed = DateTime.now().toIso8601String();
    _ratings[songId] = rating;
    _save();
  }

  void saveTrackAnalysis(String songId, Map<String, dynamic> analysis) {
    final rating = _ratings[songId] ?? TrackRating(songId: songId);
    rating.energy = (analysis['energy'] as num?)?.toDouble();
    rating.danceability = (analysis['danceability'] as num?)?.toDouble();
    rating.valence = (analysis['valence'] as num?)?.toDouble();
    rating.acousticness = (analysis['acousticness'] as num?)?.toDouble();
    rating.bpm = (analysis['bpm'] as num?)?.toDouble();
    _ratings[songId] = rating;
    _save();
  }

  void applyDecayFactor() {
    final genreKeys = _profile.preferredGenres.keys.toList();
    for (final key in genreKeys) {
      _profile.preferredGenres[key] = (_profile.preferredGenres[key] ?? 0) * 0.995;
    }
    final artistKeys = _profile.preferredArtists.keys.toList();
    for (final key in artistKeys) {
      _profile.preferredArtists[key] = (_profile.preferredArtists[key] ?? 0) * 0.995;
    }
    _save();
  }

  void banArtist(String artistId, String artistName) {
    if (!_profile.bannedArtists.contains(artistId)) {
      _profile.bannedArtists.add(artistId);
      _save();
    }
  }

  /// Регистрирует дизлайк трека артиста. Возвращает текущее число
  /// дизлайков по артисту. Используется правилом "3 дизлайка = бан артиста".
  int registerArtistDislike(String artistId) {
    final cur = (_profile.artistDislikeCounts[artistId] ?? 0) + 1;
    _profile.artistDislikeCounts[artistId] = cur;
    _save();
    return cur;
  }

  int getArtistDislikeCount(String artistId) =>
      _profile.artistDislikeCounts[artistId] ?? 0;

  void clearArtistDislikeCount(String artistId) {
    if (_profile.artistDislikeCounts.remove(artistId) != null) _save();
  }

  void unbanArtist(String artistId, String artistName) {
    _profile.bannedArtists.remove(artistId);
    _save();
  }

  void addListeningEvent(PlayEvent event) {
    _listeningHistory.add(event);
    if (_listeningHistory.length > 1000) {
      _listeningHistory.removeAt(0);
    }
    _save();
  }

  void cleanup({int maxAgeDays = 180}) {
    final cutoff = DateTime.now().subtract(Duration(days: maxAgeDays));
    _ratings.removeWhere((key, rating) {
      if (rating.lastPlayed == null) return false;
      final lastPlayed = DateTime.tryParse(rating.lastPlayed!);
      return lastPlayed != null && lastPlayed.isBefore(cutoff);
    });

    _listeningHistory.removeWhere((e) {
      final eventDate = DateTime.fromMillisecondsSinceEpoch(e.timestamp);
      return eventDate.isBefore(cutoff);
    });

    if (_ratings.length > 5000) {
      final sorted = _ratings.entries.toList()
        ..sort((a, b) => a.value.score.compareTo(b.value.score));
      for (int i = 0; i < sorted.length - 5000; i++) {
        _ratings.remove(sorted[i].key);
      }
    }

    _save();
  }
}
