import 'package:flutter/material.dart';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

/// Developer Lab: Windows Sandbox detonation, honest about availability.
/// The engine owns detection, config generation and launching; this
/// screen only asks and reports.
class LabScreen extends ConsumerStatefulWidget {
  const LabScreen({super.key});

  @override
  ConsumerState<LabScreen> createState() => _LabScreenState();
}

class _LabScreenState extends ConsumerState<LabScreen> {
  final _path = TextEditingController();
  bool? _available;
  bool _busy = false;
  String? _message;
  String? _failure;

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  @override
  void dispose() {
    _path.dispose();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    try {
      final res = await ref.read(engineIpcProvider).request('lab.status');
      if (!mounted) return;
      setState(() => _available = (res as Map)['available'] == true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _available = false;
        _failure = e.toString();
      });
    }
  }

  Future<void> _open() async {
    final path = _path.text.trim();
    if (path.isEmpty) return;
    setState(() {
      _busy = true;
      _failure = null;
      _message = null;
    });
    try {
      final res = await ref
          .read(engineIpcProvider)
          .request('lab.open', {'path': path});
      if (!mounted) return;
      final map = res as Map;
      setState(() {
        _busy = false;
        _message = context
            .tr('lab.started')
            .replaceAll('{path}', '${map['report']}');
        final hash = map['sha256'];
        if (hash != null) {
          _message =
              '$_message\n${context.tr('lab.sha').replaceAll('{hash}', '$hash')}';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failure = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final available = _available;
    return AppPage(
      titleKey: 'nav.lab',
      subtitleKey: 'lab.intro',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                AppText.body(available == true
                    ? context.tr('lab.status.available')
                    : context.tr('lab.status.unavailable')),
                AppSpace.gapMd,
                Wrap(
                  spacing: AppSpace.md,
                  children: <Widget>[
                    Chip(label: Text(context.tr('lab.network'))),
                    Chip(label: Text(context.tr('lab.readonly'))),
                  ],
                ),
                AppSpace.gapMd,
                AppText.caption(context.tr('lab.report')),
              ],
            ),
          ),
          AppSpace.gapXl,
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                AppText.label(context.tr('lab.path')),
                AppSpace.gapSm,
                TextField(
                  controller: _path,
                  decoration: InputDecoration(
                    hintText: context.tr('lab.pathHint'),
                  ),
                ),
                AppSpace.gapLg,
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: AppButton(
                    labelKey: 'lab.open',
                    icon: FluentIcons.beaker_24_regular,
                    busy: _busy,
                    onPressed: available == true && !_busy ? _open : null,
                  ),
                ),
                if (_message != null) ...<Widget>[
                  AppSpace.gapLg,
                  AppText.body(_message!),
                ],
                if (_failure != null) ...<Widget>[
                  AppSpace.gapLg,
                  AppText.body(_failure!),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
