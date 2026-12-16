import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:file_picker/file_picker.dart';
import '../l10n/app_localizations.dart';
import '../models/server_config.dart';
import '../providers/auth_provider.dart';
import '../services/local_music_service.dart';
import '../services/kumaflow_brain/kumaflow_brain_client.dart';
import '../services/kumaflow_brain/kumaflow_brain_settings.dart';
import '../services/theme_service.dart';
import '../theme/app_theme.dart';
import '../utils/screen_helper.dart';
import '../widgets/app_gradient_background.dart';

enum _LoginErrorType {
  ssl,
  credentials,
  notFound,
  timeout,
  connection,
  format,
  generic,
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _serverController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _apiKeyController = TextEditingController();
  final _serverFocusNode = FocusNode();
  final _usernameFocusNode = FocusNode();
  final _passwordFocusNode = FocusNode();
  final _apiKeyFocusNode = FocusNode();
  bool _useLegacyAuth = false;
  bool _useApiKeyAuth = false;
  bool _allowSelfSignedCertificates = false;
  bool _obscurePassword = true;
  bool _obscureApiKey = true;
  bool _showAdvancedOptions = false;
  String _serverFamily = 'subsonic'; // 'subsonic' | 'jellyfin' | 'youtube'
  String? _customCertificatePath;
  String? _customCertificateName;
  final _profileNameController = TextEditingController();
  
  String? _clientCertificatePath;
  String? _clientCertificateName;
  final _clientCertPasswordController = TextEditingController();
  bool _obscureClientCertPassword = true;
  bool _isScanning = false;
  double _scanProgress = 0.0;
  String _scanStatus = '';

  String? _loginError;

  // ── KumaFlow Brain (необязательно, до холодного старта) ──────────────
  // Если тут подключить мозг, после входа приложение не будет спрашивать
  // жанры/артистов: холодный старт возьмётся из профиля мозга. Пропуск —
  // обычный локальный холодный старт.
  final _brainUrlController = TextEditingController();
  final _brainTokenController = TextEditingController();
  final _brainUserIdController = TextEditingController();
  KumaFlowBrainSettings? _brainSettings;
  bool _brainInit = false;
  bool _brainExpanded = false;
  bool _brainBusy = false;
  String? _brainStatus;
  bool _pendingProfileApplied = false;

  @override
  void initState() {
    super.initState();
    
    _serverController.addListener(_clearError);
    _usernameController.addListener(_clearError);
    _passwordController.addListener(_clearError);
    _apiKeyController.addListener(_clearError);
    _profileNameController.addListener(_clearError);
  }

  /// Поля мозга заполняем из сохранённых настроек (могут догрузиться уже
  /// после первого кадра — поэтому подписка на настройки).
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Профиль, для которого не нашёлся пароль: форма уже заполнена,
    // пользователю остаётся ввести пароль.
    if (!_pendingProfileApplied) {
      _pendingProfileApplied = true;
      try {
        final auth = Provider.of<AuthProvider>(context, listen: false);
        final pending = auth.pendingProfileForLogin;
        if (pending != null) {
          auth.clearPendingProfileForLogin();
          _serverController.text = pending.serverUrl;
          _usernameController.text = pending.username;
          _passwordController.clear();
          _profileNameController.text = pending.name ?? '';
          _serverFamily =
              pending.serverFamily == 'jellyfin' ? 'jellyfin' : 'subsonic';
          final apiKey = (pending.subsonicApiKey ?? '').trim();
          _useApiKeyAuth = apiKey.isNotEmpty;
          _apiKeyController.text = apiKey;
          _loginError = 'Введите пароль для профиля ${pending.username} — '
              'он не был сохранён на устройстве.';
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            if (apiKey.isEmpty) _passwordFocusNode.requestFocus();
          });
        }
      } catch (_) {}
    }
    if (_brainInit) return;
    _brainInit = true;
    try {
      final s = Provider.of<KumaFlowBrainSettings>(context, listen: false);
      _brainSettings = s;
      _applyBrainSettings(s);
      s.addListener(_onBrainSettingsChanged);
    } catch (_) {}
  }

  void _applyBrainSettings(KumaFlowBrainSettings s) {
    if (s.baseUrl.isNotEmpty && _brainUrlController.text.isEmpty) {
      _brainUrlController.text = s.baseUrl;
    }
    if (s.apiToken.isNotEmpty && _brainTokenController.text.isEmpty) {
      _brainTokenController.text = s.apiToken;
    }
    if (s.userId.isNotEmpty && _brainUserIdController.text.isEmpty) {
      _brainUserIdController.text = s.userId;
    }
    if (s.isActive) {
      _brainExpanded = false;
      _brainStatus = 'Подключён: ${s.baseUrl}';
    }
  }

  void _onBrainSettingsChanged() {
    if (!mounted) return;
    final s = _brainSettings;
    if (s == null) return;
    if (s.isActive && !_brainBusy) {
      setState(() => _applyBrainSettings(s));
    }
  }

  Future<void> _connectBrain() async {
    final s = _brainSettings;
    if (s == null || _brainBusy) return;
    final url = _brainUrlController.text.trim();
    if (url.isEmpty) {
      setState(() => _brainStatus = 'Укажи URL KumaFlow Brain');
      return;
    }
    final normUrl = (url.startsWith('http://') || url.startsWith('https://'))
        ? url
        : 'http://$url';
    setState(() {
      _brainBusy = true;
      _brainStatus = 'Проверяем сервер…';
    });
    try {
      await s.setBaseUrl(normUrl);
      await s.setApiToken(_brainTokenController.text.trim());
      final c = KumaFlowBrainClient(s.normalizedBaseUrl,
          baseUrls: s.baseUrls, authToken: s.apiToken);
      final ok = await c.ping().timeout(const Duration(seconds: 8));
      if (!ok) {
        throw KumaFlowBrainException('сервер не ответил: $url');
      }
      var id = _brainUserIdController.text.trim();
      if (id.isEmpty) id = s.userId.trim();
      if (id.isEmpty) {
        // Раз мозг знает сервер, user_id обычно резолвится по тем же
        // логину/паролю, что введены для Navidrome выше.
        final u = _usernameController.text.trim();
        final p = _passwordController.text;
        final apiKey = _apiKeyController.text.trim();
        if (u.isEmpty || (p.isEmpty && apiKey.isEmpty)) {
          throw KumaFlowBrainException(
              'впиши логин/пароль сервера выше или user_id');
        }
        final res = await c
            .byCredentials(u, p.isNotEmpty ? p : apiKey)
            .timeout(const Duration(seconds: 10));
        final user = res['user'];
        id = ((user is Map ? (user['id'] ?? user['user_id']) : res['user_id'])
                    ?.toString() ??
                '')
            .trim();
        if (id.isEmpty) {
          throw KumaFlowBrainException('мозг не вернул user_id');
        }
        await s.setUser(id, u);
        _brainUserIdController.text = id;
      } else {
        await s.setUser(id, _usernameController.text.trim());
      }
      // Профиль должен читаться — холодный старт строим именно из него.
      var hasTaste = true;
      try {
        final prof = await c
            .getProfile(id)
            .timeout(const Duration(seconds: 10));
        final g = prof['preferredGenres'];
        final a = prof['preferredArtists'];
        hasTaste = prof['ok'] == true &&
            ((g is Map && g.isNotEmpty) || (a is Map && a.isNotEmpty));
      } catch (_) {
        hasTaste = false;
      }
      await s.setEnabled(true);
      if (!mounted) return;
      setState(() {
        _brainStatus = hasTaste
            ? 'Подключено. Холодный старт возьмём из мозга.'
            : 'Подключено, но профиль мозга пока пуст — холодный старт локальный.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _brainStatus = 'Ошибка: $e');
    } finally {
      if (mounted) setState(() => _brainBusy = false);
    }
  }

  void _clearError() {
    if (_loginError != null && mounted) {
      setState(() => _loginError = null);
    }
  }

  _LoginErrorType _categoriseError(String message) {
    final lower = message.toLowerCase();
    if (lower.contains('ssl') ||
        lower.contains('certificate') ||
        lower.contains('handshake') ||
        lower.contains('tls')) {
      return _LoginErrorType.ssl;
    }
    if (lower.contains('invalid username') ||
        lower.contains('wrong password') ||
        lower.contains('unauthorized') ||
        lower.contains('401')) {
      return _LoginErrorType.credentials;
    }
    if (lower.contains('not found') ||
        lower.contains('404') ||
        lower.contains('url path')) {
      return _LoginErrorType.notFound;
    }
    if (lower.contains('timed out') || lower.contains('timeout')) {
      return _LoginErrorType.timeout;
    }
    if (lower.contains('cannot connect') ||
        lower.contains('connection refused') ||
        lower.contains('network') ||
        lower.contains('socket')) {
      return _LoginErrorType.connection;
    }
    if (lower.contains('url format') || lower.contains('http')) {
      return _LoginErrorType.format;
    }
    return _LoginErrorType.generic;
  }

  Widget _buildErrorCard(ThemeData theme) {
    final error = _loginError;
    if (error == null) return const SizedBox.shrink();

    final type = _categoriseError(error);

    IconData icon;
    Color color;
    String? hint;

    switch (type) {
      case _LoginErrorType.ssl:
        icon = CupertinoIcons.lock_slash;
        color = const Color(0xFFFF9500); 
        if (!_allowSelfSignedCertificates) {
          hint = 'Try enabling "Allow Self-Signed Certificates" below.';
        }
      case _LoginErrorType.credentials:
        icon = CupertinoIcons.person_badge_minus;
        color = AppTheme.loginAccent;
        hint = 'Check your username and password and try again.';
      case _LoginErrorType.notFound:
        icon = CupertinoIcons.question_circle;
        color = const Color(0xFFFF9500);
        hint = 'Verify the server URL path (e.g. /navidrome, /airsonic).';
      case _LoginErrorType.timeout:
        icon = CupertinoIcons.timer;
        color = const Color(0xFFFF9500);
        hint = 'The server took too long to respond. Check your network.';
      case _LoginErrorType.connection:
        icon = CupertinoIcons.wifi_slash;
        color = const Color(0xFFFF9500);
        hint = null;
      case _LoginErrorType.format:
        icon = CupertinoIcons.link;
        color = const Color(0xFFFF9500);
        hint = 'URL must start with http:// or https://';
      case _LoginErrorType.generic:
        icon = CupertinoIcons.exclamationmark_triangle;
        color = AppTheme.loginAccent;
        hint = null;
    }

    return AnimatedSize(
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
      child: Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, color: color, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: SelectableText(
                    error,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: color,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.copy_rounded, size: 16, color: color.withValues(alpha: 0.7)),
                  tooltip: 'Copy error',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: error));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Error copied to clipboard'),
                        duration: Duration(seconds: 2),
                        behavior: SnackBarBehavior.floating,
                        width: 260,
                      ),
                    );
                  },
                ),
              ],
            ),
            if (hint != null) ...[
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: Text(
                  hint,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: color.withValues(alpha: 0.85),
                  ),
                ),
              ),
            ],
            
            if (type == _LoginErrorType.ssl &&
                !_allowSelfSignedCertificates) ...[
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.only(left: 30),
                child: GestureDetector(
                  onTap: () {
                    setState(() {
                      _allowSelfSignedCertificates = true;
                      _loginError = null;
                    });
                  },
                  child: Text(
                    Platform.isIOS || Platform.isAndroid
                        ? 'Tap to enable self-signed certificates'
                        : 'Click to enable self-signed certificates',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: color,
                      fontWeight: FontWeight.w600,
                      decoration: TextDecoration.underline,
                      decorationColor: color,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Необязательная карточка KumaFlow Brain в первичной настройке сервера.
  /// Подключил — после входа холодный старт придёт из мозга; пропустил —
  /// обычный локальный онбординг.
  Widget _buildBrainCard(ThemeData theme) {
    final s = _brainSettings;
    final active = s?.isActive == true;
    final isDark = theme.brightness == Brightness.dark;
    final secondary =
        isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? AppTheme.darkSurface : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: active
              ? const Color(0xFF34C759).withValues(alpha: 0.55)
              : (isDark ? AppTheme.darkDivider : AppTheme.lightDivider),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(() => _brainExpanded = !_brainExpanded),
            borderRadius: BorderRadius.circular(8),
            child: Row(
              children: [
                Icon(Icons.psychology_rounded,
                    size: 20,
                    color: active ? const Color(0xFF34C759) : secondary),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('KumaFlow Brain',
                          style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Text(
                        active
                            ? 'Подключён: ${s?.baseUrl ?? ''}'
                            : 'Необязательно: холодный старт из мозга, без выбора жанров',
                        style: TextStyle(fontSize: 11, color: secondary),
                      ),
                    ],
                  ),
                ),
                if (_brainBusy)
                  const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                else
                  Icon(_brainExpanded
                      ? CupertinoIcons.chevron_up
                      : CupertinoIcons.chevron_down),
              ],
            ),
          ),
          if (_brainExpanded) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _brainUrlController,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'URL KumaFlow Brain',
                hintText: 'http://192.168.1.10:3030',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _brainTokenController,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Токен (BRAIN_API_TOKEN, если задан)',
                hintText: 'пусто = без auth, доверенная сеть',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _brainUserIdController,
              decoration: const InputDecoration(
                labelText: 'user_id (необязательно — найдём по логину)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _brainBusy ? null : _connectBrain,
                icon: const Icon(CupertinoIcons.link, size: 16),
                label: Text(active ? 'Переподключить' : 'Подключить мозг'),
              ),
            ),
            if (_brainStatus != null) ...[
              const SizedBox(height: 6),
              Text(_brainStatus!,
                  style: TextStyle(
                      fontSize: 11,
                      color: _brainStatus!.startsWith('Ошибка')
                          ? Colors.redAccent
                          : secondary)),
            ],
            const SizedBox(height: 6),
            Text(
              'Логин/пароль берём из полей сервера выше. Пропустишь этот блок — '
              'холодный старт останется локальным, как раньше.',
              style: TextStyle(fontSize: 10, color: secondary),
            ),
          ],
        ],
      ),
    );
  }

  @override
  void dispose() {
    _serverController.removeListener(_clearError);
    _usernameController.removeListener(_clearError);
    _passwordController.removeListener(_clearError);
    _apiKeyController.removeListener(_clearError);
    _profileNameController.removeListener(_clearError);
    _serverController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _apiKeyController.dispose();
    _profileNameController.dispose();
    _clientCertPasswordController.dispose();
    try {
      _brainSettings?.removeListener(_onBrainSettingsChanged);
    } catch (_) {}
    _brainUrlController.dispose();
    _brainTokenController.dispose();
    _brainUserIdController.dispose();
    _serverFocusNode.dispose();
    _usernameFocusNode.dispose();
    _passwordFocusNode.dispose();
    _apiKeyFocusNode.dispose();
    super.dispose();
  }

  Future<void> _pickClientCertificate() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['p12', 'pfx', 'pem'],
        dialogTitle: 'Select Client Certificate',
      );
      if (!mounted) return;
      if (result != null && result.files.single.path != null) {
        setState(() {
          _clientCertificatePath = result.files.single.path;
          _clientCertificateName = result.files.single.name;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(
                context,
              )!.failedToSelectClientCert(e.toString()),
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _pickCertificateFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pem', 'crt', 'cer', 'p12', 'pfx', 'der'],
        dialogTitle: 'Select TLS/SSL Certificate',
      );
      if (!mounted) return;

      if (result != null && result.files.single.path != null) {
        setState(() {
          _customCertificatePath = result.files.single.path;
          _customCertificateName = result.files.single.name;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(
                context,
              )!.failedToSelectCertificate(e.toString()),
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _login() async {
    // Local folder: pick directory and skip server validation
    if (_serverFamily == 'local') {
      final authProvider = Provider.of<AuthProvider>(context, listen: false);
      final success = await authProvider.login(
        serverUrl: 'local://localhost',
        username: 'local',
        password: '',
        serverFamily: 'local',
      );
      if (!success && mounted) {
        setState(() => _loginError = authProvider.error ?? 'Failed to initialize local mode');
      }
      return;
    }

    // YouTube Music requires no credentials — skip form validation
    if (_serverFamily != 'youtube') {
      if (!_formKey.currentState!.validate()) return;
    }

    setState(() => _loginError = null);

    final serverUrl = _serverFamily == 'youtube'
        ? 'https://music.youtube.com'
        : _serverController.text.trim();

    if (_serverFamily != 'youtube' &&
        !serverUrl.startsWith('http://') &&
        !serverUrl.startsWith('https://')) {
      setState(
        () => _loginError = 'Server URL must start with http:// or https://',
      );
      return;
    }

    final authProvider = Provider.of<AuthProvider>(context, listen: false);
    final profileName = _profileNameController.text.trim();
    final useApiKey = _serverFamily == 'subsonic' && _useApiKeyAuth;
    final apiKey = _apiKeyController.text.trim();
    final success = await authProvider.login(
      serverUrl: serverUrl,
      username: _usernameController.text.trim(),
      password: useApiKey ? '' : _passwordController.text,
      useLegacyAuth: useApiKey ? false : _useLegacyAuth,
      allowSelfSignedCertificates: _allowSelfSignedCertificates,
      customCertificatePath: _customCertificatePath,
      clientCertificatePath: _clientCertificatePath,
      clientCertificatePassword: _clientCertPasswordController.text.isEmpty
          ? null
          : _clientCertPasswordController.text,
      profileName: profileName.isEmpty ? null : profileName,
      serverFamily: _serverFamily,
      subsonicApiKey: useApiKey && apiKey.isNotEmpty ? apiKey : null,
    );

    if (!success && mounted) {
      setState(
        () => _loginError = authProvider.error ?? 'Failed to connect to server',
      );
    }
    
  }

  Future<void> _loginWithTimeout() async {
    try {
      await _login().timeout(const Duration(seconds: 18), onTimeout: () {
        if (mounted) setState(() => _loginError = 'Таймаут подключения — проверь URL/сеть и нажми Повторить');
        final ap = Provider.of<AuthProvider>(context, listen: false);
        ap.cancelAuth();
      });
    } catch (e) {
      if (mounted) setState(() => _loginError = e.toString());
    }
  }

  void _cancelLogin() {
    final ap = Provider.of<AuthProvider>(context, listen: false);
    ap.cancelAuth();
    if (mounted) setState(() => _loginError = null);
  }

  Future<void> _useLocalFiles() async {
    final localService = Provider.of<LocalMusicService>(context, listen: false);

    final granted = await localService.requestPermission();
    if (!granted) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context)!.storagePermissionRequired,
            ),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }

    if (Platform.isIOS) {
      setState(() {
        _isScanning = true;
        _scanProgress = 0.0;
        _scanStatus = 'Select your music files...';
      });
      try {
        final added = await localService.pickAndAddFiles();
        if (mounted) {
          if (localService.songs.isNotEmpty) {
            final authProvider = Provider.of<AuthProvider>(context, listen: false);
            await authProvider.setLocalOnlyMode(true);
          } else {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(added == 0
                    ? 'No files selected. Tap "Use Local Files" and pick your music files.'
                    : AppLocalizations.of(context)!.noMusicFilesFound),
                backgroundColor: Colors.orange,
              ),
            );
          }
        }
      } finally {
        if (mounted) setState(() => _isScanning = false);
      }
      return;
    }

    setState(() {
      _isScanning = true;
      _scanProgress = 0.0;
      _scanStatus = 'Starting scan...';
    });

    void updateProgress() {
      if (mounted) {
        setState(() {
          _scanProgress = localService.scanProgress;
          _scanStatus = localService.scanStatus;
        });
      }
    }

    localService.addListener(updateProgress);

    try {
      await localService.scanForMusic();

      if (mounted) {
        if (localService.songs.isNotEmpty) {
          final authProvider = Provider.of<AuthProvider>(
            context,
            listen: false,
          );
          await authProvider.setLocalOnlyMode(true);
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(AppLocalizations.of(context)!.noMusicFilesFound),
              backgroundColor: Colors.orange,
            ),
          );
        }
      }
    } finally {
      localService.removeListener(updateProgress);
      if (mounted) {
        setState(() {
          _isScanning = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final authProvider = Provider.of<AuthProvider>(context);
    final isLoading = authProvider.state == AuthState.authenticating;
    final theme = Theme.of(context);
    final isBusy = isLoading || _isScanning;
    final isDark = theme.brightness == Brightness.dark;
    final accentColor = context.select<ThemeService, Color>((t) => t.accentColor.color);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: AppGradientBackground(
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: EdgeInsets.all(ScreenHelper.loginPadding(context)),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Center(
                          child: Container(
                            width: ScreenHelper.loginLogoSize(context) * 0.82,
                            height: ScreenHelper.loginLogoSize(context) * 0.82,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(20),
                              boxShadow: [
                                BoxShadow(
                                  color: accentColor.withValues(alpha: 0.20),
                                  blurRadius: 16,
                                  offset: const Offset(0, 6),
                                ),
                              ],
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(20),
                              child: Image.asset(
                                'assets/app_icon.png',
                                width: ScreenHelper.loginLogoSize(context) * 0.82,
                                height: ScreenHelper.loginLogoSize(context) * 0.82,
                                fit: BoxFit.cover,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                        Text(
                          AppLocalizations.of(context)!.appName,
                          style: theme.textTheme.displayLarge?.copyWith(
                            fontSize: ScreenHelper.isSmallScreen(context) ? 32 : null,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          AppLocalizations.of(context)!.connectToServerSubtitle,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: isDark
                                ? AppTheme.darkSecondaryText
                                : AppTheme.lightSecondaryText,
                          ),
                        ),
                  const SizedBox(height: 24),

                  _SavedProfilesSwitcher(
                    onProfileSelected: (profile) async {
                      final authProvider = Provider.of<AuthProvider>(
                        context,
                        listen: false,
                      );
                      final ok = await authProvider.switchProfile(profile);
                      if (!mounted || ok) return;
                      authProvider.clearPendingProfileForLogin();
                      // Не вышло (например, пароль профиля не сохранился):
                      // подставляем адрес/логин в форму — останется ввести
                      // пароль и нажать «Подключиться», профиль обновится.
                      setState(() {
                        _serverController.text = profile.serverUrl;
                        _usernameController.text = profile.username;
                        _passwordController.clear();
                        _profileNameController.text = profile.name ?? '';
                        _serverFamily =
                            profile.serverFamily == 'jellyfin'
                                ? 'jellyfin'
                                : 'subsonic';
                        final apiKey = (profile.subsonicApiKey ?? '').trim();
                        _useApiKeyAuth = apiKey.isNotEmpty;
                        _apiKeyController.text = apiKey;
                        _loginError = authProvider.lastError ??
                            'Не удалось войти с профилем — введите пароль.';
                      });
                    },
                    onProfileDeleted: (profile) async {
                      final authProvider = Provider.of<AuthProvider>(
                        context,
                        listen: false,
                      );
                      await authProvider.deleteProfile(profile);
                      setState(() {});
                    },
                  ),

                  const SizedBox(height: 16),
                  _ServerFamilyToggle(
                    serverFamily: _serverFamily,
                    onChanged: (v) => setState(() {
                      _serverFamily = v;
                      _useLegacyAuth = false;
                      if (v != 'subsonic') _useApiKeyAuth = false;
                    }),
                  ),
                  const SizedBox(height: 16),

                  if (_serverFamily == 'local') ...[
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: AppTheme.appleMusicRed.withAlpha(20),
                        border: Border.all(
                          color: AppTheme.appleMusicRed.withAlpha(80),
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            CupertinoIcons.info_circle,
                            color: AppTheme.appleMusicRed,
                            size: 18,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              AppLocalizations.of(context)!.loginLocalFolderHint,
                              style: TextStyle(
                                fontSize: 13,
                                color: Theme.of(context).brightness == Brightness.dark
                                    ? Colors.white70
                                    : Colors.black87,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  if (_serverFamily == 'youtube') ...[                    
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF0000).withAlpha(20),
                        border: Border.all(
                          color: const Color(0xFFFF0000).withAlpha(80),
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            CupertinoIcons.info_circle,
                            color: Color(0xFFFF0000),
                            size: 18,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              AppLocalizations.of(context)!.loginYoutubeHint,
                              style: TextStyle(
                                fontSize: 13,
                                color: Theme.of(context).brightness == Brightness.dark
                                    ? Colors.white70
                                    : Colors.black87,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  if (_serverFamily != 'youtube' && _serverFamily != 'local') ...[
                    TextFormField(
                      controller: _serverController,
                      focusNode: _serverFocusNode,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      textInputAction: TextInputAction.next,
                      style: TextStyle(color: isDark ? Colors.white : Colors.black87, fontSize: 15),
                      onFieldSubmitted: (_) => _usernameFocusNode.requestFocus(),
                      decoration: InputDecoration(
                        labelText: 'Server URL',
                        hintText: 'https://your-server.com',
                        helperText: 'HTTP works for LAN/VPN but is not encrypted. Prefer HTTPS when possible.',
                        helperMaxLines: 2,
                        prefixIcon: Icon(CupertinoIcons.globe, color: isDark ? Colors.white70 : Colors.black54),
                        filled: true,
                        fillColor: isDark ? AppTheme.darkCard : Colors.white,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: isDark ? Colors.white12 : Colors.black12)),
                        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: accentColor, width: 1.5)),
                        labelStyle: TextStyle(color: isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText),
                        hintStyle: TextStyle(color: isDark ? Colors.white38 : Colors.black38),
                      ),
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'Please enter server URL';
                        }
                        final url = value.trim();
                        if (!url.startsWith('http://') && !url.startsWith('https://')) {
                          return 'URL must start with http:// or https://';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _usernameController,
                      focusNode: _usernameFocusNode,
                      autocorrect: false,
                      textInputAction: TextInputAction.next,
                      style: TextStyle(color: isDark ? Colors.white : Colors.black87, fontSize: 15),
                      onFieldSubmitted: (_) => (_serverFamily == 'subsonic' && _useApiKeyAuth)
                          ? _apiKeyFocusNode.requestFocus()
                          : _passwordFocusNode.requestFocus(),
                      decoration: InputDecoration(
                        labelText: (_serverFamily == 'subsonic' && _useApiKeyAuth)
                            ? 'Username (optional)'
                            : 'Username',
                        prefixIcon: Icon(CupertinoIcons.person, color: isDark ? Colors.white70 : Colors.black54),
                        filled: true,
                        fillColor: isDark ? AppTheme.darkCard : Colors.white,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: isDark ? Colors.white12 : Colors.black12)),
                        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: accentColor, width: 1.5)),
                        labelStyle: TextStyle(color: isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText),
                      ),
                      validator: (value) {
                        if (_serverFamily == 'subsonic' && _useApiKeyAuth) {
                          return null;
                        }
                        if (value == null || value.trim().isEmpty) {
                          return 'Please enter username';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    if (_serverFamily == 'subsonic' && _useApiKeyAuth)
                      TextFormField(
                        controller: _apiKeyController,
                        focusNode: _apiKeyFocusNode,
                        obscureText: _obscureApiKey,
                        textInputAction: TextInputAction.done,
                        style: TextStyle(color: isDark ? Colors.white : Colors.black87, fontSize: 15),
                        onFieldSubmitted: (_) { if (!isBusy) _login(); },
                        decoration: InputDecoration(
                          labelText: 'API Key',
                          hintText: 'nds_...',
                          prefixIcon: Icon(CupertinoIcons.lock_fill, color: isDark ? Colors.white70 : Colors.black54),
                          suffixIcon: IconButton(
                            icon: Icon(_obscureApiKey ? CupertinoIcons.eye : CupertinoIcons.eye_slash, color: isDark ? Colors.white70 : Colors.black54),
                            onPressed: () {
                              setState(() {
                                _obscureApiKey = !_obscureApiKey;
                              });
                            },
                          ),
                          filled: true,
                          fillColor: isDark ? AppTheme.darkCard : Colors.white,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: isDark ? Colors.white12 : Colors.black12)),
                          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: accentColor, width: 1.5)),
                          labelStyle: TextStyle(color: isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText),
                          hintStyle: TextStyle(color: isDark ? Colors.white38 : Colors.black38),
                        ),
                        validator: (value) {
                          if (_serverFamily == 'subsonic' && _useApiKeyAuth) {
                            if (value == null || value.trim().isEmpty) {
                              return 'Please enter API key';
                            }
                          }
                          return null;
                        },
                      )
                    else
                      TextFormField(
                        controller: _passwordController,
                        focusNode: _passwordFocusNode,
                        obscureText: _obscurePassword,
                        textInputAction: TextInputAction.done,
                        style: TextStyle(color: isDark ? Colors.white : Colors.black87, fontSize: 15),
                        onFieldSubmitted: (_) { if (!isBusy) _login(); },
                        decoration: InputDecoration(
                          labelText: 'Password',
                          prefixIcon: Icon(CupertinoIcons.lock, color: isDark ? Colors.white70 : Colors.black54),
                          suffixIcon: IconButton(
                            icon: Icon(_obscurePassword ? CupertinoIcons.eye : CupertinoIcons.eye_slash, color: isDark ? Colors.white70 : Colors.black54),
                            onPressed: () {
                              setState(() {
                                _obscurePassword = !_obscurePassword;
                              });
                            },
                          ),
                          filled: true,
                          fillColor: isDark ? AppTheme.darkCard : Colors.white,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: isDark ? Colors.white12 : Colors.black12)),
                          focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: accentColor, width: 1.5)),
                          labelStyle: TextStyle(color: isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText),
                        ),
                        validator: (value) {
                          if (_serverFamily == 'subsonic' && _useApiKeyAuth) {
                            return null;
                          }
                          if (value == null || value.isEmpty) {
                            return 'Please enter password';
                          }
                          return null;
                        },
                      ),
                  ],
                  if (_serverFamily == 'subsonic') ...[
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        CupertinoSwitch(
                          value: _useApiKeyAuth,
                          activeTrackColor: accentColor,
                          onChanged: (value) {
                            setState(() {
                              _useApiKeyAuth = value;
                              if (value) _useLegacyAuth = false;
                            });
                          },
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Use API Key',
                                style: theme.textTheme.bodyMedium,
                              ),
                              Text(
                                'Navidrome 0.65+ (OpenSubsonic apiKeyAuthentication)',
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (_serverFamily != 'subsonic' || !_useApiKeyAuth) ...[
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        CupertinoSwitch(
                          value: _useLegacyAuth,
                          activeTrackColor: accentColor,
                          onChanged: (value) {
                            setState(() {
                              _useLegacyAuth = value;
                            });
                          },
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Legacy Authentication',
                                style: theme.textTheme.bodyMedium,
                              ),
                              Text(
                                'Use for older Subsonic servers',
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 16),

                  Row(
                    children: [
                      CupertinoSwitch(
                        value: _allowSelfSignedCertificates,
                        activeTrackColor: accentColor,
                        onChanged: (value) {
                          setState(() {
                            _allowSelfSignedCertificates = value;
                          });
                        },
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Allow Self-Signed Certificates',
                              style: theme.textTheme.bodyMedium,
                            ),
                            Text(
                              'For servers with custom TLS/SSL certificates',
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),

                  InkWell(
                    onTap: () {
                      setState(() {
                        _showAdvancedOptions = !_showAdvancedOptions;
                      });
                    },
                    child: Row(
                      children: [
                        Icon(
                          _showAdvancedOptions
                              ? CupertinoIcons.chevron_down
                              : CupertinoIcons.chevron_right,
                          size: 18,
                          color: theme.textTheme.bodyMedium?.color,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Advanced Options',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),

                  if (_showAdvancedOptions) ...[
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _profileNameController,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: 'Profile Name (optional)',
                        hintText: 'e.g. Home, Work, VPN',
                        prefixIcon: const Icon(CupertinoIcons.tag),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: theme.brightness == Brightness.dark
                            ? const Color(0xFF2C2C2E)
                            : const Color(0xFFF2F2F7),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Custom TLS/SSL Certificate',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Upload a custom certificate for servers with non-standard CA',
                            style: theme.textTheme.bodySmall,
                          ),
                          const SizedBox(height: 12),
                          if (_customCertificateName != null)
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: theme.brightness == Brightness.dark
                                    ? const Color(0xFF3C3C3E)
                                    : Colors.white,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    CupertinoIcons.doc_fill,
                                    size: 20,
                                    color: AppTheme.loginAccent,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      _customCertificateName!,
                                      style: theme.textTheme.bodyMedium,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(
                                      CupertinoIcons.xmark_circle_fill,
                                      size: 20,
                                    ),
                                    onPressed: () {
                                      setState(() {
                                        _customCertificatePath = null;
                                        _customCertificateName = null;
                                      });
                                    },
                                  ),
                                ],
                              ),
                            )
                          else
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                onPressed: _pickCertificateFile,
                                icon: const Icon(
                                  CupertinoIcons.doc_on_clipboard,
                                ),
                                label: Text(
                                  AppLocalizations.of(
                                    context,
                                  )!.selectCertificateFile,
                                ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: AppTheme.loginAccent,
                                  side: BorderSide(
                                    color: AppTheme.loginAccent.withValues(
                                      alpha: 0.5,
                                    ),
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                ),
                              ),
                            ),

                          const SizedBox(height: 20),
                          const Divider(height: 1),
                          const SizedBox(height: 16),
                          Text(
                            AppLocalizations.of(context)!.clientCertificate,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            AppLocalizations.of(
                              context,
                            )!.clientCertificateSubtitle,
                            style: theme.textTheme.bodySmall,
                          ),
                          const SizedBox(height: 12),
                          if (_clientCertificateName != null) ...[
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: theme.brightness == Brightness.dark
                                    ? const Color(0xFF3C3C3E)
                                    : Colors.white,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.security_rounded,
                                    size: 20,
                                    color: AppTheme.loginAccent,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      _clientCertificateName!,
                                      style: theme.textTheme.bodyMedium,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(
                                      CupertinoIcons.xmark_circle_fill,
                                      size: 20,
                                    ),
                                    onPressed: () {
                                      setState(() {
                                        _clientCertificatePath = null;
                                        _clientCertificateName = null;
                                        _clientCertPasswordController.clear();
                                      });
                                    },
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _clientCertPasswordController,
                              obscureText: _obscureClientCertPassword,
                              decoration: InputDecoration(
                                hintText: AppLocalizations.of(
                                  context,
                                )!.clientCertPassword,
                                prefixIcon: const Icon(
                                  CupertinoIcons.lock,
                                  size: 20,
                                ),
                                suffixIcon: IconButton(
                                  icon: Icon(
                                    _obscureClientCertPassword
                                        ? CupertinoIcons.eye
                                        : CupertinoIcons.eye_slash,
                                    size: 20,
                                  ),
                                  onPressed: () => setState(() {
                                    _obscureClientCertPassword =
                                        !_obscureClientCertPassword;
                                  }),
                                ),
                                isDense: true,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                              ),
                            ),
                          ] else
                            SizedBox(
                              width: double.infinity,
                              child: OutlinedButton.icon(
                                onPressed: _pickClientCertificate,
                                icon: const Icon(Icons.security_rounded),
                                label: Text(
                                  AppLocalizations.of(
                                    context,
                                  )!.selectClientCertificate,
                                ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: AppTheme.loginAccent,
                                  side: BorderSide(
                                    color: AppTheme.loginAccent.withValues(
                                      alpha: 0.5,
                                    ),
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),

                  _buildErrorCard(theme),

                  if (_serverFamily != 'local' && _serverFamily != 'youtube') ...[
                    const SizedBox(height: 12),
                    _buildBrainCard(theme),
                  ],

                  const SizedBox(height: 16),

                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton(
                      onPressed: isLoading ? null : _loginWithTimeout,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: accentColor,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        elevation: 0,
                      ),
                      child: isLoading
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  Colors.white,
                                ),
                              ),
                            )
                          : Text(
                              _loginError != null
                                  ? AppLocalizations.of(context)!.retry
                                  : AppLocalizations.of(context)!.connect,
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                    ),
                  ),
                  if (isLoading) ...[
                    const SizedBox(height: 12),
                    TextButton.icon(onPressed: _cancelLogin, icon: const Icon(CupertinoIcons.clear_circled, size: 18), label: Text(AppLocalizations.of(context)!.cancel)),
                  ],

                  const SizedBox(height: 24),

                  Row(
                    children: [
                      Expanded(child: Divider(color: isDark ? AppTheme.darkDivider : AppTheme.lightDivider)),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(
                          AppLocalizations.of(context)!.or,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: isDark ? AppTheme.darkSecondaryText : AppTheme.lightSecondaryText,
                          ),
                        ),
                      ),
                      Expanded(child: Divider(color: isDark ? AppTheme.darkDivider : AppTheme.lightDivider)),
                    ],
                  ),

                  const SizedBox(height: 24),

                  if (!Platform.isIOS) SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: OutlinedButton.icon(
                      onPressed: isBusy ? null : _useLocalFiles,
                      icon: _isScanning
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  AppTheme.loginAccent,
                                ),
                              ),
                            )
                          : const Icon(CupertinoIcons.folder),
                      label: Text(
                        _isScanning ? _scanStatus : AppLocalizations.of(context)!.useLocalFiles,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.loginAccent,
                        side: const BorderSide(color: AppTheme.loginAccent),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),

                  if (!Platform.isIOS && _isScanning) ...[
                    const SizedBox(height: 12),
                    LinearProgressIndicator(
                      value: _scanProgress > 0 ? _scanProgress : null,
                      backgroundColor: AppTheme.loginAccent.withValues(
                        alpha: 0.2,
                      ),
                      color: AppTheme.loginAccent,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  ),
),
    );
  }
}

class _SavedProfilesSwitcher extends StatefulWidget {
  final Future<void> Function(ServerConfig) onProfileSelected;
  final Future<void> Function(ServerConfig) onProfileDeleted;

  const _SavedProfilesSwitcher({
    required this.onProfileSelected,
    required this.onProfileDeleted,
  });

  @override
  State<_SavedProfilesSwitcher> createState() => _SavedProfilesSwitcherState();
}

class _SavedProfilesSwitcherState extends State<_SavedProfilesSwitcher> {
  Future<List<ServerConfig>>? _profilesFuture;
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      _reload();
    }
  }

  void _reload() {
    _profilesFuture = Provider.of<AuthProvider>(
      context,
      listen: false,
    ).getSavedProfiles();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<ServerConfig>>(
      future: _profilesFuture,
      builder: (context, snap) {
        final profiles = snap.data ?? [];
        if (profiles.isEmpty) return const SizedBox.shrink();

        final isDark = Theme.of(context).brightness == Brightness.dark;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Saved Profiles',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: isDark ? Colors.white54 : Colors.black54,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: profiles.map((profile) {
                final label = profile.name?.isNotEmpty == true
                    ? profile.name!
                    : '${profile.username}@${Uri.tryParse(profile.serverUrl)?.host ?? profile.serverUrl}';
                return InputChip(
                  avatar: const Icon(
                    CupertinoIcons.person_crop_circle,
                    size: 18,
                  ),
                  label: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  tooltip: '${profile.username} – ${profile.serverUrl}',
                  onPressed: () async {
                    await widget.onProfileSelected(profile);
                    if (mounted) setState(_reload);
                  },
                  onDeleted: () async {
                    await widget.onProfileDeleted(profile);
                    if (mounted) setState(_reload);
                  },
                  deleteIcon: const Icon(CupertinoIcons.xmark_circle, size: 16),
                );
              }).toList(),
            ),
            const SizedBox(height: 4),
            Text(
              'Tap a profile to connect • tap × to delete',
              style: TextStyle(
                fontSize: 11,
                color: isDark ? Colors.white38 : Colors.black38,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ServerFamilyToggle extends StatelessWidget {
  final String serverFamily;
  final ValueChanged<String> onChanged;

  const _ServerFamilyToggle({
    required this.serverFamily,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final labelColor = isDark ? Colors.white70 : Colors.black87;

    final chips = [
      (
        label: 'Subsonic',
        family: 'subsonic',
        icon: CupertinoIcons.music_note,
        activeColor: const Color(0xFF6366F1),
      ),
      (
        label: 'Emby / Jellyfin',
        family: 'jellyfin',
        icon: CupertinoIcons.tv,
        activeColor: const Color(0xFF6366F1),
      ),
      (
        label: AppLocalizations.of(context)!.loginLocalFolder,
        family: 'local',
        icon: CupertinoIcons.folder_fill,
        activeColor: AppTheme.appleMusicRed,
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          AppLocalizations.of(context)!.loginServerType,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: isDark ? Colors.white54 : Colors.black54,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: chips.map((c) {
            final selected = serverFamily == c.family;
            return GestureDetector(
              onTap: () => onChanged(c.family),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: selected
                      ? c.activeColor.withAlpha(30)
                      : Colors.transparent,
                  border: Border.all(
                    color: selected
                        ? c.activeColor
                        : (isDark ? Colors.white24 : Colors.black26),
                    width: selected ? 1.5 : 1,
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      c.icon,
                      size: 16,
                      color: selected ? c.activeColor : labelColor,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      c.label,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight:
                            selected ? FontWeight.w600 : FontWeight.normal,
                        color: selected ? c.activeColor : labelColor,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}
