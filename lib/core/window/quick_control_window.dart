// Quick Control guest window: same executable, own window, so the app
// window never disappears when the tray panel opens.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/window/app_identity.dart';
import 'package:mics_app/core/window/tray_panel.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

class QuickControlWindowApp extends ConsumerStatefulWidget {
  const QuickControlWindowApp({super.key});
  @override
  ConsumerState<QuickControlWindowApp> createState() =>
      _QuickControlWindowAppState();
}

class _QuickControlWindowAppState
    extends ConsumerState<QuickControlWindowApp> with WindowListener {
  bool _hadFocus = false;

  /// Pre-warmed hidden guest (D-080): the window and its providers are
  /// built at app startup, so a tray click only shows what already
  /// exists. `ready` is announced once the window is placed AND the
  /// settings/language content is loaded (or a short timeout passes,
  /// so an engine that never answers cannot wedge the panel shut).
  bool _windowReady = false;
  bool _contentReady = false;
  bool _readySent = false;
  bool _visible = false;
  bool _pendingShow = false;
  int _showSerial = 0;

  void _announce(String action) {
    stdout.writeln(jsonEncode({'action': action}));
    unawaited(stdout.flush().catchError((_) {}));
  }

  void _maybeReady() {
    if (_readySent || !_windowReady || !_contentReady) return;
    _readySent = true;
    _announce('ready');
    if (_pendingShow) {
      _pendingShow = false;
      unawaited(_show());
    }
  }

  @override
  void initState() {
    super.initState();
    EngineIpc.attachOnly = true;
    TrayPanelController.guestAction = (action, [route]) {
      stdout.writeln(jsonEncode({'action': action, 'route': route}));
      unawaited(stdout.flush().catchError((_) {}));
      // Hide, never exit: the next click reuses this warm window.
      if (action != 'restart') unawaited(_hide(notify: false));
    };
    windowManager.addListener(this);
    stdin
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      switch (line.trim()) {
        case 'show':
          unawaited(_show());
          break;
        case 'hide':
          unawaited(_hide(notify: false));
          break;
        case 'quit':
          exit(0);
      }
    }, onDone: () => exit(0), onError: (_) => exit(0));
    unawaited(_setup());
  }

  Future<void> _position() async {
    const size = TrayPanelController.panelSize;
    try {
      final display = await screenRetriever.getPrimaryDisplay();
      final origin = display.visiblePosition ?? Offset.zero;
      final area = display.visibleSize ?? display.size;
      await windowManager.setPosition(Offset(
        origin.dx + area.width - size.width - 12,
        origin.dy + area.height - size.height - 12,
      ));
    } catch (_) {}
  }

  Future<void> _setup() async {
    const size = TrayPanelController.panelSize;
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        title: '$appDisplayName Quick Control',
        size: size,
        minimumSize: size,
        skipTaskbar: true,
        alwaysOnTop: true,
        titleBarStyle: TitleBarStyle.hidden,
      ),
      () async {
        await windowManager.setResizable(false);
        await windowManager.setAlwaysOnTop(true);
        await windowManager.setSkipTaskbar(true);
        await windowManager.setPreventClose(true);
        await _position();
        // Stay hidden: this guest is pre-warmed, not shown. The first
        // tray click sends `show` to an already-built window.
        _windowReady = true;
        Timer(const Duration(seconds: 3), () {
          _contentReady = true;
          _maybeReady();
        });
        _maybeReady();
      },
    );
  }

  Future<void> _show() async {
    if (!_readySent) {
      _pendingShow = true;
      return;
    }
    // A fresh panel state per open, so its live numbers refresh the
    // way a freshly spawned guest's used to.
    if (mounted) setState(() => _showSerial++);
    await _position();
    _hadFocus = false;
    _visible = true;
    await windowManager.show();
    await windowManager.focus();
    _announce('shown');
  }

  Future<void> _hide({bool notify = true}) async {
    if (!_visible) return;
    _visible = false;
    _hadFocus = false;
    await windowManager.hide();
    if (notify) _announce('hidden');
  }

  @override
  void onWindowFocus() => _hadFocus = true;
  @override
  void onWindowBlur() {
    if (_hadFocus) unawaited(_hide());
  }

  @override
  void onWindowClose() => unawaited(_hide());

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final i18n = ref.watch(i18nProvider);
    final lang = settings.value?.lang ?? AppLang.ar;
    if (!settings.hasValue || !i18n.hasValue) {
      return MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          home: Scaffold(backgroundColor: AppColors.background, body: Center(child: CircularProgressIndicator(color: AppColors.cyan))));
    }
    if (!_contentReady) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _contentReady = true;
        _maybeReady();
      });
    }
    AppTheme.applyPalette(settings.value?.themeMode ?? ThemeMode.dark);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: settings.value?.themeMode ?? ThemeMode.dark,
      locale: lang.locale,
      supportedLocales: [for (final l in AppLang.all) l.locale],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(body: TrayPanel(key: ValueKey(_showSerial))),
    );
  }
}
