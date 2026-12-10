import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Секретные токены внешних сервисов (Яндекс/MTS) не должны лежать в
/// SharedPreferences: оттуда они попадают в adb-бэкапы и экспорт настроек.
///
/// Ключи оставлены прежними, чтобы не переписывать всю логику авторизации:
/// меняется только место хранения. Если secure storage на платформе
/// недоступен, чтение/запись откатываются на SharedPreferences — приложение
/// продолжает работать как раньше.
class TokenVault {
  static const FlutterSecureStorage _secure = FlutterSecureStorage();
  static const String _prefix = 'kf_tok_';

  /// Все известные ключи токенов (включая legacy-алиасы).
  static const Set<String> keys = {
    'yandex_oauth_token',
    'yandex_music_oauth_token',
    'yandex_music_token',
    'ym_access_token',
    'ym_refresh_token',
    'yandex_refresh_token',
    'mts_id_token',
    'mts_refresh_token',
  };

  /// Перенести старые plaintext-токены в secure storage и убрать из prefs.
  /// Если secure storage недоступен, ключи остаются на месте.
  static Future<void> migrate() async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in keys) {
      final value = prefs.getString(key);
      if (value == null || value.isEmpty) continue;
      try {
        final existing = await _secure.read(key: '$_prefix$key');
        if (existing == null || existing.isEmpty) {
          await _secure.write(key: '$_prefix$key', value: value);
        }
        await prefs.remove(key);
      } catch (_) {
        // secure storage недоступен — не удаляем, чтобы не потерять токен
      }
    }
  }

  static Future<String?> read(String key) async {
    try {
      final value = await _secure.read(key: '$_prefix$key');
      if (value != null && value.isNotEmpty) return value;
    } catch (_) {
      // fallback ниже
    }
    final prefs = await SharedPreferences.getInstance();
    final legacy = prefs.getString(key);
    if (legacy != null && legacy.isNotEmpty) {
      // Миграция «на лету», если main не успел/не смог.
      try {
        await _secure.write(key: '$_prefix$key', value: legacy);
        await prefs.remove(key);
      } catch (_) {
        // secure storage недоступен — оставляем в prefs
      }
      return legacy;
    }
    return null;
  }

  static Future<void> write(String key, String? value) async {
    try {
      if (value == null || value.isEmpty) {
        await _secure.delete(key: '$_prefix$key');
      } else {
        await _secure.write(key: '$_prefix$key', value: value);
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(key);
    } catch (_) {
      // secure storage недоступен — старое поведение
      final prefs = await SharedPreferences.getInstance();
      if (value == null) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, value);
      }
    }
  }

  static Future<void> delete(String key) => write(key, null);
}
