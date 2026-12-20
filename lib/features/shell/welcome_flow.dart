// First-run language choice followed by a localized guided tour.
//
// The tour is an overlay over the real shell: each step navigates to the
// section it explains and asks the shell to spotlight that sidebar item, so
// the user learns where things live instead of reading a detached slideshow.
// Language is chosen first, in both languages, and persisted through the
// normal settings path before the tour copy is shown.

import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

class _WelcomeStep {
  const _WelcomeStep(this.icon, this.route, this.titleKey, this.bodyKey);
  final IconData icon;
  final String route;
  final String titleKey;
  final String bodyKey;
}

const _steps = <_WelcomeStep>[
  _WelcomeStep(FluentIcons.shield_24_regular, '/dashboard',
      'shell.welcome.s1Title', 'shell.welcome.s1Body'),
  _WelcomeStep(FluentIcons.bug_24_regular, '/scanner',
      'shell.welcome.s3Title', 'shell.welcome.s3Body'),
  _WelcomeStep(FluentIcons.pulse_24_regular, '/guard',
      'shell.welcome.s2Title', 'shell.welcome.s2Body'),
  _WelcomeStep(FluentIcons.globe_24_regular, '/network',
      'shell.welcome.s5Title', 'shell.welcome.s5Body'),
  _WelcomeStep(FluentIcons.gauge_24_regular, '/performance',
      'shell.welcome.s6Title', 'shell.welcome.s6Body'),
  _WelcomeStep(FluentIcons.settings_24_regular, '/settings',
      'shell.welcome.s4Title', 'shell.welcome.s4Body'),
];

class WelcomeFlow extends ConsumerStatefulWidget {
  const WelcomeFlow({
    super.key,
    required this.onClose,
    required this.onNavigate,
    required this.onHighlight,
    required this.needsLanguageChoice,
    required this.onLanguageChosen,
  });

  final VoidCallback onClose;
  final ValueChanged<String> onNavigate;
  final ValueChanged<String?> onHighlight;
  final bool needsLanguageChoice;
  final VoidCallback onLanguageChosen;

  @override
  ConsumerState<WelcomeFlow> createState() => _WelcomeFlowState();
}

class _WelcomeFlowState extends ConsumerState<WelcomeFlow> {
  late final FocusNode _node = FocusNode(
    debugLabel: 'welcome-flow',
    onKeyEvent: _onKey,
  );

  /// -1 is the bilingual language chooser; 0.. are tour steps.
  late int _index = widget.needsLanguageChoice ? -1 : 0;
  bool _savingLanguage = false;

  @override
  void initState() {
    super.initState();
    _node.requestFocus();
    if (_index >= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _showStep(0));
    }
  }

  @override
  void dispose() {
    widget.onHighlight(null);
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_index >= 0 &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        event is KeyDownEvent) {
      widget.onClose();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _showStep(int index) {
    if (!mounted) return;
    final route = _steps[index].route;
    widget.onHighlight(route);
    widget.onNavigate(route);
  }

  Future<void> _chooseLanguage(AppLang lang) async {
    if (_savingLanguage) return;
    setState(() => _savingLanguage = true);
    await ref.read(settingsProvider.notifier).setLang(lang);
    widget.onLanguageChosen();
    if (!mounted) return;
    setState(() {
      _savingLanguage = false;
      _index = 0;
    });
    _showStep(0);
  }

  void _next() {
    if (_index == _steps.length - 1) {
      widget.onClose();
      return;
    }
    setState(() => _index += 1);
    _showStep(_index);
  }

  void _back() {
    if (_index <= 0) return;
    setState(() => _index -= 1);
    _showStep(_index);
  }

  @override
  Widget build(BuildContext context) {
    final choosing = _index < 0;
    final step = choosing ? null : _steps[_index];
    final counter = choosing
        ? 'MICS'
        : context
            .tr('shell.welcome.step')
            .replaceAll('{n}', '${_index + 1}')
            .replaceAll('{total}', '${_steps.length}');

    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      namesRoute: true,
      label: context.tr('shell.welcome.title'),
      child: Focus(
        focusNode: _node,
        autofocus: true,
        child: Stack(
          children: <Widget>[
            // A light scrim only: the highlighted sidebar section and the
            // real page behind the card must stay visible during the tour.
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: choosing ? null : widget.onClose,
                child: ColoredBox(
                  color: AppColors.background.withValues(alpha: 0.35),
                ),
              ),
            ),
            Align(
              alignment: AlignmentDirectional.bottomEnd,
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.xl),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Material(
                    key: const ValueKey('welcome-flow'),
                    color: AppColors.surfaceRaised,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: AppRadius.borderXl,
                      side: BorderSide.none,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpace.xxl),
                      child: choosing
                          ? _languageChooser(context, counter)
                          : _tourStep(context, step!, counter),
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

  Widget _languageChooser(BuildContext context, String counter) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(children: <Widget>[
          Icon(FluentIcons.local_language_24_regular, size: AppIconSize.lg, color: AppColors.cyan),
          AppSpace.gapHMd,
          AppText.micro(counter, color: AppColors.muted),
        ]),
        AppSpace.gapLg,
        AppText.headline('اختر لغتك · Choose your language',
            color: AppColors.textStrong),
        AppSpace.gapMd,
        AppText.body(
          'ستكون هذه هي اللغة الافتراضية للبرنامج. · This will be the default language for MICS.',
          color: AppColors.text,
        ),
        AppSpace.gapLg,
        Wrap(
          spacing: AppSpace.md,
          runSpacing: AppSpace.md,
          children: <Widget>[
            AppButton.primary(
              'العربية',
              onPressed:
                  _savingLanguage ? null : () => _chooseLanguage(AppLang.ar),
            ),
            AppButton.primary(
              'English',
              onPressed:
                  _savingLanguage ? null : () => _chooseLanguage(AppLang.en),
            ),
          ],
        ),
      ],
    );
  }

  Widget _tourStep(BuildContext context, _WelcomeStep step, String counter) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(children: <Widget>[
          Icon(step.icon, size: AppIconSize.lg, color: AppColors.cyan),
          AppSpace.gapHMd,
          AppText.micro(counter, color: AppColors.muted),
        ]),
        AppSpace.gapLg,
        AppText.headline(context.tr('shell.welcome.title'),
            color: AppColors.textStrong),
        AppSpace.gapXs,
        AppText.title(context.tr(step.titleKey), color: AppColors.text),
        AppSpace.gapMd,
        AppText.body(context.tr(step.bodyKey), color: AppColors.text),
        AppSpace.gapLg,
        Row(
          children: <Widget>[
            for (var i = 0; i < _steps.length; i++)
              Padding(
                padding:
                    const EdgeInsetsDirectional.only(end: AppSpace.xs),
                child: Icon(
                  i == _index ? FluentIcons.circle_24_filled : FluentIcons.circle_24_regular,
                  size: AppIconSize.xs,
                  color: i == _index ? AppColors.cyan : AppColors.muted,
                ),
              ),
          ],
        ),
        AppSpace.gapXl,
        Row(
          children: <Widget>[
            AppButton.ghost(context.tr('shell.welcome.skip'),
                onPressed: widget.onClose),
            if (_index > 0)
              AppButton.ghost(context.tr('shell.welcome.back'),
                  onPressed: _back),
            const Spacer(),
            AppButton.primary(
              context.tr(_index == _steps.length - 1
                  ? 'shell.welcome.start'
                  : 'shell.welcome.next'),
              onPressed: _next,
            ),
          ],
        ),
      ],
    );
  }
}
