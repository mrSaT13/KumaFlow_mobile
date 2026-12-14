import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:provider/provider.dart';
import '../services/theme_service.dart';
import '../services/settings_mode_service.dart';
import '../l10n/app_localizations.dart';
import 'settings_playback_tab.dart';
import 'settings_storage_tab.dart';
import 'settings_server_tab.dart';
import 'settings_display_tab.dart';
import 'settings_about_tab.dart';
import 'settings_ml_tab.dart';
import 'settings_integrations_tab.dart';
import '../theme/app_theme.dart';

/// Описание вкладки настроек: id нужен, чтобы сохранить позицию при
/// переключении режима «Просто / Продвинутое» (длина TabBar меняется).
class _SettingsTabSpec {
  final String id;
  final Widget tab;
  final Widget body;
  const _SettingsTabSpec(this.id, this.tab, this.body);
}

class SettingsScreen extends StatefulWidget {
  final int initialTab;
  const SettingsScreen({super.key, this.initialTab = 0});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  late bool _simple;
  String _currentId = 'playback';

  bool get _isDark => Theme.of(context).brightness == Brightness.dark;

  @override
  void initState() {
    super.initState();
    _simple = SettingsModeService.isSimple;
    // ML — поверхность продвинутого режима. Если сюда пришли по ссылке
    // (initialTab == 5), автоматически включаем продвинутый, иначе вкладки
    // просто не существует и пользователь попадёт не туда.
    if (widget.initialTab == 5 && _simple) {
      _simple = false;
      SettingsModeService.setSimple(false);
    }
    _tabController = TabController(
      length: _count,
      vsync: this,
      initialIndex: _mapLegacyIndex(widget.initialTab),
    );
    _attachTabListener();
    _currentId = _ids[_tabController.index.clamp(0, _ids.length - 1)];
    SettingsModeService.simple.addListener(_onModeChanged);
  }

  int get _count => _simple ? 5 : 7;

  /// Порядок вкладок по режимам. Держим отдельным списком id, чтобы при
  /// переключении режима вернуться на ту же смысловую вкладку.
  List<String> get _ids => _simple
      ? const ['playback', 'storage', 'server', 'display', 'integrations']
      : const [
          'playback', 'storage', 'server', 'display', 'about', 'ml',
          'integrations',
        ];

  void _attachTabListener() {
    _tabController.addListener(() {
      if (!mounted) return;
      final ids = _ids;
      if (_tabController.index < ids.length) {
        _currentId = ids[_tabController.index];
      }
    });
  }

  /// Старые индексы: 0 playback, 1 storage, 2 server, 3 display, 4 about,
  /// 5 ML, 6 integrations. В простом режиме «about» живёт внутри «Сервер».
  int _mapLegacyIndex(int legacy) {
    if (!_simple) return legacy.clamp(0, 6);
    if (legacy == 6) return 4; // integrations
    if (legacy == 4) return 2; // about -> сервер
    return legacy.clamp(0, 4);
  }

  void _onModeChanged() {
    final next = SettingsModeService.isSimple;
    if (next == _simple || !mounted) return;
    final keepId = _currentId;
    setState(() {
      _simple = next;
      _tabController.dispose();
      final ids = _ids;
      _tabController = TabController(
        length: _count,
        vsync: this,
        initialIndex: ids.indexOf(keepId).clamp(0, ids.length - 1),
      );
      _attachTabListener();
      _currentId = ids.contains(keepId) ? keepId : ids.first;
    });
  }

  /// Пять понятных групп в простом режиме, все семь вкладок — в продвинутом.
  List<_SettingsTabSpec> get _specs {
    final l10n = AppLocalizations.of(context)!;
    final specs = <_SettingsTabSpec>[
      _SettingsTabSpec(
        'playback',
        Tab(icon: const Icon(CupertinoIcons.play_circle, size: 20), text: l10n.tabPlayback),
        SettingsPlaybackTab(simple: _simple),
      ),
      _SettingsTabSpec(
        'storage',
        Tab(icon: const Icon(CupertinoIcons.folder, size: 20), text: l10n.tabStorage),
        SettingsStorageTab(simple: _simple),
      ),
      _SettingsTabSpec(
        'server',
        Tab(icon: const Icon(CupertinoIcons.cloud, size: 20), text: l10n.tabServer),
        SettingsServerTab(simple: _simple),
      ),
      _SettingsTabSpec(
        'display',
        Tab(icon: const Icon(CupertinoIcons.paintbrush, size: 20), text: l10n.tabDisplay),
        SettingsDisplayTab(simple: _simple),
      ),
    ];
    if (!_simple) {
      specs.add(_SettingsTabSpec(
        'about',
        Tab(icon: const Icon(CupertinoIcons.info, size: 20), text: l10n.tabAbout),
        const SettingsAboutTab(),
      ));
      specs.add(const _SettingsTabSpec(
        'ml',
        Tab(icon: Icon(CupertinoIcons.sparkles, size: 20), text: 'ML'),
        SettingsMlTab(),
      ));
    }
    specs.add(_SettingsTabSpec(
      'integrations',
      Tab(
        icon: const Icon(CupertinoIcons.link, size: 20),
        text: _simple ? 'KumaFlow Brain' : 'Интеграции',
      ),
      SettingsIntegrationsTab(simple: _simple),
    ));
    return specs;
  }

  @override
  void dispose() {
    SettingsModeService.simple.removeListener(_onModeChanged);
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final intensity = context.select<ThemeService, double>((t) => t.gradientIntensity);
    final l10n = AppLocalizations.of(context)!;
    final accentColor =
        context.select<ThemeService, Color>((t) => t.accentColor.color);
    final specs = _specs;

    final tabBar = TabBar(
      controller: _tabController,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      indicatorColor: Theme.of(context).colorScheme.primary,
      labelColor: Theme.of(context).colorScheme.primary,
      unselectedLabelColor:
          _isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText,
      labelStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      unselectedLabelStyle:
          const TextStyle(fontSize: 14, fontWeight: FontWeight.w400),
      tabs: [for (final s in specs) s.tab],
    );

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        title: Text(l10n.settingsTitle),
        centerTitle: false,
        backgroundColor: _isDark
            ? const Color(0xFF121212).withValues(alpha: 0.72)
            : Colors.white.withValues(alpha: 0.82),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 8,
        shadowColor: Colors.black.withValues(alpha: 0.35),
        flexibleSpace: ClipRect(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    accentColor.withValues(alpha: (_isDark ? 0.40 : 0.20) * intensity),
                    accentColor.withValues(alpha: (_isDark ? 0.16 : 0.08) * intensity),
                    (_isDark ? Colors.black : Colors.white)
                        .withValues(alpha: 0.0),
                  ],
                  stops: const [0.0, 0.55, 1.0],
                ),
                border: Border(
                  bottom: BorderSide(
                    color: _isDark
                        ? Colors.white.withValues(alpha: 0.08)
                        : Colors.black.withValues(alpha: 0.07),
                    width: 1,
                  ),
                ),
              ),
            ),
          ),
        ),
        // Переключатель режима + вкладки. Height считается от самого TabBar,
        // чтобы не поймать overflow на разных размерах экрана.
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(tabBar.preferredSize.height + 52),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment<bool>(
                            value: true,
                            label: Text('Просто'),
                            icon: Icon(CupertinoIcons.sparkles, size: 16),
                          ),
                          ButtonSegment<bool>(
                            value: false,
                            label: Text('Продвинутое'),
                            icon: Icon(CupertinoIcons.slider_horizontal_3, size: 16),
                          ),
                        ],
                        selected: {_simple},
                        showSelectedIcon: false,
                        onSelectionChanged: (v) {
                          SettingsModeService.setSimple(v.first);
                        },
                        style: ButtonStyle(
                          visualDensity: VisualDensity.compact,
                          textStyle: WidgetStateProperty.all(
                            const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              tabBar,
            ],
          ),
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [for (final s in specs) s.body],
      ),
    );
  }
}
