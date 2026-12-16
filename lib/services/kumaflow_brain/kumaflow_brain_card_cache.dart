import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../models/song.dart';

/// Кеш очереди капсулы KumaFlow Brain: разрешённые треки (Song) по id
/// карточки. Первый тап/фоновая предзагрузка сохраняют очередь, повторный
/// тап играет сразу и работает офлайн. TTL — 24 часа (после этого фон
/// постепенно обновляет).
class BrainCardCacheEntry {
  final List<Song> songs;
  final int atMs;
  const BrainCardCacheEntry({required this.songs, required this.atMs});

  bool get isFresh =>
      DateTime.now().millisecondsSinceEpoch - atMs < 24 * 3600 * 1000;
}

class BrainCardCache {
  BrainCardCache._();
  static final BrainCardCache instance = BrainCardCache._();

  // v2: старые кэши (v1) могли содержать неполные очереди из-за короткого
  // таймаута резолвера — сбрасываем их.
  static const String _prefix = 'brain_card_queue_v2_';

  String _key(String cardId) => '$_prefix${Uri.encodeComponent(cardId)}';

  Future<BrainCardCacheEntry?> read(String cardId) async {
    if (cardId.isEmpty) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key(cardId));
      if (raw == null || raw.isEmpty) return null;
      final j = json.decode(raw);
      if (j is! Map) return null;
      final rawSongs = j['songs'];
      if (rawSongs is! List) return null;
      final songs = <Song>[];
      for (final s in rawSongs) {
        if (s is Map) {
          try {
            final song = Song.fromJson(Map<String, dynamic>.from(s));
            if (song.id.isNotEmpty) songs.add(song);
          } catch (_) {}
        }
      }
      if (songs.isEmpty) return null;
      return BrainCardCacheEntry(
        songs: songs,
        atMs: (j['at'] is num) ? (j['at'] as num).toInt() : 0,
      );
    } catch (_) {
      return null;
    }
  }

  Future<bool> isFresh(String cardId) async {
    final e = await read(cardId);
    return e != null && e.isFresh && e.songs.length >= 5;
  }

  Future<void> write(String cardId, List<Song> songs) async {
    if (cardId.isEmpty || songs.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key(cardId),
        json.encode({
          'at': DateTime.now().millisecondsSinceEpoch,
          'songs': songs.take(40).map((s) => s.toJson()).toList(),
        }),
      );
    } catch (_) {}
  }
}
