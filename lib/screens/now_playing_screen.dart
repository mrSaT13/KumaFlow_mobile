import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter/cupertino.dart' hide RepeatMode;
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:shimmer/shimmer.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:palette_generator/palette_generator.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../l10n/app_localizations.dart';
import '../models/song.dart';
import '../models/radio_station.dart';
import '../services/audiobookshelf_service.dart';
import '../providers/player_provider.dart';
import '../providers/library_provider.dart';
import '../providers/auth_provider.dart';
import '../services/subsonic_service.dart';
import '../services/storage_service.dart';
import '../services/offline_service.dart';
import '../services/safe_image_cache_manager.dart';
import '../services/player_ui_settings_service.dart';
import '../widgets/star_rating_widget.dart';
import '../theme/app_theme.dart';
import 'yandex_music_player_screen.dart';
import 'player_styles/spotify_player_screen.dart';
import 'player_styles/apple_player_screen.dart';
import 'player_styles/vinyl_player_screen.dart';
import 'player_styles/neon_player_screen.dart';
import 'player_styles/youtube_player_screen.dart';
import 'player_styles/kumaflow_new_player_screen.dart';
import '../utils/navigation_helper.dart';
import '../utils/screen_helper.dart';
import '../main.dart' show navigatorKey;
import '../widgets/synced_lyrics_view.dart';
import '../widgets/compact_lyrics_view.dart';
import 'album_screen.dart';
import 'equalizer_screen.dart';
import '../widgets/multi_artist_widget.dart';
import '../widgets/album_artwork.dart' show isLocalFilePath;
import '../widgets/themed_now_playing_elements.dart';
import '../widgets/kion_player_controls.dart';
import '../widgets/kion_queue_sheet.dart';
import '../widgets/kion_similar_tracks_sheet.dart';
import '../widgets/kion_speed_sheet.dart';
import '../widgets/cast_device_picker.dart';
import '../widgets/song_share_card.dart';
import 'clip_stage_screen.dart';
import 'car_mode_screen.dart';

const _kCarouselGap = 40.0;

class NowPlayingScreen extends StatefulWidget {
  const NowPlayingScreen({super.key});

  @override
  State<NowPlayingScreen> createState() => _NowPlayingScreenState();
}

class _NowPlayingScreenState extends State<NowPlayingScreen>
    with TickerProviderStateMixin {
  String? _cachedImageUrl;
  String? _cachedThumbnailUrl;
  String? _cachedCoverArtId;
  bool _showLyricsInternal = false;
  bool get _showLyrics => _showLyricsInternal;
  set _showLyrics(bool value) {
    if (_showLyricsInternal == value) return;
    _showLyricsInternal = value;
    _updateWakelock();
  }

  Future<void> _updateWakelock() async {
    if (kIsWeb) return;
    try {
      if (_showLyricsInternal) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (e) {
      debugPrint('Failed to update wake lock: $e');
    }
  }

  double _dragOffset = 0.0;
  bool _isDragging = false;
  static const double _dismissThreshold = 150.0;
  static const double _maxDragDistance = 400.0;

  double get _morphProgress => (_dragOffset / _maxDragDistance).clamp(0.0, 1.0);
  double get _scale => 1.0 - (_morphProgress * 0.15);

  // Клякса над шевроном: Clip.antiAlias + borderRadius 32 на прозрачном Material
  // смешивал AA-край с чёрным barrierColor → чёрное пятно. Отключаем скругление
  // полностью (0) и убираем clip в обоих билдерах; фон теперь ColoredBox black.
  double get _borderRadius => 0.0;

  double _horizontalDragOffset = 0.0;
  bool _isHorizontalDragging = false;
  Song? _previewSong;
  bool _isSwipeAnimating = false;
  bool _hasTriggeredHaptic = false;
  double _currentArtworkSize = 0.0;
  late AnimationController _swipeAnimationController;
  static const double _swipeThreshold = 80.0;
  static const double _swipeVelocityThreshold = 600.0;

  double get _swipeProgress =>
      (_horizontalDragOffset.abs() / _swipeThreshold).clamp(0.0, 1.0);

  @override
  void initState() {
    super.initState();
    _swipeAnimationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
  }

  @override
  void dispose() {
    _swipeAnimationController.dispose();
    if (_showLyricsInternal && !kIsWeb) {
      unawaited(WakelockPlus.disable());
    }
    super.dispose();
  }

  void _onVerticalDragStart(DragStartDetails details) {
    _isDragging = true;
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (!_isDragging) return;
    setState(() {
      _dragOffset = _dragOffset + details.delta.dy;
    });
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (!_isDragging) return;
    _isDragging = false;

    final velocity = details.primaryVelocity ?? 0;
    final dragDistance = _dragOffset.abs();

    // Swipe DOWN → close player
    if (_dragOffset > _dismissThreshold || velocity > 800) {
      Navigator.pop(context);
    }
    // Swipe UP → show KION-style queue sheet
    else if (_isSwipeUpForQueueEnabled &&
        (velocity < -800 || dragDistance > 120)) {
      _showKionQueueSheet(context);
      // Reset drag offset after showing queue
      setState(() {
        _dragOffset = 0.0;
      });
    }
    // Small drag → spring back
    else {
      setState(() {
        _dragOffset = 0.0;
      });
    }
  }

  void _showKionQueueSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      isDismissible: true,
      enableDrag: true,
      backgroundColor: Colors.transparent,
      barrierLabel: 'Queue',
      builder: (_) => const KionQueueSheet(),
    );
  }

  void _showSimilarTracksSheet(BuildContext context) {
    final provider = context.read<PlayerProvider>();
    final song = provider.currentSong;
    if (song == null) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => KionSimilarTracksSheet(currentSong: song),
    );
  }

  bool get _isSwipeUpForQueueEnabled {
    try {
      return PlayerUiSettingsService().getSwipeUpForQueue();
    } catch (_) {
      return true;
    }
  }

  void _onHorizontalDragStart(DragStartDetails details) {
    if (_showLyrics || _isSwipeAnimating) return;

    if (!kIsWeb && Platform.isAndroid) {
      final mediaQuery = MediaQuery.of(context);
      final sysInsets = mediaQuery.systemGestureInsets;
      final screenWidth = mediaQuery.size.width;
      const kEdgeBuffer = 8.0;
      final dx = details.globalPosition.dx;
      final inLeftZone = dx < sysInsets.left + kEdgeBuffer;
      final inRightZone = dx > screenWidth - sysInsets.right - kEdgeBuffer;
      if (inLeftZone || inRightZone) return;
    }

    _isHorizontalDragging = true;
    _hasTriggeredHaptic = false;
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    if (!_isHorizontalDragging || _showLyrics) return;
    setState(() {
      _horizontalDragOffset += details.delta.dx;
      _updatePreviewSong();
    });
    if (_previewSong != null && _swipeProgress >= 1.0 && !_hasTriggeredHaptic) {
      _hasTriggeredHaptic = true;
      HapticFeedback.lightImpact();
    }
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    if (!_isHorizontalDragging) return;
    _isHorizontalDragging = false;

    final velocity = details.primaryVelocity ?? 0;
    final provider = context.read<PlayerProvider>();

    final shouldSkipNext = (_horizontalDragOffset < -_swipeThreshold ||
            velocity < -_swipeVelocityThreshold) &&
        provider.hasNext;
    final shouldSkipPrevious = (_horizontalDragOffset > _swipeThreshold ||
            velocity > _swipeVelocityThreshold) &&
        provider.hasPrevious;

    if (shouldSkipNext || shouldSkipPrevious) {
      final targetIndex = shouldSkipNext
          ? provider.currentIndex + 1
          : provider.currentIndex - 1;
      _animateSwipeCompletion(
        goNext: shouldSkipNext,
        targetIndex: targetIndex,
        provider: provider,
        flingVelocity: velocity.abs(),
      );
    } else {
      _animateSwipeSpringBack();
    }
  }

  void _animateSwipeCompletion({
    required bool goNext,
    required int targetIndex,
    required PlayerProvider provider,
    required double flingVelocity,
  }) {
    _isSwipeAnimating = true;
    final startOffset = _horizontalDragOffset;
    // Animate exactly so preview lands at center (size + gap)
    final targetDistance = _currentArtworkSize + _kCarouselGap;
    final endOffset = goNext ? -targetDistance : targetDistance;
    final distance = (endOffset - startOffset).abs();

    // Match fling velocity: duration = distance / velocity, clamped
    final speed = flingVelocity.clamp(600.0, 3000.0);
    final durationMs = (distance / speed * 1000).round().clamp(120, 350);

    _swipeAnimationController.duration = Duration(milliseconds: durationMs);
    _swipeAnimationController.reset();
    final animation = Tween<double>(begin: startOffset, end: endOffset).animate(
      CurvedAnimation(parent: _swipeAnimationController, curve: Curves.easeOut),
    );

    void listener() {
      if (!mounted) return;
      setState(() {
        _horizontalDragOffset = animation.value;
      });
    }

    animation.addListener(listener);

    _swipeAnimationController.forward().then((_) {
      animation.removeListener(listener);
      if (!mounted) return;
      setState(() {
        _horizontalDragOffset = 0.0;
        _previewSong = null;
        _isSwipeAnimating = false;
      });
      provider.skipToIndex(targetIndex);
    });
  }

  void _animateSwipeSpringBack() {
    _isSwipeAnimating = true;
    final startOffset = _horizontalDragOffset;
    final distance = startOffset.abs();

    // Proportional duration: short snap-back for small drags
    final durationMs = (distance / 400 * 250).round().clamp(120, 300);

    _swipeAnimationController.duration = Duration(milliseconds: durationMs);
    _swipeAnimationController.reset();
    final animation = Tween<double>(begin: startOffset, end: 0.0).animate(
      CurvedAnimation(
        parent: _swipeAnimationController,
        curve: Curves.easeOutQuad,
      ),
    );

    void listener() {
      if (!mounted) return;
      setState(() {
        _horizontalDragOffset = animation.value;
      });
    }

    animation.addListener(listener);

    _swipeAnimationController.forward().then((_) {
      animation.removeListener(listener);
      if (!mounted) return;
      setState(() {
        _previewSong = null;
        _isSwipeAnimating = false;
      });
    });
  }

  void _updatePreviewSong() {
    final provider = context.read<PlayerProvider>();
    final queue = provider.queue;
    final currentIndex = provider.currentIndex;

    if (_horizontalDragOffset > 0 && currentIndex > 0) {
      _previewSong = queue[currentIndex - 1];
    } else if (_horizontalDragOffset < 0 && currentIndex < queue.length - 1) {
      _previewSong = queue[currentIndex + 1];
    } else {
      _previewSong = null;
    }
  }

  bool _isHttpCover(String? s) =>
      s != null && (s.startsWith('http://') || s.startsWith('https://'));
  String? _getPreviewArtworkUrl(Song? song) {
    if (song == null) return null;
    if (song.coverArt == null) return null;

    if (_isHttpCover(song.coverArt)) return song.coverArt;
    if (isLocalFilePath(song.coverArt)) {
      return song.coverArt;
    }
    if (song.coverArt!.startsWith('abs:')) {
      return AudiobookshelfService()
          .getCoverUrl(song.coverArt!.substring(4), width: 600);
    }

    final subsonicService = Provider.of<SubsonicService>(
      context,
      listen: false,
    );
    return subsonicService.getCoverArtUrl(song.coverArt!, size: 600);
  }

  String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  Widget _buildLandscapeLayout(
    BuildContext context,
    Song song,
    double screenWidth,
    double screenHeight,
    Duration animDuration,
    Curve animCurve,
  ) {
    final artworkLandMin = screenHeight < 280 ? 80.0 : 120.0;
    final artworkLandMax = (screenWidth * 0.40).clamp(artworkLandMin, 500.0);
    final artworkSize = (screenHeight * 0.75).clamp(
      artworkLandMin,
      artworkLandMax,
    );
    _currentArtworkSize = artworkSize;

    return Row(
      children: [
        Expanded(
          flex: 4,
          child: Center(
            child: AnimatedContainer(
              duration: animDuration,
              curve: animCurve,
              transform: Matrix4.identity()
                ..setTranslationRaw(0.0, -_morphProgress * 10, 0.0)
                ..scaleByDouble(
                  1.0 + _morphProgress * 0.03,
                  1.0 + _morphProgress * 0.03,
                  1.0,
                  1.0,
                ),
              transformAlignment: Alignment.center,
              child: GestureDetector(
                onTap: () {
                  setState(() {
                    _showLyrics = true;
                  });
                },
                child: _SwipeableAlbumArtwork(
                  currentImageUrl: _cachedImageUrl ?? '',
                  currentThumbnailUrl: _cachedThumbnailUrl,
                  previewImageUrl: _getPreviewArtworkUrl(_previewSong),
                  hasPreviewSong: _previewSong != null,
                  size: artworkSize,
                  swipeProgress: _swipeProgress,
                  horizontalDragOffset: _horizontalDragOffset,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          flex: 5,
          child: _showLyrics
              ? Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: _PlayerHeader(
                        albumName: song.album ??
                            AppLocalizations.of(context)!.unknownAlbum,
                        albumId: song.albumId,
                        showLyricsButton: true,
                        isLyricsActive: _showLyrics,
                        onLyricsPressed: () {
                          setState(() {
                            _showLyrics = !_showLyrics;
                          });
                        },
                      ),
                    ),
                    Expanded(
                      child: CompactLyricsView(
                        key: ValueKey(song.id),
                        song: song,
                        onClose: () {
                          setState(() {
                            _showLyrics = false;
                          });
                        },
                      ),
                    ),
                  ],
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AnimatedOpacity(
                        duration: animDuration,
                        opacity: (1.0 - _morphProgress * 1.5).clamp(0.0, 1.0),
                        child: _PlayerHeader(
                          albumName: song.album ??
                              AppLocalizations.of(context)!.unknownAlbum,
                          albumId: song.albumId,
                          showLyricsButton: true,
                          isLyricsActive: _showLyrics,
                          onLyricsPressed: () {
                            setState(() {
                              _showLyrics = !_showLyrics;
                            });
                          },
                        ),
                      ),
                      const SizedBox(height: 16),
                      AnimatedOpacity(
                        duration: animDuration,
                        opacity: (1.0 - _morphProgress * 1.2).clamp(0.0, 1.0),
                        child: AnimatedContainer(
                          duration: animDuration,
                          curve: animCurve,
                          transform: Matrix4.identity()
                            ..setTranslationRaw(0, _morphProgress * 15, 0),
                          child: _PlayerControls(
                            formatDuration: _formatDuration,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final storageService = Provider.of<StorageService>(context, listen: false);
    return FutureBuilder<String>(
      future: storageService.getPlayerStyle(),
      builder: (context, snapshot) {
        final style = snapshot.data ?? 'default';
        switch (style) {
          case 'yandex':
            return const YandexMusicPlayerScreen();
          case 'spotify':
            return const SpotifyPlayerScreen();
          case 'apple':
            return const ApplePlayerScreen();
          case 'vinyl':
            return const VinylPlayerScreen();
          case 'neon':
            return const NeonPlayerScreen();
          case 'youtube':
            return const YoutubePlayerScreen();
          case 'kumaflow_new':
            return const KumaflowNewPlayerScreen();
          case 'deezer':
            // Deezer uses neon-like purple gradient
            return const NeonPlayerScreen();
          case 'soundcloud':
            // SoundCloud maps to vinyl orange
            return const VinylPlayerScreen();
          default:
            return _buildOriginalPlayer(context);
        }
      },
    );
  }

  Widget _buildOriginalPlayer(BuildContext context) {
    return Selector<PlayerProvider, (Song?, RadioStation?, bool)>(
      selector: (_, provider) => (
        provider.currentSong,
        provider.currentRadioStation,
        provider.isPlayingRadio,
      ),
      builder: (context, data, _) {
        final (song, radioStation, isPlayingRadio) = data;

        if (isPlayingRadio && radioStation != null) {
          return _buildRadioPlayer(context, radioStation);
        }

        if (song == null) {
          return Scaffold(
            backgroundColor: Colors.transparent,
            body: Center(
              child: Text(AppLocalizations.of(context)!.noSongPlaying),
            ),
          );
        }

        if (_cachedCoverArtId != song.coverArt) {
          _cachedCoverArtId = song.coverArt;
          // Офлайн-приоритет: скачанная cover_*.jpg вместо сетевого 1200
          // (1200 почти никогда не прогрет, в офлайне давал пустой экран).
          String? localCover;
          try {
            localCover = OfflineService().getLocalCoverForSong(
              albumId: song.albumId,
              coverArt: song.coverArt,
              trackId: song.id,
            );
          } catch (_) {}
          if (localCover != null) {
            _cachedImageUrl = localCover;
            _cachedThumbnailUrl = localCover;
          } else if (_isHttpCover(song.coverArt)) {
            _cachedImageUrl = song.coverArt;
            _cachedThumbnailUrl = song.coverArt;
          } else if (isLocalFilePath(song.coverArt)) {
            _cachedImageUrl = song.coverArt;
            _cachedThumbnailUrl = song.coverArt;
          } else if (song.coverArt != null &&
              song.coverArt!.startsWith('abs:')) {
            final absUrl = AudiobookshelfService()
                .getCoverUrl(song.coverArt!.substring(4), width: 600);
            _cachedImageUrl = absUrl;
            _cachedThumbnailUrl = absUrl;
          } else if (song.coverArt == null || song.coverArt!.isEmpty) {
            _cachedImageUrl = '';
            _cachedThumbnailUrl = '';
          } else {
            final subsonicService = Provider.of<SubsonicService>(
              context,
              listen: false,
            );
            _cachedImageUrl = subsonicService.getCoverArtUrl(
              song.coverArt,
              size: 1200,
            );
            _cachedThumbnailUrl = subsonicService.getCoverArtUrl(
              song.coverArt,
              size: 200,
            );
          }
        }

        final animDuration =
            _isDragging ? Duration.zero : const Duration(milliseconds: 300);
        final animCurve = Curves.easeOutCubic;

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.deferToChild,
            onTap: () {
              // Tap on NowPlaying when queue sheet is open should dismiss only the sheet, never the player itself.
              final route = ModalRoute.of(context);
              if (route != null && !route.isCurrent) {
                try {
                  Navigator.of(context).pop();
                } catch (_) {}
              }
            },
            onVerticalDragStart: _showLyrics ? null : _onVerticalDragStart,
            onVerticalDragUpdate: _showLyrics ? null : _onVerticalDragUpdate,
            onVerticalDragEnd: _showLyrics ? null : _onVerticalDragEnd,
            onHorizontalDragStart: _showLyrics ? null : _onHorizontalDragStart,
            onHorizontalDragUpdate:
                _showLyrics ? null : _onHorizontalDragUpdate,
            onHorizontalDragEnd: _showLyrics ? null : _onHorizontalDragEnd,
            child: ColoredBox(
              color: Colors.black,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedContainer(
                    duration: animDuration,
                    curve: animCurve,
                    transform: Matrix4.identity()
                      ..translateByDouble(0.0, _dragOffset, 0.0, 1.0)
                      ..scaleByDouble(_scale, _scale, 1.0, 1.0),
                    transformAlignment: Alignment.topCenter,
                    child: AnimatedContainer(
                      duration: animDuration,
                      curve: animCurve,
                      decoration: const BoxDecoration(),
                      clipBehavior: Clip.none,
                      child: Scaffold(
                        backgroundColor: Colors.transparent,
                        extendBodyBehindAppBar: true,
                        extendBody: true,
                        body: Stack(
                          fit: StackFit.expand,
                          children: [
                            _DynamicBackground(
                              imageUrl: _cachedImageUrl ?? '',
                            ),
                            IgnorePointer(
                              ignoring: _showLyrics,
                              child: AnimatedOpacity(
                                opacity: _showLyrics ? 0.12 : 1.0,
                                duration: const Duration(milliseconds: 400),
                                curve: Curves.easeOutCubic,
                                child: SafeArea(
                                  child: LayoutBuilder(
                                    builder: (context, constraints) {
                                      final screenHeight =
                                          constraints.maxHeight;
                                      final screenWidth = constraints.maxWidth;

                                      final isLandscape =
                                          screenWidth > screenHeight;

                                      if (isLandscape) {
                                        return _buildLandscapeLayout(
                                          context,
                                          song,
                                          screenWidth,
                                          screenHeight,
                                          animDuration,
                                          animCurve,
                                        );
                                      }

                                      // Clamp artwork safely: ensure max >= min so
                                      // clamp() never throws on small screens
                                      // (e.g. Sony NW-A306 Walkman ~240x400 dp).
                                      final artworkMinSize =
                                          screenHeight < 400 ? 80.0 : 120.0;
                                      final artworkMaxSize =
                                          (screenHeight * 0.38)
                                              .clamp(artworkMinSize, 400.0);
                                      final artworkSize =
                                          (screenWidth * 0.80).clamp(
                                        artworkMinSize,
                                        artworkMaxSize,
                                      );
                                      _currentArtworkSize = artworkSize;

                                      final controlsHeight =
                                          screenHeight < 420 ? 180.0 : 250.0;
                                      final headerHeight =
                                          screenHeight < 420 ? 44.0 : 56.0;

                                      final availableSpace = screenHeight -
                                          headerHeight -
                                          artworkSize -
                                          controlsHeight;

                                      final topSpacing = (availableSpace * 0.35)
                                          .clamp(8.0, 60.0);
                                      final middleSpacing =
                                          (availableSpace * 0.45)
                                              .clamp(12.0, 50.0);
                                      final bottomSpacing =
                                          (availableSpace * 0.20)
                                              .clamp(4.0, 30.0);

                                      return SingleChildScrollView(
                                        physics:
                                            const NeverScrollableScrollPhysics(),
                                        child: ConstrainedBox(
                                          constraints: BoxConstraints(
                                            minHeight: screenHeight,
                                          ),
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.spaceBetween,
                                            children: [
                                              AnimatedOpacity(
                                                duration: animDuration,
                                                opacity:
                                                    (1.0 - _morphProgress * 1.5)
                                                        .clamp(0.0, 1.0),
                                                child: _PlayerHeader(
                                                  albumName: song.album ??
                                                      AppLocalizations.of(
                                                              context)!
                                                          .unknownAlbum,
                                                  albumId: song.albumId,
                                                  showLyricsButton: true,
                                                  isLyricsActive: _showLyrics,
                                                  onLyricsPressed: () {
                                                    setState(() {
                                                      _showLyrics =
                                                          !_showLyrics;
                                                    });
                                                  },
                                                ),
                                              ),
                                              SizedBox(height: topSpacing),
                                              AnimatedContainer(
                                                duration: animDuration,
                                                curve: animCurve,
                                                transform: Matrix4.identity()
                                                  ..translateByDouble(
                                                    0.0,
                                                    -_morphProgress * 20,
                                                    0.0,
                                                    1.0,
                                                  )
                                                  ..scaleByDouble(
                                                    1.0 + _morphProgress * 0.05,
                                                    1.0 + _morphProgress * 0.05,
                                                    1.0,
                                                    1.0,
                                                  ),
                                                transformAlignment:
                                                    Alignment.center,
                                                child: GestureDetector(
                                                  onTap: () {
                                                    setState(() {
                                                      _showLyrics = true;
                                                    });
                                                  },
                                                  child: _SwipeableAlbumArtwork(
                                                    currentImageUrl:
                                                        _cachedImageUrl ?? '',
                                                    currentThumbnailUrl:
                                                        _cachedThumbnailUrl,
                                                    previewImageUrl:
                                                        _getPreviewArtworkUrl(
                                                      _previewSong,
                                                    ),
                                                    hasPreviewSong:
                                                        _previewSong != null,
                                                    size: artworkSize,
                                                    swipeProgress:
                                                        _swipeProgress,
                                                    horizontalDragOffset:
                                                        _horizontalDragOffset,
                                                  ),
                                                ),
                                              ),
                                              SizedBox(height: middleSpacing),
                                              AnimatedOpacity(
                                                duration: animDuration,
                                                opacity:
                                                    (1.0 - _morphProgress * 1.2)
                                                        .clamp(0.0, 1.0),
                                                child: AnimatedContainer(
                                                  duration: animDuration,
                                                  curve: animCurve,
                                                  transform: Matrix4.identity()
                                                    ..translateByDouble(
                                                      0.0,
                                                      _morphProgress * 30,
                                                      0.0,
                                                      1.0,
                                                    ),
                                                  child: _PlayerControls(
                                                    formatDuration:
                                                        _formatDuration,
                                                  ),
                                                ),
                                              ),
                                              SizedBox(height: bottomSpacing),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ),
                            ),
                            AnimatedSwitcher(
                              duration: const Duration(milliseconds: 450),
                              switchInCurve: Curves.easeOutCubic,
                              switchOutCurve: Curves.easeInCubic,
                              transitionBuilder: (child, animation) {
                                final isEntering = animation.status ==
                                        AnimationStatus.forward ||
                                    animation.status ==
                                        AnimationStatus.completed;
                                final slideAnimation = Tween<Offset>(
                                  begin: const Offset(0, 0.18),
                                  end: Offset.zero,
                                ).animate(
                                  CurvedAnimation(
                                    parent: animation,
                                    curve: isEntering
                                        ? Curves.easeOutCubic
                                        : Curves.easeInCubic,
                                  ),
                                );
                                return FadeTransition(
                                  opacity: animation,
                                  child: SlideTransition(
                                    position: slideAnimation,
                                    child: child,
                                  ),
                                );
                              },
                              child: _showLyrics
                                  ? SizedBox.expand(
                                      key: const ValueKey('lyrics'),
                                      child: SyncedLyricsView(
                                        song: song,
                                        imageUrl: _cachedImageUrl,
                                        onClose: () {
                                          setState(() {
                                            _showLyrics = false;
                                          });
                                        },
                                      ),
                                    )
                                  : const SizedBox.shrink(
                                      key: ValueKey('no-lyrics'),
                                    ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildRadioPlayer(BuildContext context, RadioStation station) {
    final animDuration =
        (_isDragging || _isHorizontalDragging || _isSwipeAnimating)
            ? Duration.zero
            : const Duration(milliseconds: 300);
    final animCurve = Curves.easeOutCubic;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
      child: GestureDetector(
        onVerticalDragStart: _onVerticalDragStart,
        onVerticalDragUpdate: _onVerticalDragUpdate,
        onVerticalDragEnd: _onVerticalDragEnd,
        child: ColoredBox(
          color: Colors.black,
          child: Stack(
            fit: StackFit.expand,
            children: [
              AnimatedContainer(
                duration: animDuration,
                curve: animCurve,
                transform: Matrix4.identity()
                  ..translateByDouble(0.0, _dragOffset, 0.0, 1.0)
                  ..scaleByDouble(_scale, _scale, 1.0, 1.0),
                transformAlignment: Alignment.topCenter,
                child: AnimatedContainer(
                  duration: animDuration,
                  curve: animCurve,
                  decoration: const BoxDecoration(),
                  clipBehavior: Clip.none,
                  child: Scaffold(
                    backgroundColor: Colors.transparent,
                    body: Container(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0xFF1a1a2e),
                            Color(0xFF16213e),
                            Color(0xFF0f0f23),
                          ],
                        ),
                      ),
                      child: SafeArea(
                        child: Column(
                          children: [
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  IconButton(
                                    onPressed: () => Navigator.pop(context),
                                    icon: const Icon(
                                      CupertinoIcons.chevron_down,
                                      color: Colors.white,
                                      size: 28,
                                    ),
                                  ),
                                  Column(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: AppTheme.appleMusicRed,
                                          borderRadius:
                                              BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          AppLocalizations.of(context)!.live,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 10,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        AppLocalizations.of(context)!
                                            .internetRadioUppercase,
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          letterSpacing: 0.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(width: 48),
                                ],
                              ),
                            ),
                            const Spacer(flex: 2),
                            Container(
                              width: ScreenHelper.isSmallScreen(context)
                                  ? 160
                                  : 200,
                              height: ScreenHelper.isSmallScreen(context)
                                  ? 160
                                  : 200,
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    Color(0xFFFF2D55),
                                    Color(0xFFFF6B35)
                                  ],
                                ),
                                borderRadius: BorderRadius.circular(24),
                                boxShadow: [
                                  BoxShadow(
                                    color: const Color(
                                      0xFFFF2D55,
                                    ).withValues(alpha: 0.4),
                                    blurRadius: 40,
                                    spreadRadius: 10,
                                  ),
                                ],
                              ),
                              child: Icon(
                                Icons.radio,
                                color: Colors.white,
                                size: ScreenHelper.radioIconSize(context),
                              ),
                            ),
                            const Spacer(),
                            Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal:
                                    ScreenHelper.playerHorizontalPadding(
                                        context),
                              ),
                              child: Text(
                                station.name,
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize:
                                      ScreenHelper.radioTitleFontSize(context),
                                  fontWeight: FontWeight.bold,
                                ),
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: AppTheme.appleMusicRed,
                                    shape: BoxShape.circle,
                                    boxShadow: [
                                      BoxShadow(
                                        color:
                                            AppTheme.appleMusicRed.withValues(
                                          alpha: 0.5,
                                        ),
                                        blurRadius: 8,
                                        spreadRadius: 2,
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  AppLocalizations.of(context)!.streamingLive,
                                  style: const TextStyle(
                                    color: Colors.white60,
                                    fontSize: 14,
                                  ),
                                ),
                              ],
                            ),
                            const Spacer(flex: 2),
                            Selector<PlayerProvider, bool>(
                              selector: (_, p) => p.isPlaying,
                              builder: (context, isPlaying, _) {
                                final provider = context.read<PlayerProvider>();
                                return GestureDetector(
                                  onTap: provider.togglePlayPause,
                                  child: Container(
                                    width: ScreenHelper.radioPlayButtonSize(
                                        context),
                                    height: ScreenHelper.radioPlayButtonSize(
                                        context),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      shape: BoxShape.circle,
                                      boxShadow: [
                                        BoxShadow(
                                          color: Colors.white.withValues(
                                            alpha: 0.3,
                                          ),
                                          blurRadius: 20,
                                          spreadRadius: 5,
                                        ),
                                      ],
                                    ),
                                    child: Icon(
                                      isPlaying
                                          ? Icons.pause_rounded
                                          : Icons.play_arrow_rounded,
                                      color: Colors.black,
                                      size: ScreenHelper.radioPlayIconSize(
                                          context),
                                    ),
                                  ),
                                );
                              },
                            ),
                            const SizedBox(height: 16),
                            TextButton.icon(
                              onPressed: () {
                                context.read<PlayerProvider>().stopRadio();
                                Navigator.pop(context);
                              },
                              icon: const Icon(
                                Icons.stop_rounded,
                                color: Colors.white60,
                              ),
                              label: Text(
                                AppLocalizations.of(context)!.stopRadio,
                                style: const TextStyle(color: Colors.white60),
                              ),
                            ),
                            const Spacer(),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Palette cache: avoids re-extracting colors for the same cover every rebuild.
// ─────────────────────────────────────────────────────────────────────────────
final _paletteCache = <String, List<Color>>{};

// Default fallback colors (Apple Music deep-dark aesthetic).
const _kDefaultMeshColors = [
  Color(0xFF1A0A2E),
  Color(0xFF0D1B3E),
  Color(0xFF0A1628),
  Color(0xFF160A2A),
];

Future<List<Color>> _extractPaletteColors(String imageUrl) async {
  if (_paletteCache.containsKey(imageUrl)) {
    return _paletteCache[imageUrl]!;
  }

  try {
    ImageProvider provider;
    if (isLocalFilePath(imageUrl)) {
      provider = FileImage(File(imageUrl));
    } else {
      provider = NetworkImage(imageUrl);
    }

    final generator = await PaletteGenerator.fromImageProvider(
      provider,
      size: const Size(112, 112),
      maximumColorCount: 8,
    );

    final colors = <Color>[];

    // Prioritise vibrant then muted swatches for a rich mesh.
    final candidates = [
      generator.vibrantColor,
      generator.darkVibrantColor,
      generator.mutedColor,
      generator.darkMutedColor,
      generator.lightVibrantColor,
      generator.lightMutedColor,
    ].whereType<PaletteColor>().map((s) => s.color).toList();

    if (candidates.isEmpty) {
      final top = generator.colors.take(6).toList();
      colors.addAll(top);
    } else {
      colors.addAll(candidates);
    }

    // Always ensure 4 colors for AnimatedMeshGradient.
    while (colors.length < 4) {
      colors.add(colors.isNotEmpty ? colors.last : const Color(0xFF1A0A2E));
    }

    final result = [
      colors[0].withValues(alpha: 1.0),
      colors[1 % colors.length].withValues(alpha: 1.0),
      colors[2 % colors.length].withValues(alpha: 1.0),
      colors[3 % colors.length].withValues(alpha: 1.0),
    ];

    _paletteCache[imageUrl] = result;

    // Keep cache bounded.
    if (_paletteCache.length > 20) {
      _paletteCache.remove(_paletteCache.keys.first);
    }

    return result;
  } catch (_) {
    return _kDefaultMeshColors;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// _DynamicBackground: Animated Mesh Gradient background extracted from artwork.
// ─────────────────────────────────────────────────────────────────────────────

class _DynamicBackground extends StatefulWidget {
  final String imageUrl;

  const _DynamicBackground({required this.imageUrl});

  @override
  State<_DynamicBackground> createState() => _DynamicBackgroundState();
}

class _DynamicBackgroundState extends State<_DynamicBackground> {
  List<Color> _meshColors = _kDefaultMeshColors;
  List<Color> _prevColors = _kDefaultMeshColors;

  @override
  void initState() {
    super.initState();
    _loadColors(widget.imageUrl);
  }

  @override
  void didUpdateWidget(_DynamicBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl) {
      _loadColors(widget.imageUrl);
    }
  }

  Future<void> _loadColors(String imageUrl) async {
    if (imageUrl.isEmpty) {
      if (mounted) {
        setState(() {
          _prevColors = _meshColors;
          _meshColors = _kDefaultMeshColors;
        });
      }
      return;
    }

    // Serve from cache immediately if available to avoid a flash.
    if (_paletteCache.containsKey(imageUrl)) {
      if (mounted) {
        setState(() {
          _prevColors = _meshColors;
          _meshColors = _paletteCache[imageUrl]!;
        });
      }
      return;
    }

    final colors = await _extractPaletteColors(imageUrl);
    if (mounted && imageUrl == widget.imageUrl) {
      setState(() {
        _prevColors = _meshColors;
        _meshColors = colors;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ThemeAwareBuilder(
      builder: (ctx, theme, isCustom) {
        if (isCustom) {
          final bgType = theme.background.type;
          if (bgType == 'solid') {
            return ColoredBox(color: theme.background.getColor(0));
          } else if (bgType == 'gradient') {
            return Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    theme.background.getColor(0),
                    theme.background.getColor(1),
                  ],
                ),
              ),
            );
          }
          // bgType == 'dynamic' falls through to default mesh below
        }

        return RepaintBoundary(
          child: TweenAnimationBuilder<List<Color>>(
            tween: _ColorListTween(begin: _prevColors, end: _meshColors),
            duration: const Duration(milliseconds: 900),
            builder: (context, colors, _) {
              return Stack(
                fit: StackFit.expand,
                children: [
                  // Smooth two-color gradient from album art
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color.lerp(colors[0], colors[3], 0.3)!,
                          Color.lerp(colors[1], colors[3], 0.6)!,
                        ],
                      ),
                    ),
                  ),
                  // Subtle darkening overlay
                  Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color.fromRGBO(0, 0, 0, 0.15),
                          Color.fromRGBO(0, 0, 0, 0.50),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}

// Smoothly interpolates between two color lists.
class _ColorListTween extends Tween<List<Color>> {
  _ColorListTween({required List<Color> begin, required List<Color> end})
      : super(begin: begin, end: end);

  @override
  List<Color> lerp(double t) {
    final b = begin!;
    final e = end!;
    return List.generate(
      b.length,
      (i) => Color.lerp(b[i], e[i], t)!,
    );
  }
}

// A single radial gradient color blob.
class _GradientBlob extends StatelessWidget {
  final Color color;
  final Alignment alignment;
  final double radius;

  const _GradientBlob({
    required this.color,
    required this.alignment,
    required this.radius,
  });

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: alignment,
      child: FractionallySizedBox(
        widthFactor: radius * 1.4,
        heightFactor: radius * 1.4,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(
              colors: [
                color.withValues(alpha: 0.85),
                color.withValues(alpha: 0.0),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlayerHeader extends StatelessWidget {
  final String albumName;
  final String? albumId;
  final bool showLyricsButton;
  final bool isLyricsActive;
  final VoidCallback? onLyricsPressed;

  const _PlayerHeader({
    required this.albumName,
    this.albumId,
    this.showLyricsButton = false,
    this.isLyricsActive = false,
    this.onLyricsPressed,
  });

  @override
  Widget build(BuildContext context) {
    // Временный дебаг: убираем любые фоны/радиусы вокруг шеврона — источник pill в скрине 14:07
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // Chevron down — без Container/BoxDecoration, чтобы исключить pill
          IconButton(
            onPressed: () => Navigator.pop(context),
            style: IconButton.styleFrom(
                backgroundColor: Colors.transparent,
                shadowColor: Colors.transparent,
                surfaceTintColor: Colors.transparent),
            icon: const Icon(
              CupertinoIcons.chevron_down,
              color: Colors.white,
              size: 28,
            ),
          ),
          // Center: "Now playing" + album name
          Expanded(
            child: GestureDetector(
              onTap: albumId != null
                  ? () {
                      // Pop player first, then navigate to album
                      Navigator.of(context).pop();
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        NavigationHelper.push(
                          navigatorKey.currentContext!,
                          AlbumScreen(albumId: albumId!),
                        );
                      });
                    }
                  : null,
              child: Column(
                children: [
                  Text(
                    AppLocalizations.of(context)!.playingFrom.toUpperCase(),
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.7),
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.5,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    albumName,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      decoration:
                          albumId != null ? TextDecoration.underline : null,
                      decorationColor: Colors.white.withValues(alpha: 0.5),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
          // Right: Cast + Queue
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                onPressed: () {
                  CastDevicePicker.show(context);
                },
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                icon: Icon(
                  CupertinoIcons.speaker_2,
                  color: Colors.white.withValues(alpha: 0.7),
                  size: 20,
                ),
              ),
              IconButton(
                onPressed: () => _showQueue(context),
                padding: const EdgeInsets.all(6),
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                icon: const Icon(
                  CupertinoIcons.list_bullet,
                  color: Colors.white,
                  size: 22,
                ),
              ),
              const SizedBox(width: 4),
            ],
          ),
        ],
      ),
    );
  }

  void _showSpeedDialog(BuildContext context) {
    final player = context.read<PlayerProvider>();
    final speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSt) => Container(
          decoration: BoxDecoration(
            color: AppTheme.darkSurface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
          ),
          child: SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(height: 8),
                  Container(
                    width: 36,
                    height: 5,
                    decoration: BoxDecoration(
                      color: AppTheme.darkDivider,
                      borderRadius: BorderRadius.circular(2.5),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    AppLocalizations.of(ctx)!.playbackSpeed,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ...speeds.map(
                    (s) => ListTile(
                      dense: true,
                      title: Text(
                        s == 1.0
                            ? AppLocalizations.of(ctx)!.normalSpeed
                            : '$s×',
                        style: TextStyle(
                          color: player.playbackSpeed == s
                              ? AppTheme.appleMusicRed
                              : Colors.white,
                          fontWeight: player.playbackSpeed == s
                              ? FontWeight.bold
                              : FontWeight.normal,
                        ),
                      ),
                      trailing: player.playbackSpeed == s
                          ? const Icon(
                              CupertinoIcons.checkmark,
                              color: AppTheme.appleMusicRed,
                              size: 16,
                            )
                          : null,
                      onTap: () {
                        player.setPlaybackSpeed(s);
                        setSt(() {});
                      },
                    ),
                  ),
                  const Divider(
                      color: AppTheme.darkDivider, indent: 16, endIndent: 16),
                  SwitchListTile(
                    dense: true,
                    title: Text(
                      AppLocalizations.of(ctx)!.preservePitch,
                      style: const TextStyle(color: Colors.white, fontSize: 15),
                    ),
                    subtitle: Text(
                      AppLocalizations.of(ctx)!.preservePitchSubtitle,
                      style:
                          const TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    value: player.pitchCorrection,
                    activeTrackColor: AppTheme.appleMusicRed,
                    thumbColor: WidgetStateProperty.resolveWith((states) {
                      if (states.contains(WidgetState.selected)) {
                        return AppTheme.appleMusicRed;
                      }
                      return null;
                    }),
                    onChanged: (_) {
                      player.togglePitchCorrection();
                      setSt(() {});
                    },
                  ),
                  if (!player.pitchCorrection) ...[
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            AppLocalizations.of(ctx)!.pitch,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 15),
                          ),
                          Text(
                            '${player.pitch.toStringAsFixed(2)}×',
                            style: const TextStyle(
                              color: AppTheme.appleMusicRed,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Slider(
                      value: player.pitch,
                      min: 0.5,
                      max: 2.0,
                      divisions: 30,
                      activeColor: AppTheme.appleMusicRed,
                      inactiveColor: AppTheme.darkDivider,
                      label: '${player.pitch.toStringAsFixed(2)}×',
                      onChanged: (v) {
                        player.setPitch(v);
                        setSt(() {});
                      },
                    ),
                  ],
                  SizedBox(height: MediaQuery.of(ctx).padding.bottom + 8),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showSleepTimerDialog(BuildContext context) {
    final player = context.read<PlayerProvider>();

    final l10n = AppLocalizations.of(context)!;
    final options = [
      (l10n.sleepTimerMinutes(15), const Duration(minutes: 15)),
      (l10n.sleepTimerMinutes(30), const Duration(minutes: 30)),
      (l10n.sleepTimerMinutes(45), const Duration(minutes: 45)),
      (l10n.sleepTimerHours(1), const Duration(hours: 1)),
      (l10n.sleepTimerHours(2), const Duration(hours: 2)),
    ];

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheetCtx) {
        bool endCurrentSong = player.sleepTimerEndCurrentSong;
        bool fadeOut = player.sleepTimerFadeOut;
        int fadeOutSeconds = player.sleepTimerFadeDurationSeconds;
        return StatefulBuilder(
          builder: (ctx, setSt) {
            return Container(
              decoration: BoxDecoration(
                color: AppTheme.darkSurface,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(16),
                ),
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(height: 8),
                    Container(
                      width: 36,
                      height: 5,
                      decoration: BoxDecoration(
                        color: AppTheme.darkDivider,
                        borderRadius: BorderRadius.circular(2.5),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      AppLocalizations.of(ctx)!.sleepTimer,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                    const Divider(color: Colors.white12, height: 24),
                    SwitchListTile(
                      value: fadeOut,
                      activeThumbColor: AppTheme.appleMusicRed,
                      title: Text(
                        AppLocalizations.of(ctx)!.fadeOut,
                        style: const TextStyle(color: Colors.white),
                      ),
                      subtitle: Text(
                        AppLocalizations.of(ctx)!
                            .fadeOutSubtitle(fadeOutSeconds),
                        style: const TextStyle(
                            color: Colors.white54, fontSize: 12),
                      ),
                      onChanged: (v) => setSt(() => fadeOut = v),
                    ),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOutCubic,
                      child: fadeOut
                          ? Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                              child: Row(
                                children: [
                                  const Icon(
                                    CupertinoIcons.moon_zzz,
                                    color: Colors.white54,
                                    size: 16,
                                  ),
                                  Expanded(
                                    child: Slider(
                                      value: fadeOutSeconds.toDouble(),
                                      min: 5,
                                      max: 120,
                                      divisions: 23,
                                      activeColor: AppTheme.appleMusicRed,
                                      label: '${fadeOutSeconds}s',
                                      onChanged: (v) => setSt(
                                          () => fadeOutSeconds = v.round()),
                                    ),
                                  ),
                                  SizedBox(
                                    width: 40,
                                    child: Text(
                                      '${fadeOutSeconds}s',
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 12,
                                      ),
                                      textAlign: TextAlign.end,
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    SwitchListTile(
                      value: endCurrentSong,
                      activeThumbColor: AppTheme.appleMusicRed,
                      title: Text(
                        AppLocalizations.of(ctx)!.finishCurrentSong,
                        style: const TextStyle(color: Colors.white),
                      ),
                      subtitle: Text(
                        AppLocalizations.of(ctx)!.finishCurrentSongSubtitle,
                        style: const TextStyle(
                            color: Colors.white54, fontSize: 12),
                      ),
                      onChanged: (v) => setSt(() => endCurrentSong = v),
                    ),
                    const Divider(color: Colors.white12, height: 8),
                    ...options.map(
                      (opt) => ListTile(
                        title: Text(
                          opt.$1,
                          style: const TextStyle(color: Colors.white),
                        ),
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          player.setSleepTimer(
                            opt.$2,
                            endCurrentSong: endCurrentSong,
                            fadeOut: fadeOut,
                            fadeDurationSeconds: fadeOutSeconds,
                          );
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                AppLocalizations.of(context)!
                                    .sleepTimerSetFor(opt.$1),
                              ),
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        },
                      ),
                    ),
                    ListTile(
                      leading: const Icon(
                        CupertinoIcons.timer,
                        color: Colors.white70,
                      ),
                      title: Text(
                        AppLocalizations.of(ctx)!.customDuration,
                        style: const TextStyle(color: Colors.white),
                      ),
                      onTap: () {
                        Navigator.pop(sheetCtx);
                        _showCustomSleepTimerDialog(
                          context,
                          endCurrentSong: endCurrentSong,
                          fadeOut: fadeOut,
                          fadeOutSeconds: fadeOutSeconds,
                        );
                      },
                    ),
                    if (player.hasSleepTimer)
                      ListTile(
                        leading: const Icon(
                          CupertinoIcons.xmark_circle,
                          color: AppTheme.appleMusicRed,
                        ),
                        title: Text(
                          AppLocalizations.of(ctx)!.cancelTimer,
                          style: const TextStyle(color: AppTheme.appleMusicRed),
                        ),
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          player.setSleepTimer(Duration.zero);
                        },
                      ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showCustomSleepTimerDialog(
    BuildContext context, {
    required bool endCurrentSong,
    required bool fadeOut,
    int fadeOutSeconds = 30,
  }) {
    final player = context.read<PlayerProvider>();
    int minutes = 30;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSt) => AlertDialog(
          backgroundColor: AppTheme.darkSurface,
          title: Text(
            AppLocalizations.of(ctx)!.customSleepTimer,
            style: const TextStyle(color: Colors.white),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                AppLocalizations.of(ctx)!.sleepTimerMinutes(minutes),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Slider(
                value: minutes.toDouble(),
                min: 1,
                max: 180,
                divisions: 179,
                activeColor: AppTheme.appleMusicRed,
                onChanged: (v) => setSt(() => minutes = v.round()),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(
                AppLocalizations.of(ctx)!.cancel,
                style: const TextStyle(color: Colors.white54),
              ),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                player.setSleepTimer(
                  Duration(minutes: minutes),
                  endCurrentSong: endCurrentSong,
                  fadeOut: fadeOut,
                  fadeDurationSeconds: fadeOutSeconds,
                );
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      AppLocalizations.of(context)!.sleepTimerSetFor(
                        AppLocalizations.of(context)!
                            .sleepTimerMinutes(minutes),
                      ),
                    ),
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
              child: Text(
                AppLocalizations.of(ctx)!.set,
                style: const TextStyle(color: AppTheme.appleMusicRed),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showQueue(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => const _QueueSheet(),
    );
  }
}

class _AlbumArtworkSection extends StatefulWidget {
  final String imageUrl;
  final String? thumbnailUrl;
  final double size;

  const _AlbumArtworkSection({
    required this.imageUrl,
    this.thumbnailUrl,
    required this.size,
  });

  @override
  State<_AlbumArtworkSection> createState() => _AlbumArtworkSectionState();
}

class _AlbumArtworkSectionState extends State<_AlbumArtworkSection>
    with TickerProviderStateMixin {
  late AnimationController _rotationController;
  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;

  double _currentRotationSpeed = 12.0;

  @override
  void initState() {
    super.initState();
    _rotationController = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: (_currentRotationSpeed * 1000).round()),
    );
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    )..repeat(reverse: true);
    _pulseAnimation = Tween<double>(begin: 1.0, end: 1.06).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
  }

  void _updateRotation(bool coverRotation, double speed, bool isPlaying) {
    if (!coverRotation) {
      _rotationController.stop();
      return;
    }
    // Update speed if changed
    if (speed != _currentRotationSpeed) {
      _currentRotationSpeed = speed;
      final progress = _rotationController.value;
      _rotationController.duration =
          Duration(milliseconds: (speed * 1000).round());
      if (isPlaying) {
        _rotationController.repeat();
        _rotationController.value = progress;
      }
    }
    // Pause/resume based on playback state
    if (isPlaying && !_rotationController.isAnimating) {
      _rotationController.repeat();
    } else if (!isPlaying && _rotationController.isAnimating) {
      _rotationController.stop();
    }
  }

  @override
  void dispose() {
    _rotationController.dispose();
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isPlaying = context.select<PlayerProvider, bool>((p) => p.isPlaying);
    return ThemeAwareBuilder(
      builder: (ctx, theme, isCustom) {
        if (isCustom && theme.animations.coverRotation) {
          _updateRotation(true, theme.animations.rotationSpeed, isPlaying);
        } else {
          _updateRotation(false, _currentRotationSpeed, isPlaying);
        }

        final borderRadius = isCustom
            ? theme.getArtworkBorderRadius()
            : BorderRadius.circular(12);
        final boxShadow = isCustom
            ? theme.getArtworkShadow()
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.4),
                  blurRadius: 40,
                  offset: const Offset(0, 20),
                ),
              ];

        Widget artworkWidget = Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40),
          child: SizedBox(
            width: widget.size,
            height: widget.size,
            child: RepaintBoundary(
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: borderRadius,
                  boxShadow: boxShadow,
                ),
                child: ClipRRect(
                  borderRadius: borderRadius,
                  child: widget.imageUrl.isNotEmpty
                      ? isLocalFilePath(widget.imageUrl)
                          ? Image.file(
                              File(widget.imageUrl),
                              key: ValueKey(widget.imageUrl),
                              fit: BoxFit.contain,
                              cacheWidth: 1200,
                              errorBuilder: (ctx, e, _) =>
                                  _buildNoArtPlaceholder(ctx),
                            )
                          : CachedNetworkImage(
                              key: ValueKey(widget.imageUrl),
                              imageUrl: widget.imageUrl,
                              cacheManager: SafeImageCacheManager.instance,
                              cacheKey: 'np_${widget.imageUrl.hashCode}_1200',
                              fit: BoxFit.contain,
                              memCacheWidth: 1200,
                              maxWidthDiskCache: 1200,
                              maxHeightDiskCache: 1200,
                              useOldImageOnUrlChange: true,
                              fadeInDuration: Duration.zero,
                              fadeOutDuration: Duration.zero,
                              placeholder: (ctx, url) => widget.thumbnailUrl !=
                                          null &&
                                      widget.thumbnailUrl!.isNotEmpty
                                  ? (isLocalFilePath(widget.thumbnailUrl!)
                                      ? Image.file(
                                          File(widget.thumbnailUrl!),
                                          fit: BoxFit.contain,
                                          cacheWidth: 200,
                                          errorBuilder: (ctx, err, _) =>
                                              _buildLoadingPlaceholder(),
                                        )
                                      : CachedNetworkImage(
                                          imageUrl: widget.thumbnailUrl!,
                                          cacheManager:
                                              SafeImageCacheManager.instance,
                                          cacheKey:
                                              'np_${widget.thumbnailUrl.hashCode}_200',
                                          fit: BoxFit.contain,
                                          memCacheWidth: 200,
                                          maxWidthDiskCache: 200,
                                          maxHeightDiskCache: 200,
                                          useOldImageOnUrlChange: true,
                                          fadeInDuration: Duration.zero,
                                          errorWidget: (ctx, err, stack) =>
                                              _buildLoadingPlaceholder(),
                                        ))
                                  : _buildLoadingPlaceholder(),
                              errorWidget: (ctx, e, _) =>
                                  _buildNoArtPlaceholder(ctx),
                            )
                      : _buildNoArtPlaceholder(context),
                ),
              ),
            ),
          ),
        );

        if (isCustom && theme.animations.coverRotation) {
          artworkWidget = RotationTransition(
            turns: _rotationController,
            child: artworkWidget,
          );
        } else if (isCustom && theme.animations.pulse) {
          artworkWidget = ScaleTransition(
            scale: _pulseAnimation,
            child: artworkWidget,
          );
        }

        return artworkWidget;
      },
    );
  }

  Widget _buildLoadingPlaceholder() {
    return Shimmer.fromColors(
      baseColor: const Color(0xFF2A2A2A),
      highlightColor: const Color(0xFF3A3A3A),
      child: Container(
        width: widget.size,
        height: widget.size,
        color: const Color(0xFF2A2A2A),
      ),
    );
  }

  Widget _buildNoArtPlaceholder(BuildContext context) {
    return Container(
      width: widget.size,
      height: widget.size,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF2C2C2E), Color(0xFF1C1C1E)],
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.music_note_rounded,
            size: (widget.size * 0.28).clamp(40.0, 100.0),
            color: Colors.white.withValues(alpha: 0.15),
          ),
          const SizedBox(height: 12),
          Text(
            AppLocalizations.of(context)!.noArtwork,
            style: TextStyle(
              fontSize: (widget.size * 0.045).clamp(11.0, 16.0),
              fontWeight: FontWeight.w500,
              color: Colors.white.withValues(alpha: 0.18),
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _SwipeableAlbumArtwork extends StatelessWidget {
  final String currentImageUrl;
  final String? currentThumbnailUrl;
  final String? previewImageUrl;
  final bool hasPreviewSong;
  final double size;
  final double swipeProgress;
  final double horizontalDragOffset;

  const _SwipeableAlbumArtwork({
    required this.currentImageUrl,
    this.currentThumbnailUrl,
    this.previewImageUrl,
    this.hasPreviewSong = false,
    required this.size,
    required this.swipeProgress,
    required this.horizontalDragOffset,
  });

  @override
  Widget build(BuildContext context) {
    final hasPreview = hasPreviewSong && horizontalDragOffset != 0;

    final isSwipingRight = horizontalDragOffset > 0;
    final previewStart =
        isSwipingRight ? -size - _kCarouselGap : size + _kCarouselGap;
    final previewOffset = previewStart + horizontalDragOffset;

    if (!hasPreview) {
      return _AlbumArtworkSection(
        imageUrl: currentImageUrl,
        thumbnailUrl: currentThumbnailUrl,
        size: size,
      );
    }

    // Fade based on distance from center
    final totalDistance = size + _kCarouselGap;
    final progress = (horizontalDragOffset.abs() / totalDistance).clamp(
      0.0,
      1.0,
    );
    final currentOpacity = (1.0 - progress * 0.5).clamp(0.5, 1.0);
    final previewOpacity = (progress * 0.5 + 0.5).clamp(0.5, 1.0);

    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: [
        Transform.translate(
          offset: Offset(previewOffset, 0),
          child: Opacity(
            opacity: previewOpacity,
            child: _buildPreviewArtwork(context),
          ),
        ),
        Transform.translate(
          offset: Offset(horizontalDragOffset, 0),
          child: Opacity(
            opacity: currentOpacity,
            child: _AlbumArtworkSection(
              imageUrl: currentImageUrl,
              thumbnailUrl: currentThumbnailUrl,
              size: size,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPreviewArtwork(BuildContext context) {
    final hasArtwork = previewImageUrl != null && previewImageUrl!.isNotEmpty;

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.3 + swipeProgress * 0.2),
            blurRadius: 30 + swipeProgress * 20,
            offset: const Offset(0, 15),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: !hasArtwork
            ? _buildNoArtPlaceholder(context)
            : isLocalFilePath(previewImageUrl)
                ? Image.file(
                    File(previewImageUrl!),
                    key: ValueKey(previewImageUrl),
                    fit: BoxFit.contain,
                    cacheWidth: 1200,
                    errorBuilder: (ctx, e, _) => _buildNoArtPlaceholder(ctx),
                  )
                : CachedNetworkImage(
                    key: ValueKey(previewImageUrl),
                    imageUrl: previewImageUrl!,
                    fit: BoxFit.contain,
                    memCacheWidth: 1200,
                    maxWidthDiskCache: 1200,
                    maxHeightDiskCache: 1200,
                    useOldImageOnUrlChange: true,
                    fadeInDuration: Duration.zero,
                    fadeOutDuration: Duration.zero,
                    placeholder: (ctx, url) => _buildPlaceholder(),
                    errorWidget: (ctx, err, stack) =>
                        _buildNoArtPlaceholder(context),
                  ),
      ),
    );
  }

  Widget _buildPlaceholder() {
    return Shimmer.fromColors(
      baseColor: const Color(0xFF2A2A2A),
      highlightColor: const Color(0xFF3A3A3A),
      child: Container(
        width: size,
        height: size,
        color: const Color(0xFF2A2A2A),
      ),
    );
  }

  Widget _buildNoArtPlaceholder(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF2C2C2E), Color(0xFF1C1C1E)],
        ),
      ),
      child: Icon(
        Icons.music_note_rounded,
        size: (size * 0.28).clamp(40.0, 100.0),
        color: Colors.white.withValues(alpha: 0.15),
      ),
    );
  }
}

class _PlayerControls extends StatefulWidget {
  final String Function(Duration) formatDuration;

  const _PlayerControls({required this.formatDuration});

  @override
  State<_PlayerControls> createState() => _PlayerControlsState();
}

class _PlayerControlsState extends State<_PlayerControls> {
  final _playerUiSettings = PlayerUiSettingsService();
  bool _showVolumeSlider = true;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    await _playerUiSettings.initialize();
    if (mounted) {
      setState(() {
        _showVolumeSlider = _playerUiSettings.getShowVolumeSlider();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: ScreenHelper.playerHorizontalPadding(context),
      ),
      child: Column(
        children: [
          // Song info with thumbnail, share, and menu
          Selector<PlayerProvider, Song?>(
            selector: (_, p) => p.currentSong,
            builder: (context, song, _) => _SongInfo(song: song),
          ),
          const SizedBox(height: 12),
          // Star rating (optional)
          ValueListenableBuilder<bool>(
            valueListenable: _playerUiSettings.showStarRatingsNotifier,
            builder: (context, showRating, _) {
              if (!showRating) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Selector<PlayerProvider, Song?>(
                  selector: (_, p) => p.currentSong,
                  builder: (context, song, _) {
                    if (song == null) return const SizedBox.shrink();
                    return StarRatingWidget(
                      rating: song.userRating ?? 0,
                      onRatingChanged: (rating) {
                        context.read<PlayerProvider>().setRating(
                              song.id,
                              rating,
                            );
                      },
                      color: Colors.white.withValues(alpha: 0.7),
                      size: 24,
                    );
                  },
                ),
              );
            },
          ),
          // Progress bar
          Selector<PlayerProvider, Duration>(
            selector: (_, p) => p.duration,
            builder: (context, duration, _) {
              final provider = context.read<PlayerProvider>();
              return StreamBuilder<Duration>(
                stream: provider.positionStream,
                initialData: provider.position,
                builder: (context, snapshot) {
                  final pos = snapshot.data ?? Duration.zero;
                  final progress = duration.inMilliseconds > 0
                      ? (pos.inMilliseconds / duration.inMilliseconds).clamp(
                          0.0,
                          1.0,
                        )
                      : 0.0;
                  return _ProgressBar(
                    progress: progress,
                    position: pos,
                    duration: duration,
                    formatDuration: widget.formatDuration,
                  );
                },
              );
            },
          ),
          const SizedBox(height: 8),
          // Playback controls: dislike | prev | play/pause | next | like
          const _PlaybackControls(),
          // Volume slider (optional)
          if (_showVolumeSlider) ...[
            const SizedBox(height: 12),
            const _VolumeSlider(),
          ],
          const SizedBox(height: 8),
          // Bottom toolbar: shuffle | sleep timer
          const _BottomToolbar(),
        ],
      ),
    );
  }
}

class _SongInfo extends StatefulWidget {
  final Song? song;

  const _SongInfo({required this.song});

  @override
  State<_SongInfo> createState() => _SongInfoState();
}

class _SongInfoState extends State<_SongInfo> {
  bool _isStarred = false;
  String? _artistImageUrl;
  final GlobalKey _shareCardKey = GlobalKey();
  bool _isSharing = false;

  @override
  void initState() {
    super.initState();
    _isStarred = widget.song?.starred ?? false;
    _loadArtistImage();
  }

  @override
  void didUpdateWidget(_SongInfo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.song?.id != widget.song?.id) {
      _isStarred = widget.song?.starred ?? false;
      _loadArtistImage();
    }
  }

  Future<void> _loadArtistImage() async {
    if (widget.song?.artistId == null) {
      // No artist ID, try to search by artist name
      if (widget.song?.artist != null) {
        try {
          final subsonicService =
              Provider.of<SubsonicService>(context, listen: false);
          final results = await subsonicService.search(
            widget.song!.artist!,
            artistCount: 1,
            albumCount: 0,
            songCount: 0,
          );
          if (results.artists.isNotEmpty && mounted) {
            // Try artistInfo for image
            // For now, use first album cover as fallback
            final albumResults = await subsonicService.search(
              widget.song!.artist!,
              artistCount: 0,
              albumCount: 1,
              songCount: 0,
            );
            if (albumResults.albums.isNotEmpty &&
                albumResults.albums.first.coverArt != null &&
                mounted) {
              setState(() {
                _artistImageUrl = subsonicService.getCoverArtUrl(
                  albumResults.albums.first.coverArt!,
                  size: 100,
                );
              });
            }
          }
        } catch (_) {}
      }
      return;
    }

    try {
      final subsonicService =
          Provider.of<SubsonicService>(context, listen: false);
      // Try to get artist info which may have an image
      final results = await subsonicService.search(
        widget.song!.artist!,
        artistCount: 0,
        albumCount: 1,
        songCount: 0,
      );
      if (results.albums.isNotEmpty &&
          results.albums.first.coverArt != null &&
          mounted) {
        setState(() {
          _artistImageUrl = subsonicService.getCoverArtUrl(
            results.albums.first.coverArt!,
            size: 100,
          );
        });
      }
    } catch (_) {}
  }

  String? _resolveShareArtworkUrl(Song song) {
    final ca = song.coverArt;
    if (ca == null || ca.isEmpty) return _artistImageUrl;
    if (ca.startsWith('http://') || ca.startsWith('https://')) return ca;
    if (isLocalFilePath(ca)) return ca;
    try {
      final subsonicService =
          Provider.of<SubsonicService>(context, listen: false);
      return subsonicService.getCoverArtUrl(ca, size: 1200);
    } catch (_) {
      return _artistImageUrl;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.song == null) return const SizedBox.shrink();

    // Use artist image if available, fallback to album art
    String? thumbnailUrl = _artistImageUrl;
    if (thumbnailUrl == null && widget.song!.coverArt != null) {
      final ca = widget.song!.coverArt!;
      if (ca.startsWith('http://') || ca.startsWith('https://')) {
        thumbnailUrl = ca;
      } else if (isLocalFilePath(ca)) {
        thumbnailUrl = ca;
      } else {
        final subsonicService = Provider.of<SubsonicService>(
          context,
          listen: false,
        );
        thumbnailUrl = subsonicService.getCoverArtUrl(
          ca,
          size: 100,
        );
      }
    }

    final shareArtwork = _resolveShareArtworkUrl(widget.song!);

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Row(
          children: [
            // Circular artist/album thumbnail
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withValues(alpha: 0.1),
              ),
              clipBehavior: Clip.antiAlias,
              child: thumbnailUrl != null
                  ? (isLocalFilePath(thumbnailUrl)
                      ? Image.file(
                          File(thumbnailUrl),
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) =>
                              _buildThumbPlaceholder(),
                        )
                      : CachedNetworkImage(
                          imageUrl: thumbnailUrl,
                          fit: BoxFit.cover,
                          memCacheWidth: 100,
                          fadeInDuration: Duration.zero,
                          fadeOutDuration: Duration.zero,
                          errorWidget: (_, __, ___) => _buildThumbPlaceholder(),
                        ))
                  : _buildThumbPlaceholder(),
            ),
            const SizedBox(width: 12),
            // Song title + artist
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.song!.title,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: ScreenHelper.titleFontSize(context),
                      fontWeight: FontWeight.bold,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  MultiArtistWidget(
                    artists: widget.song!.artistParticipants,
                    artistFallback: widget.song!.artist,
                    artistIdFallback: widget.song!.artistId,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.7),
                      fontSize: ScreenHelper.subtitleFontSize(context),
                    ),
                    onBeforeNavigate: () {
                      if (Navigator.canPop(context)) Navigator.pop(context);
                    },
                  ),
                ],
              ),
            ),
            // Share button
            IconButton(
              onPressed: _isSharing ? null : () => _shareSong(context),
              icon: _isSharing
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white.withValues(alpha: 0.7),
                      ),
                    )
                  : Icon(
                      CupertinoIcons.share,
                      color: Colors.white.withValues(alpha: 0.7),
                      size: 20,
                    ),
              padding: const EdgeInsets.all(6),
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            ),
            // Menu button
            IconButton(
              onPressed: () => _showSongMenu(context),
              icon: Icon(
                CupertinoIcons.ellipsis_vertical,
                color: Colors.white.withValues(alpha: 0.7),
                size: 20,
              ),
              padding: const EdgeInsets.all(6),
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            ),
          ],
        ),
        // Hidden repaint boundary for share card capture — positioned off-screen
        // so it does NOT affect Stack/Row layout (previous Transform did).
        Positioned(
          left: -720,
          top: -720,
          child: IgnorePointer(
            child: RepaintBoundary(
              key: _shareCardKey,
              child: SongShareCard(
                song: widget.song!,
                imageUrl: shareArtwork,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildThumbPlaceholder() {
    return Container(
      color: const Color(0xFF2C2C2E),
      child: Icon(
        Icons.music_note_rounded,
        color: Colors.white.withValues(alpha: 0.15),
        size: 24,
      ),
    );
  }

  Future<void> _shareSong(BuildContext context) async {
    if (widget.song == null || _isSharing) return;
    setState(() => _isSharing = true);
    try {
      final song = widget.song!;
      final shareUrl = _resolveShareArtworkUrl(song);
      // Precache network artwork so RepaintBoundary captures it, not placeholder.
      if (shareUrl != null && shareUrl.startsWith('http')) {
        try {
          await precacheImage(NetworkImage(shareUrl), context);
        } catch (_) {}
        // Give the off-screen RepaintBoundary a frame to repaint with loaded image.
        await Future.delayed(const Duration(milliseconds: 80));
      }
      await WidgetsBinding.instance.endOfFrame;
      await Future.delayed(const Duration(milliseconds: 150));

      final captured = await ShareSongService.shareSong(
        song: song,
        imageUrl: shareUrl,
        cardKey: _shareCardKey,
      );
      if (!captured && context.mounted) {
        // Fallback — plain text share (image capture failed or returned null)
        final artist = song.artist ?? '';
        final text = '${song.title}'
            '${artist.isNotEmpty ? " — $artist" : ""}'
            '${song.album != null && song.album!.isNotEmpty ? " (${song.album})" : ""}'
            '\n\nShared via KumaFlow';
        await ShareSongService.shareTextFallback(text, song: song);
      }
    } catch (e) {
      debugPrint('share failed: $e');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось поделиться: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSharing = false);
    }
  }

  void _showSongMenu(BuildContext context) {
    if (widget.song == null) return;
    final song = widget.song!;
    final provider = context.read<PlayerProvider>();
    final storageService = Provider.of<StorageService>(context, listen: false);

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Container(
        decoration: BoxDecoration(
          color: AppTheme.darkSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        ),
        child: SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 8),
                Container(
                  width: 36,
                  height: 5,
                  decoration: BoxDecoration(
                    color: AppTheme.darkDivider,
                    borderRadius: BorderRadius.circular(2.5),
                  ),
                ),
                const SizedBox(height: 16),
                // Дизлайк — скрыт по запросу (кнопка есть в плеере)
                // ListTile(
                //   leading: const Icon(Icons.heart_broken_rounded, color: Colors.white),
                //   title: const Text('Дизлайк', style: TextStyle(color: Colors.white)),
                //   onTap: () { Navigator.pop(sheetContext); storageService.saveDislike(song.id, true); provider.skipNext(); },
                // ),
                ListTile(
                  leading:
                      const Icon(Icons.explore_rounded, color: Colors.white),
                  title: const Text('Похожие треки',
                      style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    showModalBottomSheet(
                      context: context,
                      isScrollControlled: true,
                      backgroundColor: Colors.transparent,
                      builder: (_) => KionSimilarTracksSheet(currentSong: song),
                    );
                  },
                ),
                ListTile(
                  leading: const Icon(CupertinoIcons.play_circle,
                      color: Colors.white),
                  title: const Text('Instant Mix',
                      style: TextStyle(color: Colors.white)),
                  onTap: () async {
                    Navigator.pop(sheetContext);
                    // Reuse the provider's wired AutoDjService (fresh
                    // instances have no services set and return empty).
                    final autoDj = context.read<PlayerProvider>().autoDjService;
                    // Show a loading indicator while the mix is generated.
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Row(
                          children: [
                            SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            ),
                            SizedBox(width: 12),
                            Text('Генерируем Instant Mix...'),
                          ],
                        ),
                        duration: Duration(days: 1),
                      ),
                    );
                    final tracks = await autoDj.getInstantMix(
                      seedSong: song,
                      count: 10,
                      // Pass the known library so the taste-based ML feed
                      // contributes fresh-but-relevant candidates.
                      availableSongs:
                          context.read<LibraryProvider>().cachedAllSongs,
                    );
                    ScaffoldMessenger.of(context).hideCurrentSnackBar();
                    if (tracks.length > 1 && context.mounted) {
                      provider.playSong(
                        tracks.first,
                        playlist: tracks,
                        startIndex: 0,
                        playlistName: 'Микс по треку: ${song.title}',
                      );
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Instant Mix: ${tracks.length} треков'),
                          duration: const Duration(seconds: 2),
                        ),
                      );
                    }
                  },
                ),
                // Текст песни — скрыт (доступен по тапу на обложку)
                // ListTile(
                //   leading: const Icon(CupertinoIcons.chat_bubble_text, color: Colors.white),
                //   title: const Text('Текст песни', style: TextStyle(color: Colors.white)),
                //   onTap: () { Navigator.pop(sheetContext); ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Нажмите на обложку для текста песни'))); },
                // ),
                ListTile(
                  leading: const Icon(Icons.speed, color: Colors.white),
                  title: const Text('Скорость',
                      style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    showModalBottomSheet(
                      context: context,
                      backgroundColor: Colors.transparent,
                      builder: (_) => KionSpeedSheet(
                        currentSpeed: 1.0,
                        onSpeedChanged: (speed) {
                          provider.setPlaybackSpeed(speed);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('Скорость: ${speed}x'),
                              duration: const Duration(seconds: 1),
                            ),
                          );
                        },
                      ),
                    );
                  },
                ),
                // Качество звука — скрыто
                // ListTile(
                //   leading: const Icon(CupertinoIcons.gauge, color: Colors.white),
                //   title: const Text('Качество звука', style: TextStyle(color: Colors.white)),
                //   onTap: () { Navigator.pop(sheetContext); },
                // ),
                ListTile(
                  leading:
                      const Icon(Icons.equalizer_rounded, color: Colors.white),
                  title: const Text('Эквалайзер',
                      style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    showModalBottomSheet(
                      context: context,
                      isScrollControlled: true,
                      backgroundColor: Colors.transparent,
                      builder: (_) => DraggableScrollableSheet(
                        initialChildSize: 0.7,
                        minChildSize: 0.4,
                        maxChildSize: 0.95,
                        builder: (_, scrollController) => ClipRRect(
                          borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(16)),
                          child: const EqualizerScreen(),
                        ),
                      ),
                    );
                  },
                ),
                if (song.albumId != null)
                  ListTile(
                    leading: const Icon(CupertinoIcons.plus_circle,
                        color: Colors.white),
                    title: const Text('Добавить в плейлист',
                        style: TextStyle(color: Colors.white)),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      _showAddToPlaylistDialog(context);
                    },
                  ),
                // Добавить в избранное — скрыто (кнопка есть в плеере)
                // ListTile(
                //   leading: Icon(_isStarred ? CupertinoIcons.heart_fill : CupertinoIcons.heart, color: _isStarred ? AppTheme.appleMusicRed : Colors.white),
                //   title: Text(_isStarred ? 'Убрать из избранного' : 'Добавить в избранное', style: const TextStyle(color: Colors.white)),
                //   onTap: () { Navigator.pop(sheetContext); _toggleFavorite(context); },
                // ),
                const Divider(color: AppTheme.darkDivider),
                // Скачать / Скачано — как в song_tile.dart
                Builder(builder: (ctx) {
                  final off = Provider.of<OfflineService>(ctx);
                  final prog = off.downloadProgress[song.id];
                  final isDownloading = prog != null &&
                      !prog.isComplete &&
                      !prog.isError &&
                      prog.progress < 1.0;
                  if (isDownloading) {
                    final pct = (prog.progress * 100).toInt();
                    return ListTile(
                      leading: SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(
                              value: prog.progress > 0 ? prog.progress : null,
                              strokeWidth: 2,
                              color: Colors.white)),
                      title: Text("Скачивание... $pct%",
                          style: TextStyle(color: Colors.white)),
                      subtitle: LinearProgressIndicator(
                          value: prog.progress > 0 ? prog.progress : null),
                    );
                  }
                  final isDownloaded = off.isSongDownloaded(song.id);
                  final isOffline =
                      Provider.of<AuthProvider>(context, listen: false).state ==
                          AuthState.offlineMode;
                  if (isDownloaded) {
                    return ListTile(
                      leading: const Icon(Icons.download_done_rounded,
                          color: Colors.green),
                      title: const Text('Скачано',
                          style: TextStyle(color: Colors.white)),
                      onTap: () async {
                        final confirm = await showDialog<bool>(
                          context: context,
                          builder: (c) => AlertDialog(
                            title: const Text('Удалить загрузку?'),
                            content: const Text('Удалить скачанный файл?'),
                            actions: [
                              TextButton(
                                  onPressed: () => Navigator.pop(c, false),
                                  child: const Text('Отмена')),
                              TextButton(
                                  onPressed: () => Navigator.pop(c, true),
                                  child: const Text('Удалить')),
                            ],
                          ),
                        );
                        if (confirm == true) {
                          await off.deleteSong(song.id);
                          // also ensure podcast delete if podcast track
                          try {
                            await off.deletePodcastEpisode(
                                song.id.replaceFirst('podcast:', ''));
                          } catch (_) {}
                          if (context.mounted) Navigator.pop(sheetContext);
                        }
                      },
                    );
                  }
                  return ListTile(
                    leading: Icon(
                        isOffline
                            ? Icons.cloud_off_rounded
                            : Icons.download_rounded,
                        color: Colors.white),
                    title: const Text('Скачать',
                        style: TextStyle(color: Colors.white)),
                    onTap: () async {
                      Navigator.pop(sheetContext);
                      final sub =
                          Provider.of<SubsonicService>(context, listen: false);
                      final ok = await off.downloadSong(song, sub);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text(ok
                                ? 'Скачано: ${song.title}'
                                : 'Ошибка загрузки')));
                      }
                    },
                  );
                }),
                ListTile(
                  leading: const Icon(Icons.directions_car_filled_rounded,
                      color: Colors.white),
                  title: const Text('Car Mode',
                      style: TextStyle(color: Colors.white)),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const CarModeScreen(),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _toggleFavorite(BuildContext context) async {
    if (widget.song == null) return;
    final provider = context.read<PlayerProvider>();
    final wasStarred = _isStarred;

    await provider.toggleFavorite();

    if (context.mounted) {
      setState(() => _isStarred = !wasStarred);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            !wasStarred
                ? AppLocalizations.of(context)!.addedToFavorites
                : AppLocalizations.of(context)!.removedFromFavorites,
          ),
          duration: const Duration(seconds: 1),
        ),
      );
    }
  }

  Future<void> _showAddToPlaylistDialog(BuildContext context) async {
    if (widget.song == null) return;

    final subsonicService = Provider.of<SubsonicService>(
      context,
      listen: false,
    );

    try {
      final playlists = await subsonicService.getPlaylists();

      if (!context.mounted) return;

      final outerContext = context;

      showModalBottomSheet(
        context: outerContext,
        backgroundColor: Colors.transparent,
        builder: (sheetContext) => Container(
          decoration: BoxDecoration(
            color: AppTheme.darkSurface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              Container(
                width: 36,
                height: 5,
                decoration: BoxDecoration(
                  color: AppTheme.darkDivider,
                  borderRadius: BorderRadius.circular(2.5),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                AppLocalizations.of(context)!.addToPlaylistTitle,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Material(
                  color: AppTheme.appleMusicRed,
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    onTap: () {
                      Navigator.pop(sheetContext);
                      _showCreatePlaylistDialog(outerContext);
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(
                            CupertinoIcons.add_circled_solid,
                            color: Colors.white,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            AppLocalizations.of(context)!.createNewPlaylist,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  AppLocalizations.of(context)!.yourPlaylistsLabel,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: playlists.length,
                  itemBuilder: (context, index) {
                    final playlist = playlists[index];
                    final coverArtUrl = playlist.coverArt != null
                        ? subsonicService.getCoverArtUrl(
                            playlist.coverArt!,
                            size: 100,
                          )
                        : null;

                    return ListTile(
                      leading: coverArtUrl != null
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: CachedNetworkImage(
                                imageUrl: coverArtUrl,
                                width: 50,
                                height: 50,
                                fit: BoxFit.cover,
                                placeholder: (ctx, url) => Container(
                                  width: 50,
                                  height: 50,
                                  color: AppTheme.darkCard,
                                  child: const Icon(
                                    CupertinoIcons.music_note_list,
                                    color: Colors.white30,
                                    size: 24,
                                  ),
                                ),
                                errorWidget: (ctx, e, _) => Container(
                                  width: 50,
                                  height: 50,
                                  color: AppTheme.darkCard,
                                  child: const Icon(
                                    CupertinoIcons.music_note_list,
                                    color: Colors.white30,
                                    size: 24,
                                  ),
                                ),
                              ),
                            )
                          : Container(
                              width: 50,
                              height: 50,
                              decoration: BoxDecoration(
                                color: AppTheme.darkCard,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Icon(
                                CupertinoIcons.music_note_list,
                                color: Colors.white30,
                                size: 24,
                              ),
                            ),
                      title: Text(
                        playlist.name,
                        style: const TextStyle(color: Colors.white),
                      ),
                      subtitle: playlist.songCount != null
                          ? Text(
                              AppLocalizations.of(context)!
                                  .songsCount(playlist.songCount!),
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.6),
                              ),
                            )
                          : null,
                      onTap: () async {
                        Navigator.pop(sheetContext);
                        await _addToPlaylist(
                          outerContext,
                          playlist.id,
                          playlist.name,
                        );
                      },
                    );
                  },
                ),
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      );
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context)!.errorLoadingPlaylists(e),
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  Future<void> _showCreatePlaylistDialog(BuildContext context) async {
    if (widget.song == null) return;

    final nameController = TextEditingController();

    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppTheme.darkSurface,
        title: Text(
          AppLocalizations.of(context)!.createPlaylistTitle,
          style: const TextStyle(color: Colors.white),
        ),
        content: TextField(
          controller: nameController,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: InputDecoration(
            hintText: AppLocalizations.of(context)!.playlistNameHint,
            hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.5)),
            enabledBorder: UnderlineInputBorder(
              borderSide: BorderSide(
                color: Colors.white.withValues(alpha: 0.3),
              ),
            ),
            focusedBorder: const UnderlineInputBorder(
              borderSide: BorderSide(color: AppTheme.appleMusicRed),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              AppLocalizations.of(context)!.cancel,
              style: TextStyle(color: Colors.white.withValues(alpha: 0.7)),
            ),
          ),
          TextButton(
            onPressed: () {
              if (nameController.text.trim().isNotEmpty) {
                Navigator.pop(context, nameController.text.trim());
              }
            },
            child: Text(
              AppLocalizations.of(context)!.create,
              style: const TextStyle(
                color: AppTheme.appleMusicRed,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );

    if (result != null && result.isNotEmpty && context.mounted) {
      await _createPlaylistAndAddSong(context, result);
    }

    nameController.dispose();
  }

  Future<void> _createPlaylistAndAddSong(
    BuildContext context,
    String playlistName,
  ) async {
    if (widget.song == null) return;

    // Use LibraryProvider so the playlist list gets refreshed after creation
    final libraryProvider = Provider.of<LibraryProvider>(
      context,
      listen: false,
    );

    try {
      await libraryProvider.createPlaylist(
        playlistName,
        songIds: [widget.song!.id],
      );

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(
                context,
              )!
                  .playlistCreatedWithSong(playlistName),
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error: $e'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  Future<void> _addToPlaylist(
    BuildContext context,
    String playlistId,
    String playlistName,
  ) async {
    if (widget.song == null) return;

    final subsonicService = Provider.of<SubsonicService>(
      context,
      listen: false,
    );

    try {
      await subsonicService.updatePlaylist(
        playlistId: playlistId,
        songIdsToAdd: [widget.song!.id],
      );

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(
                context,
              )!
                  .addedToPlaylist(widget.song!.title, playlistName),
            ),
            duration: const Duration(seconds: 1),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error: $e'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }
}

/// Slim-вариант как в Navic: капсула 16dp, заливка fillMaxWidth(value).
class _SlimProgressTrack extends StatelessWidget {
  final double progress;
  final Color color;
  const _SlimProgressTrack({required this.progress, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 16,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Stack(
        children: [
          FractionallySizedBox(
            widthFactor: progress.clamp(0.0, 1.0),
            child: Container(
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
          // точка-индикатор у края заливки
          Align(
            alignment: Alignment(
              (progress.clamp(0.0, 1.0) * 2 - 1).clamp(-1.0, 1.0),
              0,
            ),
            child: Container(
              width: 4,
              height: 4,
              margin: const EdgeInsets.only(right: 6),
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Wavy/Yoyo-вариант как в Navic: синусоида вместо прямой.
class _WavyProgressTrack extends StatelessWidget {
  final double progress;
  final Color color;
  final Color thumbColor;
  final bool thumbVisible;
  final bool isYoyo;
  final bool isDragging;
  const _WavyProgressTrack({
    required this.progress,
    required this.color,
    required this.thumbColor,
    required this.thumbVisible,
    required this.isYoyo,
    required this.isDragging,
  });

  @override
  Widget build(BuildContext context) {
    final thumbSize = isYoyo ? 20.0 : 10.0;
    return SizedBox(
      height: 32,
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          CustomPaint(
            size: const Size(double.infinity, 32),
            painter: _WavyPainter(
              progress: progress.clamp(0.0, 1.0),
              color: color,
              waveLength: isYoyo ? 32 : 26,
              waveHeight: isDragging ? 8 : 6,
              isYoyo: isYoyo,
            ),
          ),
          if (thumbVisible)
            Positioned.fill(
              child: LayoutBuilder(
                builder: (ctx, c) {
                  final x =
                      (c.maxWidth * progress.clamp(0.0, 1.0) - thumbSize / 2)
                          .clamp(0.0, c.maxWidth - thumbSize);
                  return Stack(
                    children: [
                      Positioned(
                        left: x,
                        top: (32 - (isYoyo ? 20 : 32)) / 2,
                        child: Container(
                          width: isYoyo ? 20 : 4,
                          height: isYoyo ? 20 : 32,
                          decoration: BoxDecoration(
                            color: isYoyo ? thumbColor : color,
                            shape:
                                isYoyo ? BoxShape.circle : BoxShape.rectangle,
                            borderRadius:
                                isYoyo ? null : BorderRadius.circular(2),
                            border: isYoyo
                                ? Border.all(color: color, width: 2)
                                : null,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _WavyPainter extends CustomPainter {
  final double progress;
  final Color color;
  final double waveLength;
  final double waveHeight;
  final bool isYoyo;
  _WavyPainter({
    required this.progress,
    required this.color,
    required this.waveLength,
    required this.waveHeight,
    required this.isYoyo,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()
      ..color = Colors.white.withValues(alpha: 0.18)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    final fg = Paint()
      ..color = color
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;

    final midY = size.height / 2;
    // Единая синусоида на всю ширину: фаза НЕ clamp'ится, иначе после
    // первого полупериода sin(const) даёт прямую линию.
    Path buildWave() {
      final p = Path();
      var first = true;
      for (double x = 0; x <= size.width; x += 2) {
        final y = midY + waveHeight * math.sin(2 * math.pi * x / waveLength);
        if (first) {
          p.moveTo(x, y);
          first = false;
        } else {
          p.lineTo(x, y);
        }
      }
      return p;
    }

    final wave = buildWave();
    canvas.drawPath(wave, bg);
    // Проигранная часть — та же волна, обрезанная по splitX.
    final splitX = size.width * progress.clamp(0.0, 1.0);
    if (splitX > 0) {
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(0, 0, splitX, size.height));
      canvas.drawPath(wave, fg);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _WavyPainter old) =>
      old.progress != progress ||
      old.color != color ||
      old.waveHeight != waveHeight;
}

/// Waveform-вариант как на референсе: ряд скруглённых полосок.
/// Псевдо-волна детерминирована (seed = длительность трека), без анализа
/// аудио — стабильна между кадрами и дешёвая для главного потока.
class _WaveformProgressTrack extends StatelessWidget {
  final double progress;
  final Color color;
  final int seed;
  const _WaveformProgressTrack({
    required this.progress,
    required this.color,
    this.seed = 0,
  });

  // Детерминированная высота полоски 0.15..1.0
  double _barHeight(int i) {
    final a = math.sin(i * 12.9898 + seed * 78.233);
    final b = math.sin(i * 3.7 + seed * 1.3 + 1.7);
    final c = math.sin(i * 0.9 + seed * 0.7 + 4.2);
    final v = (a * 0.55 + b * 0.30 + c * 0.15).abs();
    return 0.15 + v * 0.85;
  }

  @override
  Widget build(BuildContext context) {
    const barCount = 48;
    return SizedBox(
      height: 36,
      child: LayoutBuilder(
        builder: (ctx, constraints) {
          final maxW = constraints.maxWidth;
          const gap = 3.0;
          final barW =
              ((maxW - gap * (barCount - 1)) / barCount).clamp(2.0, 6.0);
          final playedUpTo = (progress.clamp(0.0, 1.0) * barCount).floor();
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: List.generate(barCount, (i) {
              final h = _barHeight(i) * 32 + 4;
              final played = i < playedUpTo;
              return Container(
                width: barW,
                height: h,
                decoration: BoxDecoration(
                  color: played ? color : Colors.white.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(barW / 2),
                ),
              );
            }),
          );
        },
      ),
    );
  }
}

class _ProgressBar extends StatefulWidget {
  final double progress;
  final Duration position;
  final Duration duration;
  final String Function(Duration) formatDuration;

  const _ProgressBar({
    required this.progress,
    required this.position,
    required this.duration,
    required this.formatDuration,
  });

  @override
  State<_ProgressBar> createState() => _ProgressBarState();
}

class _ProgressBarState extends State<_ProgressBar> {
  bool _isDragging = false;
  bool _waitingForSeek = false;
  double _dragValue = 0.0;

  void _onProgressColorChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    PlayerUiSettingsService()
        .progressBarEffectiveColorNotifier
        .addListener(_onProgressColorChanged);
  }

  @override
  void dispose() {
    PlayerUiSettingsService()
        .progressBarEffectiveColorNotifier
        .removeListener(_onProgressColorChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(_ProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.duration != widget.duration) {
      _isDragging = false;
      _waitingForSeek = false;
      _dragValue = 0.0;
      return;
    }

    if (_waitingForSeek && (widget.progress - _dragValue).abs() < 0.05) {
      setState(() => _waitingForSeek = false);
    }
  }

  void _updateProgressFromPosition(Offset localPosition, double width) {
    if (!width.isFinite || width <= 0) return;
    final ratio = localPosition.dx / width;
    final newProgress = ratio.isFinite ? ratio.clamp(0.0, 1.0) : 0.0;
    setState(() => _dragValue = newProgress);
  }

  /// Безопасно превращает x-координату в прогресс 0..1.
  /// Деление на нулевую ширину давало NaN/Infinity, а `.round()` ниже —
  /// исключение прямо во время перетаскивания (вылет плеера).
  double _progressFromPosition(Offset localPosition, double width) {
    if (!width.isFinite || width <= 0) return 0.0;
    final ratio = localPosition.dx / width;
    return ratio.isFinite ? ratio.clamp(0.0, 1.0) : 0.0;
  }

  @override
  Widget build(BuildContext context) {
    final showDragValue = _isDragging || _waitingForSeek;
    final rawProgress = showDragValue ? _dragValue : widget.progress;
    final displayProgress =
        rawProgress.isFinite ? rawProgress.clamp(0.0, 1.0) : 0.0;
    final durationMs = widget.duration.inMilliseconds;
    final displayPosition = showDragValue && durationMs > 0
        ? Duration(
            milliseconds: (displayProgress * durationMs).round(),
          )
        : widget.position;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final trackWidth = constraints.maxWidth;

              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: (details) {
                  setState(() {
                    _isDragging = true;
                    _waitingForSeek = false;
                    _dragValue = widget.progress;
                  });
                  _updateProgressFromPosition(
                    details.localPosition,
                    trackWidth,
                  );
                },
                onHorizontalDragUpdate: (details) {
                  _updateProgressFromPosition(
                    details.localPosition,
                    trackWidth,
                  );
                },
                onHorizontalDragEnd: (details) {
                  final progress = _dragValue.isFinite
                      ? _dragValue.clamp(0.0, 1.0)
                      : widget.progress;
                  context.read<PlayerProvider>().seekToProgress(progress);
                  setState(() {
                    _isDragging = false;
                    _waitingForSeek = true;
                  });
                },
                onTapDown: (details) {
                  final newProgress = _progressFromPosition(
                    details.localPosition,
                    trackWidth,
                  );
                  setState(() {
                    _dragValue = newProgress;
                    _waitingForSeek = true;
                  });
                  context.read<PlayerProvider>().seekToProgress(newProgress);
                },
                child: SizedBox(
                  height: 44,
                  child: Center(
                    child: ValueListenableBuilder<String>(
                      valueListenable:
                          PlayerUiSettingsService().progressBarVariantNotifier,
                      builder: (ctx, pbVariant, __) {
                        return ValueListenableBuilder<double>(
                          valueListenable: PlayerUiSettingsService()
                              .progressBarHeightNotifier,
                          builder: (ctx, pHeight, __) {
                            final pbHeight = _isDragging
                                ? (pHeight + 2.0).clamp(2.0, 20.0)
                                : pHeight;
                            final pbStyle = PlayerUiSettingsService()
                                .progressBarStyleNotifier
                                .value;
                            final pbColor = PlayerUiSettingsService()
                                .effectiveProgressBarColor;
                            final pbAnim = PlayerUiSettingsService()
                                .progressBarAnimationNotifier
                                .value;
                            final pbThumbVisible = PlayerUiSettingsService()
                                .progressBarThumbVisibleNotifier
                                .value;
                            final pbThumbSize = PlayerUiSettingsService()
                                .progressBarThumbSizeNotifier
                                .value;
                            final pbThumbColor = Color(PlayerUiSettingsService()
                                .progressBarThumbColorNotifier
                                .value);
                            final radius = pbStyle == 'rounded'
                                ? BorderRadius.circular(pbHeight / 2)
                                : BorderRadius.circular(
                                    _isDragging ? 3.0 : 2.0,
                                  );
                            final animDur = pbAnim
                                ? const Duration(milliseconds: 150)
                                : Duration.zero;
                            final thumbSize =
                                _isDragging ? pbThumbSize + 12 : pbThumbSize;
                            final thumbHalf = thumbSize / 2;

                            // Navic-стили: Slim / Wavy(Squiggly) / Yoyo
                            if (pbVariant == 'slim') {
                              return _SlimProgressTrack(
                                progress: displayProgress.clamp(0.0, 1.0),
                                color: pbColor,
                              );
                            }
                            if (pbVariant == 'squiggly' ||
                                pbVariant == 'yoyo') {
                              final isYoyo = pbVariant == 'yoyo';
                              return _WavyProgressTrack(
                                progress: displayProgress.clamp(0.0, 1.0),
                                color: pbColor,
                                thumbColor: pbThumbColor,
                                thumbVisible: pbThumbVisible,
                                isYoyo: isYoyo,
                                isDragging: _isDragging,
                              );
                            }
                            // Waveform как на референсе: полоски, сыгранные — цветом,
                            // остальные — полупрозрачным белым.
                            if (pbVariant == 'waveform') {
                              return _WaveformProgressTrack(
                                progress: displayProgress.clamp(0.0, 1.0),
                                color: pbColor,
                                seed: widget.duration.inSeconds,
                              );
                            }

                            return Stack(
                              alignment: Alignment.centerLeft,
                              children: [
                                // Background track
                                AnimatedContainer(
                                  duration: animDur,
                                  curve: Curves.easeOut,
                                  height: pbHeight,
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.18),
                                    borderRadius: radius,
                                  ),
                                ),
                                // Active track — animated width
                                TweenAnimationBuilder<double>(
                                  duration:
                                      pbAnim && !_isDragging && !_waitingForSeek
                                          ? const Duration(milliseconds: 200)
                                          : Duration.zero,
                                  curve: Curves.linear,
                                  tween: Tween(
                                      begin: 0,
                                      end: displayProgress.clamp(0.0, 1.0)),
                                  builder: (ctx, animProgress, __) =>
                                      FractionallySizedBox(
                                    widthFactor: animProgress,
                                    child: AnimatedContainer(
                                      duration: animDur,
                                      curve: Curves.easeOut,
                                      height: pbHeight,
                                      decoration: BoxDecoration(
                                        color: pbColor,
                                        borderRadius: radius,
                                        boxShadow: [
                                          BoxShadow(
                                            color: pbColor.withValues(
                                                alpha:
                                                    _isDragging ? 0.5 : 0.35),
                                            blurRadius: _isDragging ? 12 : 8,
                                            spreadRadius: 1,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                // Thumb — respects visibility/size/color settings
                                if (pbThumbVisible)
                                  Positioned(
                                    left: ((trackWidth *
                                                displayProgress.clamp(
                                                    0.0, 1.0)) -
                                            thumbHalf)
                                        .clamp(0.0, trackWidth - thumbSize),
                                    child: AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 150),
                                      curve: Curves.easeOut,
                                      width: thumbSize,
                                      height: thumbSize,
                                      decoration: BoxDecoration(
                                        color: pbThumbColor,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: pbColor,
                                          width: 2,
                                        ),
                                        boxShadow: [
                                          BoxShadow(
                                            color: Colors.black.withValues(
                                              alpha: _isDragging ? 0.3 : 0.2,
                                            ),
                                            blurRadius: 12,
                                            spreadRadius: 2,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            );
                          },
                        );
                      },
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                widget.formatDuration(displayPosition),
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.7),
                  fontSize: 13,
                ),
              ),
              Text(
                widget.duration > Duration.zero
                    ? '-${widget.formatDuration(widget.duration - displayPosition)}'
                    : '',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.7),
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PlaybackControls extends StatelessWidget {
  const _PlaybackControls();

  @override
  Widget build(BuildContext context) {
    return Selector<PlayerProvider, (bool, bool, bool, RepeatMode, bool, bool)>(
      selector: (_, p) => (
        p.isPlaying,
        p.shuffleEnabled,
        p.hasNext,
        p.repeatMode,
        p.hasPrevious,
        p.currentSong?.starred == true,
      ),
      builder: (context, data, _) {
        final (
          isPlaying,
          shuffleEnabled,
          hasNext,
          repeatMode,
          hasPrevious,
          isStarred
        ) = data;
        final provider = context.read<PlayerProvider>();

        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            // Dislike button (KION-style with Lottie)
            KionDislikeButton(
              onTap: () => _handleDislike(context),
              size: 24,
            ),
            // Previous
            IconButton(
              onPressed: hasPrevious ? provider.skipPrevious : null,
              icon: Icon(
                CupertinoIcons.backward_fill,
                color: hasPrevious
                    ? Colors.white
                    : Colors.white.withValues(alpha: 0.3),
                size: ScreenHelper.skipButtonIconSize(context),
              ),
            ),
            // Play/Pause (KION-style with Lottie)
            KionPlayPauseButton(
              isPlaying: isPlaying,
              onTap: provider.togglePlayPause,
              size: ScreenHelper.playButtonContainerSize(context),
            ),
            // Next
            IconButton(
              onPressed: hasNext ? provider.skipNext : null,
              icon: Icon(
                CupertinoIcons.forward_fill,
                color: hasNext
                    ? Colors.white
                    : Colors.white.withValues(alpha: 0.3),
                size: ScreenHelper.skipButtonIconSize(context),
              ),
            ),
            // Like button (KION-style with Lottie)
            KionLikeButton(
              isLiked: isStarred,
              onTap: () => _toggleFavorite(context),
              size: 28,
            ),
          ],
        );
      },
    );
  }

  Future<void> _toggleFavorite(BuildContext context) async {
    final provider = context.read<PlayerProvider>();
    await provider.toggleFavorite();
  }

  Future<void> _handleDislike(BuildContext context) async {
    final provider = context.read<PlayerProvider>();
    final song = provider.currentSong;
    if (song == null) return;
    final storageService = Provider.of<StorageService>(context, listen: false);
    await storageService.saveDislike(song.id, true);
    // Атомарно: ML + чистка очереди + сброс UI + скип (см. dislikeAndSkip).
    final artistBanned = await provider.dislikeAndSkip(song);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(artistBanned
              ? 'Артист скрыт (3 дизлайка) — будет исключён из рекомендаций'
              : 'Пропущен — будет исключён из рекомендаций'),
          duration: const Duration(seconds: 1),
        ),
      );
    }
  }
}

/// Bottom toolbar with lyrics, HQ, equalizer, timer, shuffle, speed, similar
class _BottomToolbar extends StatelessWidget {
  const _BottomToolbar();

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        // Sleep timer
        Selector<PlayerProvider, bool>(
          selector: (_, p) => p.hasSleepTimer,
          builder: (context, hasTimer, _) => IconButton(
            onPressed: () {
              final player = context.read<PlayerProvider>();
              showModalBottomSheet(
                context: context,
                backgroundColor: Colors.transparent,
                isScrollControlled: true,
                builder: (sheetCtx) {
                  bool endCurrentSong = player.sleepTimerEndCurrentSong;
                  bool fadeOut = player.sleepTimerFadeOut;
                  int fadeOutSeconds = player.sleepTimerFadeDurationSeconds;
                  return StatefulBuilder(
                    builder: (ctx, setSt) => Container(
                      decoration: BoxDecoration(
                        color: AppTheme.darkSurface,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(16),
                        ),
                      ),
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(height: 8),
                            Container(
                              width: 36,
                              height: 5,
                              decoration: BoxDecoration(
                                color: AppTheme.darkDivider,
                                borderRadius: BorderRadius.circular(2.5),
                              ),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              AppLocalizations.of(ctx)!.sleepTimer,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            const Divider(color: Colors.white12, height: 24),
                            SwitchListTile(
                              value: fadeOut,
                              activeThumbColor: AppTheme.appleMusicRed,
                              title: Text(
                                AppLocalizations.of(ctx)!.fadeOut,
                                style: const TextStyle(color: Colors.white),
                              ),
                              subtitle: Text(
                                AppLocalizations.of(ctx)!
                                    .fadeOutSubtitle(fadeOutSeconds),
                                style: const TextStyle(
                                    color: Colors.white54, fontSize: 12),
                              ),
                              onChanged: (v) => setSt(() => fadeOut = v),
                            ),
                            AnimatedSize(
                              duration: const Duration(milliseconds: 200),
                              curve: Curves.easeOutCubic,
                              child: fadeOut
                                  ? Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                          16, 0, 16, 4),
                                      child: Row(
                                        children: [
                                          const Icon(
                                            CupertinoIcons.moon_zzz,
                                            color: Colors.white54,
                                            size: 16,
                                          ),
                                          Expanded(
                                            child: Slider(
                                              value: fadeOutSeconds.toDouble(),
                                              min: 5,
                                              max: 120,
                                              divisions: 23,
                                              activeColor:
                                                  AppTheme.appleMusicRed,
                                              label: '${fadeOutSeconds}s',
                                              onChanged: (v) => setSt(() =>
                                                  fadeOutSeconds = v.round()),
                                            ),
                                          ),
                                          SizedBox(
                                            width: 40,
                                            child: Text(
                                              '${fadeOutSeconds}s',
                                              style: const TextStyle(
                                                  color: Colors.white70,
                                                  fontSize: 12),
                                              textAlign: TextAlign.end,
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  : const SizedBox.shrink(),
                            ),
                            SwitchListTile(
                              value: endCurrentSong,
                              activeThumbColor: AppTheme.appleMusicRed,
                              title: Text(
                                AppLocalizations.of(ctx)!.finishCurrentSong,
                                style: const TextStyle(color: Colors.white),
                              ),
                              subtitle: Text(
                                AppLocalizations.of(ctx)!
                                    .finishCurrentSongSubtitle,
                                style: const TextStyle(
                                    color: Colors.white54, fontSize: 12),
                              ),
                              onChanged: (v) => setSt(() => endCurrentSong = v),
                            ),
                            const Divider(color: Colors.white12, height: 8),
                            ...[
                              (
                                AppLocalizations.of(ctx)!.sleepTimerMinutes(15),
                                const Duration(minutes: 15),
                              ),
                              (
                                AppLocalizations.of(ctx)!.sleepTimerMinutes(30),
                                const Duration(minutes: 30),
                              ),
                              (
                                AppLocalizations.of(ctx)!.sleepTimerMinutes(45),
                                const Duration(minutes: 45),
                              ),
                              (
                                AppLocalizations.of(ctx)!.sleepTimerHours(1),
                                const Duration(hours: 1),
                              ),
                              (
                                AppLocalizations.of(ctx)!.sleepTimerHours(2),
                                const Duration(hours: 2),
                              ),
                            ].map(
                              (opt) => ListTile(
                                title: Text(opt.$1,
                                    style:
                                        const TextStyle(color: Colors.white)),
                                onTap: () {
                                  Navigator.pop(sheetCtx);
                                  player.setSleepTimer(
                                    opt.$2,
                                    endCurrentSong: endCurrentSong,
                                    fadeOut: fadeOut,
                                    fadeDurationSeconds: fadeOutSeconds,
                                  );
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        AppLocalizations.of(context)!
                                            .sleepTimerSetFor(opt.$1),
                                      ),
                                      duration: const Duration(seconds: 2),
                                    ),
                                  );
                                },
                              ),
                            ),
                            ListTile(
                              leading: const Icon(CupertinoIcons.timer,
                                  color: Colors.white70),
                              title: Text(
                                AppLocalizations.of(ctx)!.customDuration,
                                style: const TextStyle(color: Colors.white),
                              ),
                              onTap: () {
                                Navigator.pop(sheetCtx);
                                int minutes = 30;
                                showDialog(
                                  context: context,
                                  builder: (dlgCtx) => StatefulBuilder(
                                    builder: (dlgCtx, dlgSetSt) => AlertDialog(
                                      backgroundColor: AppTheme.darkSurface,
                                      title: Text(
                                        AppLocalizations.of(dlgCtx)!
                                            .customSleepTimer,
                                        style: const TextStyle(
                                            color: Colors.white),
                                      ),
                                      content: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            AppLocalizations.of(dlgCtx)!
                                                .sleepTimerMinutes(minutes),
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 24,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          Slider(
                                            value: minutes.toDouble(),
                                            min: 1,
                                            max: 180,
                                            divisions: 179,
                                            activeColor: AppTheme.appleMusicRed,
                                            onChanged: (v) => dlgSetSt(
                                                () => minutes = v.round()),
                                          ),
                                        ],
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.pop(dlgCtx),
                                          child: Text(
                                            AppLocalizations.of(dlgCtx)!.cancel,
                                            style: const TextStyle(
                                                color: Colors.white54),
                                          ),
                                        ),
                                        TextButton(
                                          onPressed: () {
                                            Navigator.pop(dlgCtx);
                                            player.setSleepTimer(
                                              Duration(minutes: minutes),
                                              endCurrentSong: endCurrentSong,
                                              fadeOut: fadeOut,
                                              fadeDurationSeconds:
                                                  fadeOutSeconds,
                                            );
                                            ScaffoldMessenger.of(context)
                                                .showSnackBar(
                                              SnackBar(
                                                content: Text(
                                                  AppLocalizations.of(context)!
                                                      .sleepTimerSetFor(
                                                    AppLocalizations.of(
                                                            context)!
                                                        .sleepTimerMinutes(
                                                            minutes),
                                                  ),
                                                ),
                                                duration:
                                                    const Duration(seconds: 2),
                                              ),
                                            );
                                          },
                                          child: Text(
                                            AppLocalizations.of(dlgCtx)!.set,
                                            style: const TextStyle(
                                                color: AppTheme.appleMusicRed),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                            if (player.hasSleepTimer)
                              ListTile(
                                leading: const Icon(
                                  CupertinoIcons.xmark_circle,
                                  color: AppTheme.appleMusicRed,
                                ),
                                title: Text(
                                  AppLocalizations.of(ctx)!.cancelTimer,
                                  style: const TextStyle(
                                      color: AppTheme.appleMusicRed),
                                ),
                                onTap: () {
                                  Navigator.pop(sheetCtx);
                                  player.setSleepTimer(Duration.zero);
                                },
                              ),
                            const SizedBox(height: 16),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              );
            },
            icon: Icon(
              CupertinoIcons.moon_zzz,
              color: hasTimer
                  ? AppTheme.appleMusicRed
                  : Colors.white.withValues(alpha: 0.7),
              size: 22,
            ),
            padding: const EdgeInsets.all(8),
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          ),
        ),
        // Clip 40s (video shots)
        IconButton(
          onPressed: () {
            final song = context.read<PlayerProvider>().currentSong;
            if (song == null) return;
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => ClipStageScreen(song: song)),
            );
          },
          icon: Icon(
            CupertinoIcons.videocam_fill,
            color: Colors.white.withValues(alpha: 0.7),
            size: 22,
          ),
          padding: const EdgeInsets.all(8),
          constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
        ),
        // Shuffle
        Selector<PlayerProvider, bool>(
          selector: (_, p) => p.shuffleEnabled,
          builder: (context, shuffleEnabled, _) => IconButton(
            onPressed: () => context.read<PlayerProvider>().toggleShuffle(),
            icon: Icon(
              CupertinoIcons.shuffle,
              color: shuffleEnabled
                  ? AppTheme.appleMusicRed
                  : Colors.white.withValues(alpha: 0.7),
              size: 22,
            ),
            padding: const EdgeInsets.all(8),
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          ),
        ),
      ],
    );
  }
}

class _VolumeSlider extends StatefulWidget {
  const _VolumeSlider();

  @override
  State<_VolumeSlider> createState() => _VolumeSliderState();
}

class _VolumeSliderState extends State<_VolumeSlider> {
  bool _isDragging = false;
  double _dragValue = 0.0;
  double _systemVolume = 0.5;
  StreamSubscription<double>? _volumeSubscription;

  // Serialise remote volume commits: store the latest desired value and run
  // one async write loop at a time so out-of-order responses can't snap the
  // renderer back to a stale level during a fast drag.
  double? _pendingRemoteVolume;
  bool _remoteCommitInProgress = false;

  @override
  void initState() {
    super.initState();
    _initVolumeController();
  }

  Future<void> _initVolumeController() async {
    VolumeController.instance.showSystemUI = false;

    _systemVolume = await VolumeController.instance.getVolume();
    if (mounted) setState(() {});

    _volumeSubscription = VolumeController.instance.addListener((volume) {
      if (mounted && !_isDragging) {
        setState(() {
          _systemVolume = volume;
        });
      }
    });
  }

  @override
  void dispose() {
    _volumeSubscription?.cancel();
    super.dispose();
  }

  void _applyVolume(double newVolume, PlayerProvider provider, bool isRemote) {
    setState(() {
      _dragValue = newVolume;
      if (!isRemote) _systemVolume = newVolume;
    });
    if (isRemote) {
      // Queue the value and let a single async loop drain the queue so rapid
      // drag ticks never result in out-of-order writes reaching the renderer.
      _pendingRemoteVolume = newVolume;
      _drainRemoteVolume(provider);
    } else {
      VolumeController.instance.setVolume(newVolume);
    }
  }

  Future<void> _drainRemoteVolume(PlayerProvider provider) async {
    if (_remoteCommitInProgress) return;
    _remoteCommitInProgress = true;
    try {
      while (_pendingRemoteVolume != null) {
        final value = _pendingRemoteVolume!;
        _pendingRemoteVolume = null;
        await provider.setVolume(value);
      }
    } finally {
      _remoteCommitInProgress = false;
    }
  }

  void _updateVolumeFromPosition(
    Offset localPosition,
    double width,
    PlayerProvider provider,
    bool isRemote,
  ) {
    final newVolume = (localPosition.dx / width).clamp(0.0, 1.0);
    _applyVolume(newVolume, provider, isRemote);
  }

  @override
  Widget build(BuildContext context) {
    // Consumer so the slider re-reads provider.volume on each UPnP poll tick.
    return Consumer<PlayerProvider>(
      builder: (context, provider, _) {
        final isRemote = provider.isRemotePlayback;
        final currentVolume = isRemote ? provider.volume : _systemVolume;
        final displayVolume = _isDragging ? _dragValue : currentVolume;

        return Row(
          children: [
            GestureDetector(
              onTap: () => _applyVolume(0.0, provider, isRemote),
              child: Icon(
                displayVolume <= 0.01
                    ? CupertinoIcons.speaker_slash_fill
                    : CupertinoIcons.speaker_1_fill,
                color: Colors.white.withValues(alpha: 0.7),
                size: 20,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final trackWidth = constraints.maxWidth;

                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragStart: (details) {
                      setState(() {
                        _isDragging = true;
                        _dragValue = currentVolume;
                      });
                      _updateVolumeFromPosition(
                        details.localPosition,
                        trackWidth,
                        provider,
                        isRemote,
                      );
                    },
                    onHorizontalDragUpdate: (details) {
                      _updateVolumeFromPosition(
                        details.localPosition,
                        trackWidth,
                        provider,
                        isRemote,
                      );
                    },
                    onHorizontalDragEnd: (details) {
                      setState(() => _isDragging = false);
                    },
                    onTapDown: (details) {
                      _updateVolumeFromPosition(
                        details.localPosition,
                        trackWidth,
                        provider,
                        isRemote,
                      );
                    },
                    child: SizedBox(
                      height: 44,
                      child: Center(
                        child: Stack(
                          alignment: Alignment.centerLeft,
                          children: [
                            // Background track
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 150),
                              curve: Curves.easeOut,
                              height: _isDragging ? 5 : 3,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.25),
                                borderRadius: BorderRadius.circular(
                                  _isDragging ? 2.5 : 1.5,
                                ),
                              ),
                            ),
                            // Active track
                            FractionallySizedBox(
                              widthFactor: displayVolume.clamp(0.0, 1.0),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 150),
                                curve: Curves.easeOut,
                                height: _isDragging ? 5 : 3,
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(
                                    _isDragging ? 2.5 : 1.5,
                                  ),
                                  boxShadow: _isDragging
                                      ? [
                                          BoxShadow(
                                            color: Colors.white.withValues(
                                              alpha: 0.4,
                                            ),
                                            blurRadius: 8,
                                            spreadRadius: 1,
                                          ),
                                        ]
                                      : null,
                                ),
                              ),
                            ),
                            // Thumb
                            Positioned(
                              left: ((trackWidth *
                                          displayVolume.clamp(0.0, 1.0)) -
                                      (_isDragging ? 14 : 6))
                                  .clamp(
                                0.0,
                                trackWidth - (_isDragging ? 28 : 12),
                              ),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 150),
                                curve: Curves.easeOut,
                                width: _isDragging ? 28 : 12,
                                height: _isDragging ? 28 : 12,
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  shape: BoxShape.circle,
                                  boxShadow: _isDragging
                                      ? [
                                          BoxShadow(
                                            color: Colors.black.withValues(
                                              alpha: 0.25,
                                            ),
                                            blurRadius: 12,
                                            spreadRadius: 2,
                                          ),
                                        ]
                                      : [
                                          BoxShadow(
                                            color: Colors.black.withValues(
                                              alpha: 0.15,
                                            ),
                                            blurRadius: 4,
                                          ),
                                        ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 12),
            GestureDetector(
              onTap: () => _applyVolume(1.0, provider, isRemote),
              child: Icon(
                CupertinoIcons.speaker_3_fill,
                color: Colors.white.withValues(alpha: 0.7),
                size: 20,
              ),
            ),
          ],
        );
      },
    );
  }
}

void _showQueueWithAutoScroll(BuildContext context) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (context) => const _QueueSheet(autoScrollToCurrent: true),
  );
}

class _QueueSheet extends StatefulWidget {
  final bool autoScrollToCurrent;
  const _QueueSheet({this.autoScrollToCurrent = false});

  @override
  State<_QueueSheet> createState() => _QueueSheetState();
}

class _QueueSheetState extends State<_QueueSheet> {
  bool _hasScrolled = false;

  void _scrollToCurrent(ScrollController controller) {
    if (_hasScrolled || !widget.autoScrollToCurrent) return;
    final provider = Provider.of<PlayerProvider>(context, listen: false);
    final currentIndex = provider.currentIndex;
    if (currentIndex <= 0 || !controller.hasClients) return;
    _hasScrolled = true;
    final targetOffset = (currentIndex * 72.0) - 200.0;
    controller.animateTo(
      targetOffset.clamp(0.0, controller.position.maxScrollExtent),
      duration: const Duration(milliseconds: 400),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (context, scrollController) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scrollToCurrent(scrollController);
        });
        return Container(
          decoration: const BoxDecoration(
            color: AppTheme.darkSurface,
            borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
          ),
          child: Column(
            children: [
              const SizedBox(height: 8),
              GestureDetector(
                onTap: () => Navigator.of(context).pop(),
                behavior: HitTestBehavior.opaque,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 36,
                      height: 5,
                      decoration: BoxDecoration(
                        color: AppTheme.darkDivider,
                        borderRadius: BorderRadius.circular(2.5),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Text(
                            AppLocalizations.of(context)!.playingNext,
                            textAlign: TextAlign.center,
                            style: Theme.of(context)
                                .textTheme
                                .headlineMedium
                                ?.copyWith(
                                  color: Colors.white,
                                ),
                          ),
                        ),
                      ],
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: () {
                          context.read<PlayerProvider>().clearQueue();
                          Navigator.of(context).pop();
                        },
                        icon: const Icon(
                          Icons.delete_sweep_outlined,
                          color: Colors.white70,
                          size: 20,
                        ),
                        label: const Text(
                          'Clear',
                          style: TextStyle(color: Colors.white70),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
              Expanded(
                child: SafeArea(
                  top: false,
                  child: Selector<PlayerProvider, (List<Song>, int)>(
                    selector: (_, p) => (p.queue, p.currentIndex),
                    builder: (context, data, _) {
                      final (queue, currentIndex) = data;
                      final provider = context.read<PlayerProvider>();

                      return ReorderableListView.builder(
                        scrollController: scrollController,
                        itemCount: queue.length,
                        buildDefaultDragHandles: false,
                        onReorder: provider.reorderQueue,
                        proxyDecorator: (child, index, animation) =>
                            AnimatedBuilder(
                          animation: animation,
                          builder: (context, child) {
                            final elevationValue =
                                Tween<double>(begin: 0.0, end: 6.0)
                                    .animate(animation)
                                    .value;
                            return Material(
                              elevation: elevationValue,
                              color: Colors.transparent,
                              shadowColor: Colors.black.withValues(alpha: 0.3),
                              child: child,
                            );
                          },
                          child: child,
                        ),
                        itemBuilder: (context, index) {
                          final song = queue[index];
                          final isPlaying = index == currentIndex;

                          return ListTile(
                            key: ValueKey(song.id),
                            leading: isPlaying
                                ? const Icon(
                                    Icons.equalizer_rounded,
                                    color: AppTheme.appleMusicRed,
                                  )
                                : Text(
                                    '${index + 1}',
                                    style: const TextStyle(
                                      color: AppTheme.lightSecondaryText,
                                    ),
                                  ),
                            title: Text(
                              song.title,
                              style: TextStyle(
                                color: isPlaying
                                    ? AppTheme.appleMusicRed
                                    : Colors.white,
                                fontWeight: isPlaying ? FontWeight.w600 : null,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              song.artist ?? '',
                              style: const TextStyle(
                                color: AppTheme.lightSecondaryText,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(
                                    Icons.remove_circle_outline,
                                    color: Colors.white70,
                                  ),
                                  onPressed: () =>
                                      provider.removeFromQueue(index),
                                ),
                                ReorderableDragStartListener(
                                  index: index,
                                  child: const Icon(
                                    Icons.drag_handle,
                                    color: Colors.white38,
                                  ),
                                ),
                              ],
                            ),
                            onTap: () => provider.skipToIndex(index),
                          );
                        },
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SimilarTracksSection extends StatefulWidget {
  final Song song;
  const _SimilarTracksSection({required this.song});

  @override
  State<_SimilarTracksSection> createState() => _SimilarTracksSectionState();
}

class _SimilarTracksSectionState extends State<_SimilarTracksSection> {
  List<Song> _similarTracks = [];
  bool _isLoading = true;
  bool _hasError = false;

  @override
  void initState() {
    super.initState();
    _loadSimilarTracks();
  }

  @override
  void didUpdateWidget(_SimilarTracksSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.song.id != widget.song.id) {
      _loadSimilarTracks();
    }
  }

  Future<void> _loadSimilarTracks() async {
    if (!mounted) return;
    setState(() {
      _isLoading = true;
      _hasError = false;
    });

    try {
      final subsonicService =
          Provider.of<SubsonicService>(context, listen: false);
      final similar = await subsonicService.getSimilarSongs(
        widget.song.id,
        count: 10,
      );
      if (mounted) {
        setState(() {
          _similarTracks = similar;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _hasError = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 16),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
                strokeWidth: 2, color: Colors.white54),
          ),
        ),
      );
    }

    if (_hasError || _similarTracks.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            'Похожие треки',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.7),
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 80,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: _similarTracks.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final track = _similarTracks[index];
              return _SimilarTrackItem(
                song: track,
                onTap: () {
                  context.read<PlayerProvider>().playSong(
                        track,
                        playlist: _similarTracks,
                        startIndex: index,
                      );
                },
                onLike: () {
                  context.read<PlayerProvider>().toggleFavoriteForSong(track);
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

class _SimilarTrackItem extends StatelessWidget {
  final Song song;
  final VoidCallback onTap;
  final VoidCallback onLike;

  const _SimilarTrackItem({
    required this.song,
    required this.onTap,
    required this.onLike,
  });

  @override
  Widget build(BuildContext context) {
    String? coverUrl;
    if (song.coverArt != null) {
      final ca = song.coverArt!;
      if (ca.startsWith('http://') || ca.startsWith('https://')) {
        coverUrl = ca;
      } else if (isLocalFilePath(ca)) {
        coverUrl = ca;
      } else {
        final subsonicService =
            Provider.of<SubsonicService>(context, listen: false);
        coverUrl = subsonicService.getCoverArtUrl(ca, size: 100);
      }
    }

    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 200,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
        ),
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            // Album art
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                color: Colors.white.withValues(alpha: 0.1),
              ),
              clipBehavior: Clip.antiAlias,
              child: coverUrl != null
                  ? (isLocalFilePath(coverUrl)
                      ? Image.file(File(coverUrl), fit: BoxFit.cover)
                      : CachedNetworkImage(
                          imageUrl: coverUrl,
                          fit: BoxFit.cover,
                          fadeInDuration: Duration.zero,
                          fadeOutDuration: Duration.zero,
                          errorWidget: (_, __, ___) => const Icon(
                            Icons.music_note,
                            color: Colors.white38,
                            size: 24,
                          ),
                        ))
                  : const Icon(
                      Icons.music_note,
                      color: Colors.white38,
                      size: 24,
                    ),
            ),
            const SizedBox(width: 8),
            // Song info
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    song.title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    song.artist ?? '',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.6),
                      fontSize: 11,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            // Like button
            IconButton(
              onPressed: onLike,
              icon: Icon(
                song.starred == true
                    ? CupertinoIcons.heart_fill
                    : CupertinoIcons.heart,
                color: song.starred == true
                    ? AppTheme.appleMusicRed
                    : Colors.white.withValues(alpha: 0.5),
                size: 16,
              ),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            ),
          ],
        ),
      ),
    );
  }
}
