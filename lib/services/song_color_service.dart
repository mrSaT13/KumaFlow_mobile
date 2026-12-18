import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:palette_generator/palette_generator.dart';

import '../models/song.dart';
import '../widgets/wave/wave_mood.dart' show waveGenreColor;
import 'audiobookshelf_service.dart';
import 'subsonic_service.dart';

/// Цвет текущей песни для динамических элементов (как «Авто» на ПК):
/// средний/доминирующий цвет обложки, иначе цвет жанра.
class SongColorService {
  static final SongColorService _instance = SongColorService._internal();
  factory SongColorService() => _instance;
  SongColorService._internal();

  final ValueNotifier<Color?> currentColor = ValueNotifier(null);
  final Map<String, Color> _cache = {};
  String? _lastRequestKey;
  int _token = 0;

  static const Color _fallback = Color(0xFF4E8CA8);

  bool _isLocalPath(String? s) {
    if (s == null || s.isEmpty) return false;
    if (s.startsWith('/')) return true;
    if (s.length > 2 && s[1] == ':') return true;
    return false;
  }

  String? coverUrlFor(Song? song) {
    if (song == null) return null;
    final ca = song.coverArt;
    if (ca == null || ca.isEmpty) return null;
    if (ca.startsWith('http://') || ca.startsWith('https://')) return ca;
    if (ca.startsWith('abs:')) {
      return AudiobookshelfService().getCoverUrl(ca.substring(4), width: 200);
    }
    if (_isLocalPath(ca)) return ca;
    try {
      return SubsonicService().getCoverArtUrl(ca, size: 200);
    } catch (_) {
      return null;
    }
  }

  Color fallbackColorFor(Song? song) {
    final genre = song?.genre;
    if (genre != null &&
        genre.isNotEmpty &&
        genre != 'Audiobook' &&
        genre != 'Podcast') {
      return waveGenreColor(genre);
    }
    return _fallback;
  }

  /// Обновить динамический цвет под текущий трек.
  Future<void> updateForSong(Song? song) async {
    final cover = coverUrlFor(song);
    final fallback = fallbackColorFor(song);
    final key = '${song?.id ?? ''}|${cover ?? ''}|${song?.genre ?? ''}';
    if (key == _lastRequestKey) return;
    _lastRequestKey = key;

    if (cover == null || cover.isEmpty) {
      _token++;
      if (currentColor.value != fallback) currentColor.value = fallback;
      return;
    }

    final cached = _cache[cover];
    if (cached != null) {
      if (currentColor.value != cached) currentColor.value = cached;
      return;
    }

    // Сразу ставим жанровый/базовый оттенок, затем уточняем по обложке.
    if (currentColor.value != fallback) currentColor.value = fallback;
    final myToken = ++_token;
    try {
      ImageProvider provider;
      if (_isLocalPath(cover)) {
        provider = FileImage(File(cover));
      } else {
        provider = CachedNetworkImageProvider(cover);
      }
      final pg = await PaletteGenerator.fromImageProvider(
        provider,
        size: const Size(96, 96),
        maximumColorCount: 8,
      ).timeout(const Duration(seconds: 6));

      final candidates = [
        pg.dominantColor?.color,
        pg.vibrantColor?.color,
        pg.lightVibrantColor?.color,
        pg.mutedColor?.color,
      ].whereType<Color>().toList();

      Color? best;
      double bestScore = -1;
      for (final c in candidates) {
        final hsl = HSLColor.fromColor(c);
        final lum = 0.299 * c.r + 0.587 * c.g + 0.114 * c.b;
        if (lum < 0.06 || lum > 0.94) continue;
        final score =
            hsl.saturation * 1.25 + (1.0 - (lum - 0.5).abs() * 2.0) * 0.35;
        if (score > bestScore) {
          bestScore = score;
          best = c;
        }
      }
      final chosen = best ?? candidates.firstOrNull ?? fallback;
      _cache[cover] = chosen;
      if (_cache.length > 80) _cache.remove(_cache.keys.first);
      if (myToken == _token) currentColor.value = chosen;
    } catch (_) {
      if (myToken == _token) currentColor.value = fallback;
    }
  }
}

extension _FirstOrNull<T> on List<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
