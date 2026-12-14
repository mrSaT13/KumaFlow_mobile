import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_localizations.dart';
import '../screens/wrapped_screen.dart';
import '../utils/navigation_helper.dart';

/// Кэш последних загруженных итогов — чтобы библиотека могла показать
/// карточку «Твоё альтер-эго года» без дополнительного запроса к Brain.
class WrappedBannerCache {
  WrappedBannerCache._();

  static String? nickname;
  static String? description;
  static String emoji = '🎵';
  static List<Color> colors = const [Color(0xFF1DB954), Color(0xFF0D47A1)];
  static int? year;
  static int plays = 0;

  static void update({
    required int year,
    required int plays,
    String? nickname,
    String? description,
    String? emoji,
    List<Color>? colors,
  }) {
    WrappedBannerCache.year = year;
    WrappedBannerCache.plays = plays;
    WrappedBannerCache.nickname = nickname;
    WrappedBannerCache.description = description;
    if (emoji != null && emoji.isNotEmpty) WrappedBannerCache.emoji = emoji;
    if (colors != null && colors.isNotEmpty) WrappedBannerCache.colors = colors;
  }

  static void clear() {
    nickname = null;
    description = null;
    emoji = '🎵';
    colors = const [Color(0xFF1DB954), Color(0xFF0D47A1)];
    year = null;
    plays = 0;
  }

  /// Ключ «карточка итогов года просмотрена» (по году). Один и тот же у
  /// баннера и у экрана Wrapped: посмотрел из статистики — баннер тоже ушёл.
  static const String prefPrefix = 'wrapped_banner_dismissed_';

  static String prefKey(int year) => '$prefPrefix$year';

  static Future<void> markSeen(int year) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(prefKey(year), true);
    } catch (_) {}
  }
}

/// Промо-карточка итогов года в библиотеке: прозвище из Brain, градиент
/// альтер-эго и переход на экран Wrapped.
///
/// Карточка одноразовая: после просмотра (или тапа по «×») плавно исчезает
/// и больше не показывается для этого года. Сам экран Wrapped остаётся
/// доступен из статистики и раздела «Итоги года».
class WrappedBanner extends StatefulWidget {
  const WrappedBanner({super.key});

  @override
  State<WrappedBanner> createState() => _WrappedBannerState();
}

class _WrappedBannerState extends State<WrappedBanner> {
  /// Стартуем скрытыми и плавно раскрываемся, если ещё не просмотрено —
  /// так нет «прыжка» контента при повторном входе в библиотеку.
  bool _hidden = true;
  bool _loaded = false;
  String? _prefKey;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) _loadState();
  }

  Future<void> _loadState() async {
    _loaded = true;
    final year = WrappedBannerCache.year ?? DateTime.now().year;
    _prefKey = WrappedBannerCache.prefKey(year);
    try {
      final prefs = await SharedPreferences.getInstance();
      final dismissed = prefs.getBool(_prefKey!) ?? false;
      if (!mounted) return;
      setState(() => _hidden = dismissed);
    } catch (_) {
      if (mounted) setState(() => _hidden = false);
    }
  }

  Future<void> _dismiss() async {
    final year = WrappedBannerCache.year ?? DateTime.now().year;
    await WrappedBannerCache.markSeen(year);
    if (!mounted) return;
    setState(() => _hidden = true);
  }

  Future<void> _open() async {
    final year = WrappedBannerCache.year ?? DateTime.now().year;
    await NavigationHelper.push(context, WrappedScreen(year: year));
    // Плавно прячем после просмотра: экран всё равно доступен из статистики.
    await _dismiss();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeInOutCubic,
      alignment: Alignment.topCenter,
      child: _hidden ? const SizedBox(width: double.infinity) : _buildCard(context),
    );
  }

  Widget _buildCard(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final year = WrappedBannerCache.year ?? DateTime.now().year;
    final hasPersona = (WrappedBannerCache.nickname ?? '').trim().isNotEmpty;
    final colors = WrappedBannerCache.colors;
    final c1 = colors.isNotEmpty ? colors.first : const Color(0xFF1DB954);
    final c2 = colors.length > 1 ? colors[1] : const Color(0xFF0D47A1);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: _open,
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [c1, c2],
              ),
              boxShadow: [
                BoxShadow(
                  color: c1.withValues(alpha: 0.32),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
              child: Row(
                children: [
                  Container(
                    width: 58,
                    height: 58,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: 0.18),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Text(
                      WrappedBannerCache.emoji,
                      style: const TextStyle(fontSize: 28),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '$year',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.5,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              l10n.wrappedBannerLabel,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.9),
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 7),
                        Text(
                          hasPersona
                              ? WrappedBannerCache.nickname!
                              : l10n.wrappedSummaryTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          hasPersona &&
                                  (WrappedBannerCache.description ?? '')
                                      .trim()
                                      .isNotEmpty
                              ? WrappedBannerCache.description!
                              : l10n.wrappedBannerFallback,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.85),
                            fontSize: 12,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.play_arrow_rounded, size: 16, color: c2),
                        const SizedBox(width: 2),
                        Text(
                          l10n.wrappedBannerCta,
                          style: TextStyle(
                            color: c2,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  // Одноразовость: убрать карточку до просмотра.
                  IconButton(
                    onPressed: _dismiss,
                    tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: Colors.white.withValues(alpha: 0.85),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
