import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Режим показа настроек: «Просто» (по умолчанию) и «Продвинутое».
///
/// Зачем: в приложении больше 15 вкладок и сотни ручек — обычный пользователь
/// в них тонет. В простом режиме остаются пять понятных групп и только те
/// пункты, которые реально нужны в быту; всё остальное живёт в продвинутом.
/// Режим — только про навигацию и видимость секций: ни одно значение не
/// мигрирует и не теряется, переключение обратимо в любой момент.
class SettingsModeService {
  SettingsModeService._();

  static const String _key = 'settings_mode_simple';

  /// true — простой режим. По умолчанию включён.
  static final ValueNotifier<bool> simple = ValueNotifier<bool>(true);

  static bool get isSimple => simple.value;

  /// Читает сохранённый режим. Вызывается один раз при старте приложения.
  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      simple.value = prefs.getBool(_key) ?? true;
    } catch (_) {
      simple.value = true;
    }
  }

  static Future<void> setSimple(bool value) async {
    simple.value = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_key, value);
    } catch (_) {
      // Не критично: режим проживёт до перезапуска.
    }
  }
}
