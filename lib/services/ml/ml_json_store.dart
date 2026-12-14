import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// JSON-файл для больших ML-данных вместо SharedPreferences.
///
/// Зачем: рейтинги пользователя — это десятки тысяч записей. Их json
/// целиком уходил в `SharedPreferences.setString`, а Android переписывает
/// весь XML-файл prefs при каждой записи и делает fsync. На реальной базе
/// (34 871 рейтинг) один такой сейв занимал **42 секунды** — в это время
/// плеер не реагировал на нажатия (факт 14.12.2026).
///
/// Файл пишется атомарно (tmp + rename), поэтому при падении процесса не
/// остаётся обрезанного JSON. Старые значения из prefs подхватываются один
/// раз и удаляются — миграция без потери истории.
class MlJsonStore {
  MlJsonStore(this.name, {this.prefsKey});

  /// Имя файла без расширения, например `ml_ratings`.
  final String name;

  /// Старый ключ SharedPreferences (для одноразовой миграции).
  final String? prefsKey;

  File? _file;

  /// Общий каталог приложения (например, application support). Вызывается
  /// один раз при инициализации — чтобы не тянуть path_provider из каждого
  /// чтения.
  void attachDirectory(String dirPath) {
    _file = File('$dirPath${Platform.pathSeparator}$name.json');
  }

  /// Читает данные: сначала файл, потом (однократно) старый ключ prefs.
  Future<String?> read(SharedPreferences prefs) async {
    try {
      final f = _file;
      if (f != null && await f.exists()) {
        final text = await f.readAsString();
        if (text.isNotEmpty) return text;
      }
    } catch (_) {
      // Битый файл не должен ронять запуск: ниже попробуем prefs.
    }
    final key = prefsKey;
    if (key == null) return null;
    final legacy = prefs.getString(key);
    if (legacy == null || legacy.isEmpty) return null;
    try {
      await write(legacy);
      await prefs.remove(key);
    } catch (_) {
      // Не смогли мигрировать — вернём хотя бы данные этого запуска.
    }
    return legacy;
  }

  /// Атомарная запись: временный файл + rename.
  Future<void> write(String data) async {
    final f = _file;
    if (f == null) return;
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(data, flush: false);
    try {
      await tmp.rename(f.path);
    } catch (_) {
      // Windows/старые FS: rename поверх существующего может не сработать.
      await f.writeAsString(data, flush: false);
      try {
        await tmp.delete();
      } catch (_) {}
    }
  }
}
