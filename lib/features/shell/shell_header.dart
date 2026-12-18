// The header's control cluster — everything to the right of the brand mark.
//
// The window chrome itself (the traffic lights, the drag area, the brand mark)
// stays in `app_shell.dart`, because those read OS colours and plugin channels
// rather than the product palette. This file is the part that is ours: the live
// posture score, the status dot, and the buttons that open the command palette,
// the notification centre, the theme, the language and the sidebar.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/helper_status.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/notify/notification_center.dart';
import 'package:mics_app/core/sync/sync_status.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/providers/providers.dart';
import 'package:mics_app/widgets/app_text.dart';

/// The buttons and live chips in the title bar.
class ShellHeaderControls extends ConsumerWidget {
  const ShellHeaderControls({
    super.key,
    required this.sidebarCollapsed,
    required this.onOpenPalette,
    required this.onOpenNotifications,
    required this.onToggleSidebar,
  });

  /// Whether the sidebar is folded, so the toggle points the right way.
  final bool sidebarCollapsed;

  final VoidCallback onOpenPalette;
  final VoidCallback onOpenNotifications;
  final VoidCallback onToggleSidebar;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider).value;
    final lang = settings?.lang ?? AppLang.ar;
    final dark = (settings?.themeMode ?? ThemeMode.dark) == ThemeMode.dark;
    final next = lang == AppLang.ar ? AppLang.en : AppLang.ar;
    // Arrivals since the centre was last opened — the badge's whole story.
    final unread = ref.watch(notificationCentreProvider).unread;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const _ShellScoreChip(),
        SizedBox(width: AppSpace.lg),
        const _StatusDot(),
        SizedBox(width: AppSpace.lg),
        _HeaderButton(
          icon: Icons.search,
          tooltip: context.tr('shell.palette.open'),
          onTap: onOpenPalette,
        ),
        _HeaderButton(
          icon: Icons.notifications_none,
          tooltip: context.tr('shell.notifications'),
          onTap: onOpenNotifications,
          badge: unread,
        ),
        _HeaderButton(
          icon: sidebarCollapsed ? Icons.menu : Icons.menu_open,
          tooltip: context.tr('shell.sidebar.toggle'),
          onTap: onToggleSidebar,
        ),
        _HeaderButton(
          icon: dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
          tooltip: context.tr('shell.theme'),
          onTap: () {
            final current = ref.read(settingsProvider).value?.themeMode ??
                ThemeMode.dark;
            ref.read(settingsProvider.notifier).setThemeMode(
                current == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark);
          },
        ),
        _HeaderButton(
          icon: Icons.translate,
          // The language name is data, not copy: it is the same in every pack.
          tooltip: next.nativeName,
          onTap: () => ref.read(settingsProvider.notifier).setLang(next),
        ),
        SizedBox(width: AppSpace.sm),
      ],
    );
  }
}

/// The posture score from the last audit, as a compact chip. With no audit yet
/// it shows a dash rather than a zero, which would read as a real score.
///
/// It wears the firewall's own shield, the same icon the protection section, the
/// guard destination and a protection alert card wear: this chip is the same
/// reading those screens report, so it should not be the one place that draws it
/// as a speedometer.
class _ShellScoreChip extends ConsumerWidget {
  const _ShellScoreChip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final report = ref.watch(auditProvider).report;
    // The owner's header pill (header-dark / header-light): the score alone,
    // bold in its own colour on the tile ground. No audit yet is a dash in
    // muted, never a zero that would read as a real score.
    final pill = Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.xl,
        vertical: AppSpace.md,
      ),
      decoration: BoxDecoration(
        color: AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
        borderRadius: AppRadius.borderPill,
      ),
      child: Text(
        report == null ? '—' : '${report.score}',
        style: context.textTheme.titleMedium!.copyWith(
          color: report == null
              ? AppColors.muted
              : AppColors.scoreColor(report.score),
          fontWeight: FontWeight.w800,
          height: 1.1,
        ),
      ),
    );
    return Tooltip(message: context.tr('shell.score.tooltip'), child: pill);
  }
}

/// One dot for the three things that decide whether the app is working right
/// now: the engine, the privileged helper and the intelligence sync. Green only
/// when all three are healthy; the tooltip names each one.
class _StatusDot extends ConsumerWidget {
  const _StatusDot();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final engine = ref.watch(engineStateProvider).value ?? EngineState.stopped;
    final helper = ref.watch(helperStatusProvider).value;
    final sync = ref.watch(syncStatusProvider).value ?? SyncStatus.empty;

    final (engineHue, engineKey) = switch (engine) {
      EngineState.running => (AppColors.green, 'engine.running'),
      EngineState.reconnecting => (AppColors.orange, 'engine.reconnecting'),
      EngineState.engineMissing => (AppColors.red, 'engine.missing'),
      EngineState.stopped => (AppColors.muted, 'engine.stopped'),
    };
    final helperKey = switch (helper?.state) {
      null => 'common.unknown',
      'running' =>
        (helper?.elevated ?? false) ? 'helper.state.ready' : 'helper.state.unelevated',
      'not_installed' => 'helper.state.missing',
      'unknown' => 'common.unknown',
      _ => 'helper.state.not_running',
    };
    final hue = engine != EngineState.running
        ? engineHue
        : (helper?.usable ?? false)
            ? AppColors.green
            : AppColors.orange;

    final freshness = sync.neverSynced
        ? context.tr('sync.never')
        : context.tr('sync.intel').replaceAll('{age}', sync.ageLabel);
    final message = '${context.tr('state.engine')}: ${context.tr(engineKey)}\n'
        '${context.tr('helper.title')}: ${context.tr(helperKey)}\n'
        '$freshness';

    return Tooltip(
      message: message,
      child: Container(
        width: AppSpace.md,
        height: AppSpace.md,
        decoration: BoxDecoration(shape: BoxShape.circle, color: hue),
      ),
    );
  }
}

/// A compact header button. Every one carries a tooltip, so an icon-only
/// control still names itself. [badge] is a count the icon wears as a small
/// pill (the bell's unread arrivals); zero means no pill at all.
class _HeaderButton extends StatefulWidget {
  const _HeaderButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.badge = 0,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final int badge;

  @override
  State<_HeaderButton> createState() => _HeaderButtonState();
}

class _HeaderButtonState extends State<_HeaderButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      // The tooltip goes on the button rather than in a `Tooltip` around it:
      // `IconButton` does the same thing with the theme's tooltip shape and it
      // also names the button for a screen reader - which is the only name an
      // icon-only control has.
      child: IconButton(
        tooltip: widget.tooltip,
        onPressed: widget.onTap,
        // The owner's header circles (header-dark / header-light): every
        // action sits on its own round tile, the hover lifts the icon ink.
        style: IconButton.styleFrom(
          backgroundColor:
              AppTheme.isDark ? AppColors.surface : AppColors.surfaceSunken,
          fixedSize: const Size(38, 38),
          shape: const CircleBorder(),
        ),
        icon: widget.badge > 0
            ? Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  Icon(widget.icon, size: AppIconSize.sm),
                  PositionedDirectional(
                    end: -5,
                    top: -5,
                    child: _Badge(count: widget.badge),
                  ),
                ],
              )
            : Icon(widget.icon, size: AppIconSize.sm),
        color: _hover ? AppColors.text : AppColors.muted,
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

/// The unread pill on the bell. The ground is the palette's one danger fill
/// (the pair `AppButton.danger` paints), so the count never invents a colour.
class _Badge extends StatelessWidget {
  const _Badge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('notifications-badge'),
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.xs, vertical: AppSpace.xxs),
      constraints: const BoxConstraints(minWidth: AppSpace.lg),
      decoration: BoxDecoration(
        color: AppColors.red,
        borderRadius: AppRadius.borderPill,
      ),
      child: Text(
        '$count',
        textAlign: TextAlign.center,
        style: context.textTheme.labelSmall!.copyWith(
          color: context.scheme.onError,
          height: 1.1,
        ),
      ),
    );
  }
}
