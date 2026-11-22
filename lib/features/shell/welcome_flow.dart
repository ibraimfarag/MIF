// The first-run welcome: a short guided walk over what the app does, shown
// once, on top of the shell.
//
// It is an overlay child of the shell's `Stack`, built like the command
// palette and the notification centre (`notification_panel.dart`), not a route
// and not a dialog: closing it never moves the router. Every exit — walking
// all four steps, skipping, Escape, the scrim — ends it the same way and
// remembers that it was shown, so it never opens twice; a start without a
// preference store cannot remember anything, so the shell does not open it
// there at all (see `AppShell._restorePrefs`).
//
// The copy is deliberately about what the app actually does: a local console
// (no cloud, no telemetry), live protection and decoys, the scanner, and
// hardening that can be rolled back. No step invents a promise the engine
// does not keep.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

/// One guided step: what it says and the icon it wears.
class _WelcomeStep {
  const _WelcomeStep(this.icon, this.titleKey, this.bodyKey);

  final IconData icon;
  final String titleKey;
  final String bodyKey;
}

const _steps = <_WelcomeStep>[
  _WelcomeStep(
    Icons.shield_outlined,
    'shell.welcome.s1Title',
    'shell.welcome.s1Body',
  ),
  _WelcomeStep(
    Icons.gpp_good_outlined,
    'shell.welcome.s2Title',
    'shell.welcome.s2Body',
  ),
  _WelcomeStep(
    Icons.bug_report_outlined,
    'shell.welcome.s3Title',
    'shell.welcome.s3Body',
  ),
  _WelcomeStep(Icons.security, 'shell.welcome.s4Title', 'shell.welcome.s4Body'),
];

/// The first-run welcome overlay. [onClose] fires on every exit and is what
/// marks the welcome as shown.
class WelcomeFlow extends StatefulWidget {
  const WelcomeFlow({super.key, required this.onClose});

  final VoidCallback onClose;

  @override
  State<WelcomeFlow> createState() => _WelcomeFlowState();
}

class _WelcomeFlowState extends State<WelcomeFlow> {
  late final FocusNode _node = FocusNode(
    debugLabel: 'welcome-flow',
    onKeyEvent: _onKey,
  );

  int _index = 0;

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

  void _next() {
    if (_index == _steps.length - 1) {
      widget.onClose();
      return;
    }
    setState(() => _index += 1);
  }

  @override
  Widget build(BuildContext context) {
    final step = _steps[_index];
    final counter = context
        .tr('shell.welcome.step')
        .replaceAll('{n}', '${_index + 1}')
        .replaceAll('{total}', '${_steps.length}');

    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      namesRoute: true,
      label: context.tr('shell.welcome.title'),
      // The same focus scheme the notification centre uses: the overlay owns
      // a node so Escape closes it whatever holds the click-away.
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
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Material(
                  key: const ValueKey('welcome-flow'),
                  color: AppColors.surfaceRaised,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: AppRadius.borderXl,
                    side: BorderSide(color: AppColors.border),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpace.xxl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Icon(
                              step.icon,
                              size: AppIconSize.lg,
                              color: AppColors.cyan,
                            ),
                            AppSpace.gapHMd,
                            AppText.micro(counter, color: AppColors.muted),
                          ],
                        ),
                        AppSpace.gapLg,
                        AppText.headline(
                          context.tr('shell.welcome.title'),
                          color: AppColors.textStrong,
                        ),
                        AppSpace.gapXs,
                        AppText.title(
                          context.tr(step.titleKey),
                          color: AppColors.text,
                        ),
                        AppSpace.gapMd,
                        AppText.body(
                          context.tr(step.bodyKey),
                          color: AppColors.text,
                        ),
                        AppSpace.gapLg,
                        // Where in the walk this is: one dot per step, the
                        // current one filled. Colour is not the only signal —
                        // the counter above says the same thing in words.
                        Row(
                          children: <Widget>[
                            for (var i = 0; i < _steps.length; i++)
                              Padding(
                                padding: const EdgeInsetsDirectional.only(
                                  end: AppSpace.xs,
                                ),
                                child: Icon(
                                  i == _index
                                      ? Icons.circle
                                      : Icons.circle_outlined,
                                  size: AppIconSize.xs,
                                  color: i == _index
                                      ? AppColors.cyan
                                      : AppColors.muted,
                                ),
                              ),
                          ],
                        ),
                        AppSpace.gapXl,
                        Row(
                          children: <Widget>[
                            AppButton.ghost(
                              context.tr('shell.welcome.skip'),
                              onPressed: widget.onClose,
                            ),
                            const Spacer(),
                            AppButton.primary(
                              context.tr(
                                _index == _steps.length - 1
                                    ? 'shell.welcome.start'
                                    : 'shell.welcome.next',
                              ),
                              onPressed: _next,
                            ),
                          ],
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
