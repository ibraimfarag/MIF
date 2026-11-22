// The notification centre: the header bell opens it, Escape or a click on the
// scrim closes it.
//
// It is an overlay child of the shell's `Stack`, built like the command
// palette (`command_palette.dart`), not a route and not a dialog: closing it
// never moves the router, and the QA sweep sees it like any other surface.
// The panel knows the centre provider and the router — it lists the session
// log (`notification_center.dart`), opens the screen that explains a card,
// runs the undo a notice offers, and dismisses single entries or the whole
// log. It does not touch the corner cards, which are their own surface.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/notify/notification_center.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/models/alert_card.dart';
import 'package:mics_app/widgets/widgets.dart';

/// The notification centre's overlay panel.
class NotificationPanel extends ConsumerStatefulWidget {
  const NotificationPanel({super.key, required this.onClose});

  final VoidCallback onClose;

  @override
  ConsumerState<NotificationPanel> createState() => _NotificationPanelState();
}

class _NotificationPanelState extends ConsumerState<NotificationPanel> {
  late final FocusNode _node = FocusNode(
    debugLabel: 'notification-panel',
    onKeyEvent: _onKey,
  );

  @override
  void initState() {
    super.initState();
    _node.requestFocus();
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) widget.onClose();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// A card tap opens the one screen that explains this class of alert, and
  /// the panel goes with it — the router must not land under an overlay.
  void _openCard(CardEntry entry) {
    widget.onClose();
    context.go(entry.card.route);
  }

  /// Runs a notice's inverse call. Success takes the notice out of the log —
  /// there is nothing left to undo; a refusal keeps it so the operator can
  /// retry, and says so the way the screens do.
  Future<void> _undo(NoticeEntry entry) async {
    final undo = entry.undo;
    if (undo == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final failed = context.tr('shell.notifications.undoFailed');
    final err = await undo.run();
    if (!mounted) return;
    if (err != null) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(failed.replaceAll('{reason}', err)),
        ),
      );
      return;
    }
    ref.read(notificationCentreProvider.notifier).dismiss(entry);
  }

  /// The hour and minute the entry arrived, in the session's own clock.
  String _timeOf(BuildContext context, CentreEntry entry) =>
      TimeOfDay.fromDateTime(entry.at).format(context);

  @override
  Widget build(BuildContext context) {
    final centre = ref.watch(notificationCentreProvider);
    final entries = centre.entries;

    final rows = <Widget>[
      for (final entry in entries)
        switch (entry) {
          CardEntry() => _CardRow(
              entry: entry,
              time: _timeOf(context, entry),
              onOpen: () => _openCard(entry),
              onDismiss: () => ref
                  .read(notificationCentreProvider.notifier)
                  .dismiss(entry),
            ),
          NoticeEntry() => _NoticeRow(
              entry: entry,
              time: _timeOf(context, entry),
              onUndo: () => _undo(entry),
              onDismiss: () => ref
                  .read(notificationCentreProvider.notifier)
                  .dismiss(entry),
            ),
        }
    ];

    return Semantics(
      // The same layer semantics the palette uses: a screen reader announces
      // the panel as its own surface.
      scopesRoute: true,
      explicitChildNodes: true,
      namesRoute: true,
      label: context.tr('shell.notifications.title'),
      // The palette's Escape lives on its search field's node; the panel has
      // no field, so it carries its own focusable node and takes focus on
      // mount — Escape closes it whatever holds the click-away.
      child: Focus(
        focusNode: _node,
        autofocus: true,
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onClose,
                child: ColoredBox(
                  // The palette's scrim: the page behind stays legible but is
                  // clearly not the thing taking input.
                  color: AppColors.background.withValues(alpha: 0.6),
                ),
              ),
            ),
            Align(
              alignment: AlignmentDirectional.topEnd,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                    top: AppSpace.giant, end: AppSpace.md),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                      maxWidth: _panelWidth, maxHeight: _panelHeight),
                  child: Material(
                    key: const ValueKey('notification-panel'),
                    color: AppColors.surfaceRaised,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: AppRadius.borderXl,
                      side: BorderSide(color: AppColors.border),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsetsDirectional.fromSTEB(
                              AppSpace.xl, AppSpace.lg, AppSpace.lg, AppSpace.xs),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                Icons.notifications_none,
                                size: AppIconSize.sm,
                                color: AppColors.muted,
                              ),
                              AppSpace.gapHMd,
                              Expanded(
                                child: AppText.title(
                                    context.tr('shell.notifications.title')),
                              ),
                              AppButton.ghost(
                                context.tr('shell.notifications.clearAll'),
                                // Nothing to clear is a control that cannot do
                                // anything: disabled, not hidden.
                                onPressed:
                                    entries.isEmpty ? null : () => ref
                                        .read(notificationCentreProvider.notifier)
                                        .clearAll(),
                              ),
                            ],
                          ),
                        ),
                        Flexible(
                          child: rows.isEmpty
                              ? Padding(
                                  padding:
                                      const EdgeInsets.all(AppSpace.xl),
                                  child: AppEmptyState(
                                    icon: Icons.notifications_none,
                                    titleKey: 'shell.notifications.emptyTitle',
                                    bodyKey: 'shell.notifications.emptyBody',
                                  ),
                                )
                              : ListView(
                                  shrinkWrap: true,
                                  padding: const EdgeInsets.only(
                                      bottom: AppSpace.md),
                                  children: rows,
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Panel metrics: wide enough for a two-line body under a long title, and
/// short enough to leave the header visible.
const double _panelWidth = 420;
const double _panelHeight = 520;

/// The engine's severity as the badge speaks it: the palette's own tones for
/// the words `common.*` already carries.
AppBadge _severityBadge(BuildContext context, AlertCard card) {
  final key = switch (card.severity) {
    'critical' => 'common.critical',
    'high' => 'common.high',
    'medium' => 'common.medium',
    'low' => 'common.low',
    _ => 'common.unknown',
  };
  return AppBadge.severity(context.tr(key), severity: card.severity);
}

/// One logged engine card: severity, title, a two-line body, the arrival time,
/// a tap that opens the screen that explains it, and a dismiss of its own.
class _CardRow extends StatelessWidget {
  const _CardRow({
    required this.entry,
    required this.time,
    required this.onOpen,
    required this.onDismiss,
  });

  final CardEntry entry;
  final String time;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final card = entry.card;
    return InkWell(
      onTap: onOpen,
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpace.lg, vertical: AppSpace.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      _severityBadge(context, card),
                      AppSpace.gapHMd,
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: AppText.caption(time, color: AppColors.muted),
                        ),
                      ),
                    ],
                  ),
                  AppSpace.gapXs,
                  AppText.subtitle(
                    card.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  AppSpace.gapXs,
                  AppText.caption(
                    card.body,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: context.tr('card.dismiss'),
              onPressed: onDismiss,
              icon: const Icon(Icons.close, size: AppIconSize.xs),
              color: AppColors.muted,
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    );
  }
}

/// One UI-side notice: what just happened, and the undo it offers. It is not
/// tappable — only its undo and its dismiss are controls.
class _NoticeRow extends StatelessWidget {
  const _NoticeRow({
    required this.entry,
    required this.time,
    required this.onUndo,
    required this.onDismiss,
  });

  final NoticeEntry entry;
  final String time;
  final VoidCallback onUndo;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.lg, vertical: AppSpace.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(entry.icon, size: AppIconSize.sm, color: AppColors.cyan),
          AppSpace.gapHMd,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: AppText.subtitle(
                        entry.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    AppSpace.gapHMd,
                    AppText.caption(time, color: AppColors.muted),
                  ],
                ),
                AppSpace.gapXs,
                AppText.caption(
                  entry.body,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (entry.undo != null)
            AppButton.ghost(
              context.tr('shell.notifications.undo'),
              onPressed: onUndo,
            ),
          IconButton(
            tooltip: context.tr('card.dismiss'),
            onPressed: onDismiss,
            icon: const Icon(Icons.close, size: AppIconSize.xs),
            color: AppColors.muted,
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}
