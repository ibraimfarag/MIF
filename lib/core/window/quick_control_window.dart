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

  @override
  void initState() {
    super.initState();
    EngineIpc.attachOnly = true;
    TrayPanelController.guestAction = (action, [route]) {
      stdout.writeln(jsonEncode({'action': action, 'route': route}));
      unawaited(stdout.flush().catchError((_) {}));
      if (action != 'restart') {
        Timer(const Duration(milliseconds: 120), () => exit(0));
      }
    };
    windowManager.addListener(this);
    stdin.listen((_) {}, onDone: () => exit(0), onError: (_) => exit(0));
    unawaited(_setup());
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
        try {
          final display = await screenRetriever.getPrimaryDisplay();
          final origin = display.visiblePosition ?? Offset.zero;
          final area = display.visibleSize ?? display.size;
          await windowManager.setPosition(Offset(
            origin.dx + area.width - size.width - 12,
            origin.dy + area.height - size.height - 12,
          ));
        } catch (_) {}
        await windowManager.show();
        await windowManager.focus();
      },
    );
  }

  @override
  void onWindowFocus() => _hadFocus = true;
  @override
  void onWindowBlur() {
    if (_hadFocus) exit(0);
  }

  @override
  void onWindowClose() => exit(0);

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
      home: const Scaffold(body: TrayPanel()),
    );
  }
}
