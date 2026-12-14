import 'package:flutter/material.dart';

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
}

/// Промо-карточка итогов года в библиотеке: прозвище из Brain, градиент
/// альтер-эго и переход на экран Wrapped.
class WrappedBanner extends StatelessWidget {
  const WrappedBanner({super.key});

  @override
  Widget build(BuildContext context) {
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
          onTap: () => NavigationHelper.push(
            context,
            WrappedScreen(year: WrappedBannerCache.year ?? year),
          ),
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
              padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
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
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
