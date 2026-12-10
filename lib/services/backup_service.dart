import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'token_vault.dart';
import 'package:path_provider/path_provider.dart';

/// Service for backup and restore of app settings, ML profiles, and themes.
class BackupService {
  static final BackupService _instance = BackupService._internal();
  factory BackupService() => _instance;
  BackupService._internal();

  /// Create a backup of all app data.
  Future<BackupData> createBackup() async {
    final prefs = await SharedPreferences.getInstance();

    final backup = BackupData(
      timestamp: DateTime.now(),
      version: '3.3.1',
      settings: await _backupSettings(prefs),
      mlProfiles: await _backupMlProfiles(prefs),
      themes: await _backupThemes(prefs),
      recommendations: await _backupRecommendations(prefs),
     Favorites: await _backupFavorites(prefs),
    );

    debugPrint('[Backup] Created backup: ${backup.toJson().length} bytes');
    return backup;
  }

  /// Save backup to file.
  Future<String> saveBackupToFile(BackupData backup) async {
    final directory = await getApplicationDocumentsDirectory();
    final timestamp = DateTime.now().toIso8601String().replaceAll(':', '-');
    final file = File('${directory.path}/kumaflow_backup_$timestamp.json');

    final json = jsonEncode(backup.toJson());
    await file.writeAsString(json);

    debugPrint('[Backup] Saved to ${file.path}');
    return file.path;
  }

  /// Restore from backup file.
  Future<bool> restoreFromFile(String filePath) async {
    try {
      final file = File(filePath);
      if (!await file.exists()) {
        debugPrint('[Backup] File not found: $filePath');
        return false;
      }

      final json = await file.readAsString();
      final backup = BackupData.fromJson(jsonDecode(json));

      return await restore(backup);
    } catch (e) {
      debugPrint('[Backup] Error restoring: $e');
      return false;
    }
  }

  /// Restore from backup data.
  Future<bool> restore(BackupData backup) async {
    try {
      final prefs = await SharedPreferences.getInstance();

      await _restoreSettings(prefs, backup.settings);
      await _restoreMlProfiles(prefs, backup.mlProfiles);
      await _restoreThemes(prefs, backup.themes);
      await _restoreRecommendations(prefs, backup.recommendations);
      await _restoreFavorites(prefs, backup.Favorites);

      debugPrint('[Backup] Restored successfully');
      return true;
    } catch (e) {
      debugPrint('[Backup] Error restoring: $e');
      return false;
    }
  }

  /// Get list of available backups.
  Future<List<BackupInfo>> getAvailableBackups() async {
    final directory = await getApplicationDocumentsDirectory();
    final files = await directory.list().where((f) => f.path.endsWith('.json')).toList();

    final backups = <BackupInfo>[];
    for (final file in files) {
      if (file is File && file.path.contains('kumaflow_backup')) {
        try {
          final stat = await file.stat();
          backups.add(BackupInfo(
            path: file.path,
            fileName: file.path.split('/').last,
            sizeBytes: stat.size,
            modified: stat.modified,
          ));
        } catch (e) {
          // Skip invalid files
        }
      }
    }

    backups.sort((a, b) => b.modified.compareTo(a.modified));
    return backups;
  }

  /// Delete a backup file.
  Future<bool> deleteBackup(String filePath) async {
    try {
      final file = File(filePath);
      if (await file.exists()) {
        await file.delete();
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('[Backup] Error deleting: $e');
      return false;
    }
  }

  // ──────────────────────────────────────────────────────────────────────────
  // Private helpers
  // ──────────────────────────────────────────────────────────────────────────

  Future<Map<String, dynamic>> _backupSettings(SharedPreferences prefs) async {
    final keys = [
      'theme_mode',
      'accent_color',
      'language',
      'fade_enabled',
      'fade_duration_ms',
      'gapless_enabled',
      'replay_gain_mode',
      'replay_gain_preamp',
      'auto_dj_mode',
      'volume',
      'bpm_crossfade_enabled',
      'predictive_cache_enabled',
      'yandex_music_enabled',
      // Токены НЕ входят в бэкап: они живут в TokenVault (secure storage).
      // Экспорт настроек не должен содержать учётные данные.
    ];

    final settings = <String, dynamic>{};
    for (final key in keys) {
      settings[key] = prefs.get(key);
    }
    return settings;
  }

  Future<void> _restoreSettings(SharedPreferences prefs, Map<String, dynamic> settings) async {
    for (final entry in settings.entries) {
      if (entry.value == null) continue;
      // Токены из старых бэкапов не возвращаем в SharedPreferences.
      if (TokenVault.keys.contains(entry.key)) continue;

      if (entry.value is bool) {
        await prefs.setBool(entry.key, entry.value);
      } else if (entry.value is int) {
        await prefs.setInt(entry.key, entry.value);
      } else if (entry.value is double) {
        await prefs.setDouble(entry.key, entry.value);
      } else if (entry.value is String) {
        await prefs.setString(entry.key, entry.value);
      }
    }
  }

  Future<Map<String, dynamic>> _backupMlProfiles(SharedPreferences prefs) async {
    final mlKeys = prefs.getKeys().where((k) =>
        k.startsWith('ml_') ||
        k.startsWith('rec_') ||
        k.startsWith('artist_affinity') ||
        k.startsWith('genre_affinity'));

    final profiles = <String, dynamic>{};
    for (final key in mlKeys) {
      profiles[key] = prefs.get(key);
    }
    return profiles;
  }

  Future<void> _restoreMlProfiles(SharedPreferences prefs, Map<String, dynamic> profiles) async {
    for (final entry in profiles.entries) {
      if (entry.value == null) continue;

      if (entry.value is bool) {
        await prefs.setBool(entry.key, entry.value);
      } else if (entry.value is int) {
        await prefs.setInt(entry.key, entry.value);
      } else if (entry.value is double) {
        await prefs.setDouble(entry.key, entry.value);
      } else if (entry.value is String) {
        await prefs.setString(entry.key, entry.value);
      }
    }
  }

  Future<Map<String, dynamic>> _backupThemes(SharedPreferences prefs) async {
    final themeKeys = prefs.getKeys().where((k) => k.startsWith('now_playing_theme'));

    final themes = <String, dynamic>{};
    for (final key in themeKeys) {
      themes[key] = prefs.get(key);
    }
    return themes;
  }

  Future<void> _restoreThemes(SharedPreferences prefs, Map<String, dynamic> themes) async {
    for (final entry in themes.entries) {
      if (entry.value == null) continue;

      if (entry.value is String) {
        await prefs.setString(entry.key, entry.value);
      }
    }
  }

  Future<Map<String, dynamic>> _backupRecommendations(SharedPreferences prefs) async {
    final recKeys = prefs.getKeys().where((k) =>
        k.startsWith('rec_') ||
        k.startsWith('recommendations'));

    final recommendations = <String, dynamic>{};
    for (final key in recKeys) {
      recommendations[key] = prefs.get(key);
    }
    return recommendations;
  }

  Future<void> _restoreRecommendations(SharedPreferences prefs, Map<String, dynamic> recommendations) async {
    for (final entry in recommendations.entries) {
      if (entry.value == null) continue;

      if (entry.value is bool) {
        await prefs.setBool(entry.key, entry.value);
      } else if (entry.value is int) {
        await prefs.setInt(entry.key, entry.value);
      } else if (entry.value is double) {
        await prefs.setDouble(entry.key, entry.value);
      } else if (entry.value is String) {
        await prefs.setString(entry.key, entry.value);
      }
    }
  }

  Future<Map<String, dynamic>> _backupFavorites(SharedPreferences prefs) async {
    final favKeys = prefs.getKeys().where((k) =>
        k.startsWith('starred_') ||
        k.startsWith('favorite_'));

    final favorites = <String, dynamic>{};
    for (final key in favKeys) {
      favorites[key] = prefs.get(key);
    }
    return favorites;
  }

  Future<void> _restoreFavorites(SharedPreferences prefs, Map<String, dynamic> favorites) async {
    for (final entry in favorites.entries) {
      if (entry.value == null) continue;

      if (entry.value is bool) {
        await prefs.setBool(entry.key, entry.value);
      } else if (entry.value is int) {
        await prefs.setInt(entry.key, entry.value);
      } else if (entry.value is double) {
        await prefs.setDouble(entry.key, entry.value);
      } else if (entry.value is String) {
        await prefs.setString(entry.key, entry.value);
      }
    }
  }
}

/// Backup data model.
class BackupData {
  final DateTime timestamp;
  final String version;
  final Map<String, dynamic> settings;
  final Map<String, dynamic> mlProfiles;
  final Map<String, dynamic> themes;
  final Map<String, dynamic> recommendations;
  final Map<String, dynamic> Favorites;

  BackupData({
    required this.timestamp,
    required this.version,
    required this.settings,
    required this.mlProfiles,
    required this.themes,
    required this.recommendations,
    required this.Favorites,
  });

  Map<String, dynamic> toJson() => {
    'timestamp': timestamp.toIso8601String(),
    'version': version,
    'settings': settings,
    'ml_profiles': mlProfiles,
    'themes': themes,
    'recommendations': recommendations,
    'favorites': Favorites,
  };

  factory BackupData.fromJson(Map<String, dynamic> json) {
    DateTime ts;
    try {
      final raw = json['timestamp']?.toString() ?? '';
      ts = DateTime.tryParse(raw) ?? DateTime.fromMillisecondsSinceEpoch(0);
    } catch (_) {
      ts = DateTime.fromMillisecondsSinceEpoch(0);
    }
    return BackupData(
    timestamp: ts,
    version: json['version'] ?? '3.3.1',
    settings: Map<String, dynamic>.from(json['settings'] ?? {}),
    mlProfiles: Map<String, dynamic>.from(json['ml_profiles'] ?? {}),
    themes: Map<String, dynamic>.from(json['themes'] ?? {}),
    recommendations: Map<String, dynamic>.from(json['recommendations'] ?? {}),
    Favorites: Map<String, dynamic>.from(json['favorites'] ?? {}),
  );
  }
}

/// Backup info for listing.
class BackupInfo {
  final String path;
  final String fileName;
  final int sizeBytes;
  final DateTime modified;

  BackupInfo({
    required this.path,
    required this.fileName,
    required this.sizeBytes,
    required this.modified,
  });

  String get sizeFormatted {
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) return '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
