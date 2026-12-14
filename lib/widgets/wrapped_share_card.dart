import 'dart:io';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

/// Карточка для «Поделиться» из экрана итогов года.
///
/// Рисуется вне видимой области, снимается в PNG и уходит в системный
/// share-sheet. Формат — вертикальный, под сторис: градиент, крупный
/// заголовок, опциональная обложка и подпись KumaFlow.
/// Иконка вместо эмодзи: эмодзи рисуются системным шрифтом, на каждом
/// устройстве выглядят по-своему и ломают «дизайнерский» вид карточки.
/// Сервер/персона всё ещё присылают эмодзи — просто мапим их в Material.
IconData wrappedIconFor(String emoji) {
  switch (emoji) {
    case '🎤':
      return Icons.mic_rounded;
    case '🎧':
      return Icons.headphones_rounded;
    case '🎼':
      return Icons.library_music_rounded;
    case '🎸':
      return Icons.music_note_rounded;
    case '🎷':
      return Icons.queue_music_rounded;
    case '🎻':
      return Icons.piano_rounded;
    case '🕺':
    case '💃':
      return Icons.nightlife_rounded;
    case '📅':
      return Icons.calendar_month_rounded;
    case '💬':
      return Icons.format_quote_rounded;
    case '📊':
      return Icons.equalizer_rounded;
    case '🌙':
      return Icons.nightlight_round;
    case '🌿':
      return Icons.eco_rounded;
    case '🌴':
      return Icons.beach_access_rounded;
    case '✨':
      return Icons.auto_awesome_rounded;
    default:
      return Icons.graphic_eq_rounded;
  }
}

class WrappedShareCard extends StatelessWidget {
  final int year;
  final String label;
  final String headline;
  final String? subline;
  final String emoji;
  final List<Color> colors;

  /// Обложка артиста/трека (Brain `/api/covers/...` или Subsonic).
  final String? imageUrl;
  final String footer;

  const WrappedShareCard({
    super.key,
    required this.year,
    required this.label,
    required this.headline,
    required this.emoji,
    required this.colors,
    required this.footer,
    this.subline,
    this.imageUrl,
  });

  @override
  Widget build(BuildContext context) {
    final c1 = colors.isNotEmpty ? colors.first : const Color(0xFF1DB954);
    final c2 = colors.length > 1 ? colors[1] : const Color(0xFF0D47A1);
    return Container(
      width: 720,
      height: 1160,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c1, c2],
        ),
      ),
      child: Stack(
        children: [
          // Мягкие блики, чтобы фон не выглядел плоским.
          Positioned(
            top: -140,
            right: -120,
            child: _blob(420, Colors.white.withValues(alpha: 0.18)),
          ),
          Positioned(
            bottom: -180,
            left: -140,
            child: _blob(460, Colors.black.withValues(alpha: 0.22)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(48, 52, 48, 44),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(Icons.graphic_eq_rounded,
                          color: Colors.white, size: 20),
                    ),
                    const SizedBox(width: 10),
                    const Text(
                      'KumaFlow',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '$year',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.85),
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 56),
                Text(
                  label.toUpperCase(),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.9),
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 3,
                    // Явно: не наследовать подчёркивание из темы/оверлея —
                    // иначе в PNG пробелы выглядят как «_».
                    decoration: TextDecoration.none,
                  ),
                ),
                const SizedBox(height: 20),
                if (imageUrl != null && imageUrl!.isNotEmpty) ...[
                  Center(
                    child: Container(
                      width: 400,
                      height: 400,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(32),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.35),
                            blurRadius: 48,
                            offset: const Offset(0, 20),
                          ),
                        ],
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: CachedNetworkImage(
                        imageUrl: imageUrl!,
                        fit: BoxFit.cover,
                        placeholder: (_, __) => Container(
                          color: Colors.white.withValues(alpha: 0.12),
                          child: const Icon(Icons.album_rounded,
                              color: Colors.white54, size: 120),
                        ),
                        errorWidget: (_, __, ___) => Container(
                          color: Colors.white.withValues(alpha: 0.12),
                          child: const Icon(Icons.album_rounded,
                              color: Colors.white54, size: 120),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 36),
                ] else ...[
                  // Значок в стеклянном круге вместо эмодзи: одинаково на
                  // всех платформах и читается как «дизайн», а не как «смайл».
                  Center(
                    child: Container(
                      width: 200,
                      height: 200,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(alpha: 0.16),
                        border: Border.all(
                            color: Colors.white.withValues(alpha: 0.28),
                            width: 2),
                      ),
                      child: Icon(
                        wrappedIconFor(emoji),
                        size: 108,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(height: 28),
                ],
                Text(
                  headline,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 54,
                    fontWeight: FontWeight.w900,
                    height: 1.05,
                    decoration: TextDecoration.none,
                  ),
                ),
                if (subline != null && subline!.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  Text(
                    subline!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.86),
                      fontSize: 22,
                      height: 1.35,
                      decoration: TextDecoration.none,
                    ),
                  ),
                ],
                const Spacer(),
                Container(height: 1, color: Colors.white.withValues(alpha: 0.22)),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Text(
                      footer,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.8),
                        fontSize: 15,
                        letterSpacing: 0.6,
                        decoration: TextDecoration.none,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '#KumaFlowWrapped',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.55),
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        decoration: TextDecoration.none,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _blob(double size, Color color) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [color, color.withValues(alpha: 0)],
        ),
      ),
    );
  }
}

/// Снимает карточку в PNG и отдаёт её в системный share-sheet.
class WrappedShareService {
  WrappedShareService._();

  static Future<bool> share({
    required BuildContext context,
    required Widget card,
    required String text,
    required String subject,
    String? precacheUrl,
  }) async {
    final boundaryKey = GlobalKey();
    OverlayEntry? entry;
    try {
      final overlay = Overlay.of(context, rootOverlay: true);
      if (precacheUrl != null && precacheUrl.isNotEmpty) {
        try {
          await precacheImage(
            CachedNetworkImageProvider(precacheUrl),
            context,
          );
        } catch (_) {
          // Без обложки карточка всё равно валидна.
        }
      }
      entry = OverlayEntry(
        builder: (_) => Positioned(
          left: -2600,
          top: 0,
          child: IgnorePointer(
            child: RepaintBoundary(key: boundaryKey, child: card),
          ),
        ),
      );
      overlay.insert(entry);
      // Даём кадру отрисоваться, иначе boundary ещё не имеет слоя.
      await Future<void>.delayed(const Duration(milliseconds: 260));
      final boundary = boundaryKey.currentContext?.findRenderObject()
          as RenderRepaintBoundary?;
      if (boundary == null) return false;
      final ui.Image image = await boundary.toImage(pixelRatio: 2.0);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) return false;
      final file = File(
        '${Directory.systemTemp.path}/kumaflow_wrapped_'
        '${DateTime.now().millisecondsSinceEpoch}.png',
      );
      await file.writeAsBytes(data.buffer.asUint8List(), flush: true);

      final params = (await file.length()) > 1000
          ? ShareParams(
              files: [XFile(file.path, mimeType: 'image/png')],
              text: text,
              subject: subject,
            )
          : ShareParams(text: text, subject: subject);
      await SharePlus.instance.share(params);
      HapticFeedback.lightImpact();
      return true;
    } catch (e) {
      debugPrint('WrappedShareService.share failed: $e');
      return false;
    } finally {
      entry?.remove();
    }
  }
}
