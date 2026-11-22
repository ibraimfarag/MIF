import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

/// What the engine did with the last save on this field.
enum SettingsSaveState {
  /// Nothing to report: the field matches the document.
  idle,

  /// The write is in flight.
  saving,

  /// The engine reports the value that was asked for.
  saved,

  /// The engine refused the value and still reports another one.
  refused,

  /// The engine could not be asked, so nothing can be claimed either way.
  unconfirmed,
}

/// One text setting, with a verdict the field can actually back.
///
/// The write goes through the same notifier method as every other control
/// (`SettingsNotifier.patch` → `settings.set`). That method cannot report a
/// refusal: on an error it keeps the local cache in step and writes to stderr, so
/// a widget that only awaits it cannot tell «the engine took it» from «the engine
/// said no». This field therefore reads the document back (`settings.get`) and
/// compares before it says anything:
///
///  * [SettingsSaveState.saved] — the engine reports exactly this value;
///  * [SettingsSaveState.refused] — the engine reports another value (a rejected
///    URL, a scan target that is not absolute), so the previous value stands, the
///    typed text is kept and the field takes focus back with the text selected;
///  * [SettingsSaveState.unconfirmed] — the engine is not reachable, so the value
///    is only in the app's cache and is said to be exactly that.
///
/// A field with no [verifyKey] shows no verdict at all: when the engine
/// normalises a value this widget cannot predict (so a mismatch would be
/// misleading), it stays quiet rather than guess.
class SettingsTextField extends ConsumerStatefulWidget {
  const SettingsTextField({
    super.key,
    required this.id,
    required this.labelKey,
    this.hintKey,
    this.hint,
    required this.initial,
    this.obscure = false,
    this.maxLines = 1,
    required this.save,
    this.verifyKey,
    this.verifyValue,
  });

  /// The id its `SettingsField` wrapper and the search index use.
  final String id;

  final String labelKey;
  final String? hintKey;
  final String? hint;
  final String initial;
  final bool obscure;
  final int maxLines;

  /// The write, through the notifier the rest of the app uses.
  final Future<void> Function(String value) save;

  /// The engine key to read back. Null leaves the field without a verdict.
  final String? verifyKey;

  /// What the engine should hold under [verifyKey]; defaults to the trimmed
  /// text.
  final Object? Function(String value)? verifyValue;

  @override
  ConsumerState<SettingsTextField> createState() => _SettingsTextFieldState();
}

class _SettingsTextFieldState extends ConsumerState<SettingsTextField> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initial);
  final FocusNode _focus = FocusNode();
  SettingsSaveState _state = SettingsSaveState.idle;
  String? _message;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(SettingsTextField old) {
    super.didUpdateWidget(old);
    // The document changed under a field the user is not editing (another
    // control, a language switch): show what it now says.
    if (widget.initial != old.initial &&
        !_focus.hasFocus &&
        _controller.text == old.initial) {
      _controller.text = widget.initial;
    }
  }

  /// Leaving the field is a save, so a value nobody pressed Enter on is not
  /// silently dropped when the window closes.
  void _onFocus() {
    if (!_focus.hasFocus) _commit();
  }

  void _set(SettingsSaveState state, {String? message}) {
    if (!mounted) return;
    setState(() {
      _state = state;
      _message = message;
    });
  }

  Future<void> _commit() async {
    final value = _controller.text;
    if (value == widget.initial) {
      if (_state != SettingsSaveState.idle) _set(SettingsSaveState.idle);
      return;
    }
    _set(SettingsSaveState.saving);
    try {
      await widget.save(value);
    } catch (e) {
      // The notifier rethrows nothing today, but a future one might; the engine's
      // own sentence is more use than a generic one.
      _set(SettingsSaveState.refused, message: '$e');
      _selectForEdit();
      return;
    }
    final verdict = await _verdictFor(value);
    _set(verdict);
    if (verdict == SettingsSaveState.refused) _selectForEdit();
  }

  /// What the engine reports for the key this field writes, if it can be asked.
  Future<SettingsSaveState> _verdictFor(String value) async {
    final key = widget.verifyKey;
    if (key == null) return SettingsSaveState.idle;
    final expected = widget.verifyValue?.call(value) ?? value.trim();
    try {
      final response = await ref.read(engineIpcProvider).request('settings.get');
      final held = AppSettings.fromEngineJson(
        (response as Map).cast<String, dynamic>(),
      ).toEngineJson()[key];
      return _sameValue(held, expected)
          ? SettingsSaveState.saved
          : SettingsSaveState.refused;
    } catch (_) {
      return SettingsSaveState.unconfirmed;
    }
  }

  /// A refusal keeps the value the user typed, selected, so the next keystroke
  /// replaces it rather than appending to something the engine threw away.
  void _selectForEdit() {
    _controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _controller.text.length,
    );
    _focus.requestFocus();
  }

  static bool _sameValue(Object? held, Object? asked) {
    if (held is List && asked is List) {
      if (held.length != asked.length) return false;
      for (var i = 0; i < held.length; i++) {
        if (held[i].toString() != asked[i].toString()) return false;
      }
      return true;
    }
    if (held is num && asked is num) return held == asked;
    return held?.toString() == asked?.toString();
  }

  Widget? _status(BuildContext context) {
    switch (_state) {
      case SettingsSaveState.idle:
        return null;
      case SettingsSaveState.saving:
        return Row(
          children: <Widget>[
            const SizedBox(
              width: AppIconSize.xs,
              height: AppIconSize.xs,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            AppSpace.gapMd,
            AppText.caption(context.tr('settings.saving')),
          ],
        );
      case SettingsSaveState.saved:
        return AppInlineNotice(
          tone: AppNoticeTone.success,
          messageKey: 'settings.saved',
        );
      case SettingsSaveState.refused:
        return AppInlineNotice(
          tone: AppNoticeTone.error,
          message: _message,
          messageKey: 'settings.saveRefused',
        );
      case SettingsSaveState.unconfirmed:
        return AppInlineNotice(
          tone: AppNoticeTone.warning,
          messageKey: 'settings.saveUnconfirmed',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _status(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        AppTextField(
          labelKey: widget.labelKey,
          hintKey: widget.hintKey,
          hint: widget.hint,
          controller: _controller,
          obscure: widget.obscure,
          maxLines: widget.maxLines,
          onChanged: (_) {
            if (_state != SettingsSaveState.idle) _set(SettingsSaveState.idle);
          },
          onSubmitted: (_) => _commit(),
        ),
        AppSpace.gapSm,
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(child: status ?? const SizedBox.shrink()),
            AppSpace.gapMd,
            AppButton.primary(
              context.tr('settings.save'),
              onPressed: _commit,
              busy: _state == SettingsSaveState.saving,
            ),
          ],
        ),
      ],
    );
  }
}
