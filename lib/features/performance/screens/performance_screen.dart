import 'dart:async';
import 'package:fluentui_system_icons/fluentui_system_icons.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/format/bytes.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/theme/app_theme.dart';
import 'package:mics_app/core/theme/tokens.dart';
import 'package:mics_app/widgets/widgets.dart';

/// Auto Performance: live hardware and the two tuning modes.
///
/// The engine owns sampling, learning and every action; this screen only
/// reads `performance.snapshot` every two seconds and patches settings.
/// Automatic AI Smart is local rules plus learned baselines — the copy says
/// so, and nothing here claims a cloud or a hard system-wide cap.
class PerformanceScreen extends ConsumerStatefulWidget {
  const PerformanceScreen({super.key});

  @override
  ConsumerState<PerformanceScreen> createState() => _PerformanceScreenState();
}

class _PerformanceScreenState extends ConsumerState<PerformanceScreen> {
  Map<String, dynamic>? _snap;
  String? _error;
  Timer? _timer;
  bool _reading = false;
  final Map<String, double> _dragging = <String, double>{};

  @override
  void initState() {
    super.initState();
    _read();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _read());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _read() async {
    if (_reading || !mounted) return;
    _reading = true;
    try {
      final answer =
          await ref.read(engineIpcProvider).request('performance.snapshot');
      if (!mounted) return;
      setState(() {
        _snap = (answer as Map).cast<String, dynamic>();
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      _reading = false;
    }
  }

  void _patch(Map<String, dynamic> values) {
    ref.read(settingsProvider.notifier).patch(values);
  }

  Future<void> _lowerPriority(int pid, String name) async {
    final messenger = ScaffoldMessenger.of(context);
    final lowered = context.tr('perf.lowered');
    final failed = context.tr('perf.lowerFailed');
    try {
      await ref
          .read(engineIpcProvider)
          .request('performance.lower_priority', <String, dynamic>{'pid': pid});
      messenger.showSnackBar(SnackBar(content: Text('$lowered $name')));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('$failed: $e')),
      );
    }
  }

  Future<void> _trimGroup(String name, int count) async {
    final messenger = ScaffoldMessenger.of(context);
    final trimmedLabel = context.tr('perf.trimmed');
    final failedLabel = context.tr('perf.trimFailed');
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('${context.tr('perf.trim')} $name'),
        content: Text(context.tr('perf.trimConfirm')),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.tr('perf.cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.tr('perf.trim')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final answer = await ref.read(engineIpcProvider).request(
        'performance.trim_process',
        <String, dynamic>{'name': name},
      );
      final map = (answer as Map).cast<String, dynamic>();
      messenger.showSnackBar(SnackBar(
        content: Text(
          '$trimmedLabel ${map['trimmed']} × $name '
          '(${formatBytes(_int(map['bytes_before']))})',
        ),
      ));
      await _read();
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('$failedLabel: $e')),
      );
    }
  }

  double _num(Object? value) => (value as num?)?.toDouble() ?? 0;
  int _int(Object? value) => (value as num?)?.toInt() ?? 0;
  String _pct(Object? value) => '${_num(value).round()}%';
  String _temp(Object? value) =>
      value == null ? context.tr('perf.unavailable') : '${_num(value).round()}°C';

  Color _heat(double percent) {
    if (percent >= 90) return AppColors.red;
    if (percent >= 75) return AppColors.orange;
    return AppColors.cyan;
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider).value ?? const AppSettings();
    final snap = _snap;
    return AppPage(
      titleKey: 'perf.title',
      subtitleKey: 'perf.subtitle',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _modeCard(context, settings),
          AppSpace.gapXl,
          if (snap == null && _error == null)
            AppCard(child: AppText.body(context.tr('perf.loading')))
          else if (snap == null)
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  AppText.body('${context.tr('perf.error')}: $_error'),
                  AppSpace.gapLg,
                  AppButton.secondary(
                    context.tr('perf.retry'),
                    icon: FluentIcons.arrow_sync_24_regular,
                    onPressed: _read,
                  ),
                ],
              ),
            )
          else
            DefaultTabController(
              length: 7,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  TabBar(
                    isScrollable: true,
                    tabAlignment: TabAlignment.start,
                    tabs: <Widget>[
                      Tab(text: context.tr('perf.tabOverview')),
                      Tab(text: context.tr('perf.tabCpus')),
                      Tab(text: context.tr('perf.tabLimits')),
                      Tab(text: context.tr('perf.tabProcesses')),
                      Tab(text: context.tr('perf.tabLearned')),
                      Tab(text: context.tr('perf.tabDisks')),
                      Tab(text: context.tr('perf.tabNetwork')),
                    ],
                  ),
                  AppSpace.gapLg,
                  SizedBox(
                    height: 640,
                    child: TabBarView(
                      children: <Widget>[
                        ListView(children: <Widget>[
                          _stateCard(context, snap),
                          AppSpace.gapXl,
                          _hardware(context, snap, compact: true),
                        ]),
                        ListView(children: <Widget>[_cpus(context, snap)]),
                        ListView(children: <Widget>[
                          _limits(context, settings, snap),
                          AppSpace.gapXl,
                          _actions(context, settings),
                        ]),
                        ListView(children: <Widget>[
                          _topProcesses(context, snap),
                        ]),
                        ListView(children: <Widget>[_learned(context, snap)]),
                        ListView(children: <Widget>[_disks(context, snap)]),
                        ListView(children: <Widget>[_network(context, snap)]),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _modeCard(BuildContext context, AppSettings settings) {
    final auto = settings.perfMode != 'manual';
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppSwitchRow(
            labelKey: 'perf.enabled',
            captionKey: 'perf.enabledCaption',
            value: settings.perfEnabled,
            onChanged: (value) => _patch(<String, dynamic>{
              'perf_enabled': value,
            }),
          ),
          AppSpace.gapXl,
          LayoutBuilder(
            builder: (context, constraints) {
              final cards = <Widget>[
                _ModeChoice(
                  icon: FluentIcons.sparkle_24_regular,
                  titleKey: 'perf.modeAuto',
                  captionKey: 'perf.modeAutoCaption',
                  selected: auto,
                  onTap: () =>
                      _patch(<String, dynamic>{'perf_mode': 'auto'}),
                ),
                _ModeChoice(
                  icon: FluentIcons.options_24_regular,
                  titleKey: 'perf.modeManual',
                  captionKey: 'perf.modeManualCaption',
                  selected: !auto,
                  onTap: () =>
                      _patch(<String, dynamic>{'perf_mode': 'manual'}),
                ),
              ];
              if (constraints.maxWidth < AppBreak.medium) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    cards[0],
                    AppSpace.gapLg,
                    cards[1],
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(child: cards[0]),
                  AppSpace.gapLg,
                  Expanded(child: cards[1]),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _stateCard(BuildContext context, Map<String, dynamic> snap) {
    final decision =
        (snap['decision'] as Map?)?.cast<String, dynamic>() ?? const {};
    final state = decision['state'] as String? ?? 'calm';
    final profile = decision['profile'] as String? ?? 'balanced';
    final taken = (decision['actions_taken'] as List? ?? const [])
        .map((e) => context.tr('perf.action.$e'))
        .toList();
    final color = switch (state) {
      'critical' => AppColors.red,
      'pressure' => AppColors.orange,
      'busy' => AppColors.yellow,
      'off' => AppColors.muted,
      _ => AppColors.green,
    };
    return AppCard(
      borderColor: color,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(FluentIcons.gauge_24_regular, color: color, size: AppIconSize.lg),
              AppSpace.gapMd,
              Expanded(
                child: AppText.title(context.tr('perf.state.$state')),
              ),
              AppText.body(context.tr('perf.profile.$profile')),
            ],
          ),
          if (taken.isNotEmpty) ...<Widget>[
            AppSpace.gapLg,
            AppText.caption(
              '${context.tr('perf.actionsTaken')}: ${taken.join(' • ')}',
            ),
          ],
          ..._enforcement(context, snap),
          AppSpace.gapLg,
          AppText.caption(context.tr('perf.honest')),
        ],
      ),
    );
  }

  List<Widget> _enforcement(
    BuildContext context,
    Map<String, dynamic> snap,
  ) {
    final report =
        (snap['enforcement'] as Map?)?.cast<String, dynamic>();
    if (report == null) return const <Widget>[];
    final actions = (report['actions'] as List? ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
    return <Widget>[
      AppSpace.gapLg,
      AppText.subtitle(context.tr('perf.enforcement')),
      AppSpace.gapSm,
      AppText.body(
        '${context.tr('perf.ram')} ${_pct(report['ram_before_percent'])} '
        '→ ${_pct(report['ram_after_percent'])} '
        '(${context.tr('perf.target')} ${_pct(report['target_ram_percent'])}) • '
        '${context.tr('perf.trimmedCount')}: ${_int(report['trimmed_processes'])} • '
        '${context.tr('perf.loweredCount')}: ${_int(report['lowered_processes'])} • '
        '${context.tr('perf.standby')}: ${context.tr('perf.standby.${report['standby_purge']}')}',
      ),
      if (actions.isNotEmpty) ...<Widget>[
        AppSpace.gapSm,
        AppText.caption(
          actions
              .take(12)
              .map((a) =>
                  '${context.tr('perf.actionKind.${a['kind']}')} ${a['name']} '
                  '(${formatBytes(_int(a['memory_before_bytes']))})')
              .join(' • '),
        ),
      ],
      if (report['main_cause'] != null) ...<Widget>[
        AppSpace.gapSm,
        AppText.body(
          '${context.tr('perf.stillOver')} '
          '${_num(report['still_over_percent']).toStringAsFixed(1)}% — '
          '${context.tr('perf.mainCause')}: ${report['main_cause']}',
        ),
      ],
    ];
  }

  Widget _cpuHeatmap(BuildContext context, List<Map<String, dynamic>> cores) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: <Widget>[
        for (final core in cores)
          Tooltip(
            message:
                '${context.tr('perf.core')} ${_int(core['index'])}: '
                '${_pct(core['usage_percent'])}'
                '${_int(core['frequency_mhz']) > 0 ? ' • ${_int(core['frequency_mhz'])} MHz' : ''}',
            child: Container(
              width: 58,
              padding: const EdgeInsets.symmetric(vertical: 6),
              decoration: BoxDecoration(
                color: _heat(_num(core['usage_percent']))
                    .withValues(alpha: 0.18 + _num(core['usage_percent']) / 160),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                children: <Widget>[
                  AppText.caption('${_int(core['index'])}'),
                  AppText.body(_pct(core['usage_percent'])),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _cpus(BuildContext context, Map<String, dynamic> snap) {
    final cores = (snap['cores'] as List? ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppCardHeader(
            title: snap['cpu_name'] as String? ?? context.tr('perf.cpu'),
            subtitle:
                '${cores.length} ${context.tr('perf.logicalCpus')} • '
                '${context.tr('perf.cpuTotal')} ${_pct(snap['cpu_total_percent'])} • '
                '${context.tr('perf.cpuHottest')} ${_pct(snap['cpu_max_core_percent'])}',
          ),
          AppSpace.gapLg,
          _cpuHeatmap(context, cores),
          AppSpace.gapLg,
          ExpansionTile(
            title: Text(context.tr('perf.coreDetails')),
            children: <Widget>[
              for (var start = 0; start < cores.length; start += 8)
                ExpansionTile(
                  title: Text(
                    '${context.tr('perf.core')} $start–'
                    '${(start + 7).clamp(0, cores.length - 1)}',
                  ),
                  children: <Widget>[
                    for (final core in cores.skip(start).take(8))
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpace.md),
                        child: AppMeter(
                          label:
                              '${context.tr('perf.core')} ${_int(core['index'])}'
                              '${_int(core['frequency_mhz']) > 0 ? ' • ${_int(core['frequency_mhz'])} MHz' : ''}',
                          value: _num(core['usage_percent']) / 100,
                          color: _heat(_num(core['usage_percent'])),
                        ),
                      ),
                  ],
                ),
            ],
          ),
          AppText.caption(
            '${context.tr('perf.swap')}: ${formatBytes(_int(snap['swap_used_bytes']))} / ${formatBytes(_int(snap['swap_total_bytes']))}',
          ),
        ],
      ),
    );
  }

  Widget _hardware(
    BuildContext context,
    Map<String, dynamic> snap, {
    bool compact = false,
  }) {
    final ramPercent = _num(snap['ram_percent']);
    final cpuTotal = _num(snap['cpu_total_percent']);
    final cpuMax = _num(snap['cpu_max_core_percent']);
    final cores = (snap['cores'] as List? ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
    final gpus = (snap['gpus'] as List? ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AppStatGrid(
          stats: <Widget>[
            AppStat(
              value: _pct(ramPercent),
              label:
                  '${context.tr('perf.ram')} • ${formatBytes(_int(snap['ram_used_bytes']))} / ${formatBytes(_int(snap['ram_total_bytes']))}',
              icon: FluentIcons.ram_20_regular,
              accent: _heat(ramPercent),
            ),
            AppStat(
              value: _pct(cpuTotal),
              label:
                  '${context.tr('perf.cpu')} • ${context.tr('perf.cpuTotal')}',
              icon: FluentIcons.developer_board_24_regular,
              accent: _heat(cpuTotal),
            ),
            AppStat(
              value: _pct(cpuMax),
              label: context.tr('perf.cpuHottest'),
              icon: FluentIcons.fire_24_regular,
              accent: _heat(cpuMax),
            ),
            AppStat(
              value: snap['cpu_temperature_c'] == null
                  ? '—'
                  : '${_num(snap['cpu_temperature_c']).round()}°C',
              label:
                  '${context.tr('perf.cpuTemp')} • ${snap['cpu_temperature_c'] == null ? context.tr('perf.unavailable') : snap['cpu_temperature_source']}',
              icon: FluentIcons.temperature_24_regular,
              accent: AppColors.orange,
            ),
          ],
        ),
        AppSpace.gapXl,
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              AppCardHeader(
                title: snap['cpu_name'] as String? ?? context.tr('perf.cpu'),
                subtitleKey: 'perf.cores',
              ),
              AppSpace.gapLg,
              _cpuHeatmap(context, cores),
              AppSpace.gapMd,
              AppText.caption(
                '${context.tr('perf.swap')}: ${formatBytes(_int(snap['swap_used_bytes']))} / ${formatBytes(_int(snap['swap_total_bytes']))}',
              ),
            ],
          ),
        ),
        AppSpace.gapXl,
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              AppCardHeader(titleKey: 'perf.gpu'),
              AppSpace.gapLg,
              if (gpus.isEmpty)
                AppText.body(context.tr('perf.unavailable'))
              else
                for (final gpu in gpus) ...<Widget>[
                  AppText.subtitle(gpu['name'] as String? ?? 'GPU'),
                  AppSpace.gapSm,
                  if (gpu['usage_percent'] != null)
                    AppMeter(
                      label: context.tr('perf.usage'),
                      value: _num(gpu['usage_percent']) / 100,
                      color: _heat(_num(gpu['usage_percent'])),
                    )
                  else
                    AppText.caption(context.tr('perf.unavailable')),
                  AppSpace.gapSm,
                  AppText.caption(
                    '${context.tr('perf.vram')}: '
                    '${gpu['vram_used_bytes'] == null ? '—' : formatBytes(_int(gpu['vram_used_bytes']))}'
                    ' / '
                    '${gpu['vram_total_bytes'] == null ? '—' : formatBytes(_int(gpu['vram_total_bytes']))}'
                    ' • ${_temp(gpu['temperature_c'])}'
                    ' • ${gpu['source'] ?? ''}',
                  ),
                  AppSpace.gapLg,
                ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _limits(
    BuildContext context,
    AppSettings settings,
    Map<String, dynamic> snap,
  ) {
    final manual = settings.perfMode == 'manual';
    final decision =
        (snap['decision'] as Map?)?.cast<String, dynamic>() ?? const {};
    final thresholds =
        (decision['thresholds'] as Map?)?.cast<String, dynamic>() ?? const {};
    Widget slider(
      String key,
      String labelKey,
      double stored,
      double effective,
      double min,
      double max,
    ) {
      final value = _dragging[key] ?? (manual ? stored : effective);
      return AppSliderRow(
        labelKey: labelKey,
        value: value,
        min: min,
        max: max,
        divisions: (max - min).round(),
        enabled: manual && settings.perfEnabled,
        onChanged: (next) => setState(() => _dragging[key] = next),
      );
    }

    // Saving happens when the drag ends, through the same patch path the
    // switches use; the slider rows above only stage the value.
    return Listener(
      onPointerUp: (_) {
        if (_dragging.isEmpty) return;
        final values = <String, dynamic>{
          for (final entry in _dragging.entries) entry.key: entry.value.round(),
        };
        setState(_dragging.clear);
        _patch(values);
      },
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            AppCardHeader(
              titleKey: 'perf.limits',
              subtitleKey: manual ? 'perf.limitsManual' : 'perf.limitsAuto',
            ),
            AppSpace.gapLg,
            slider(
              'perf_max_ram_percent',
              'perf.maxRam',
              settings.perfMaxRamPercent.toDouble(),
              _num(thresholds['ram_percent']),
              50,
              98,
            ),
            slider(
              'perf_max_cpu_percent',
              'perf.maxCpu',
              settings.perfMaxCpuPercent.toDouble(),
              _num(thresholds['cpu_percent']),
              30,
              100,
            ),
            slider(
              'perf_max_gpu_percent',
              'perf.maxGpu',
              settings.perfMaxGpuPercent.toDouble(),
              _num(thresholds['gpu_percent']),
              30,
              100,
            ),
            slider(
              'perf_cpu_temp_c',
              'perf.cpuTempLimit',
              settings.perfCpuTempC.toDouble(),
              _num(thresholds['cpu_temp_c']),
              55,
              105,
            ),
            slider(
              'perf_gpu_temp_c',
              'perf.gpuTempLimit',
              settings.perfGpuTempC.toDouble(),
              _num(thresholds['gpu_temp_c']),
              55,
              105,
            ),
          ],
        ),
      ),
    );
  }

  Widget _actions(BuildContext context, AppSettings settings) {
    Widget row(
      String labelKey,
      String? captionKey,
      bool value,
      String key,
    ) =>
        AppSwitchRow(
          labelKey: labelKey,
          captionKey: captionKey,
          value: value,
          enabled: settings.perfEnabled,
          onChanged: (next) => _patch(<String, dynamic>{key: next}),
        );
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppCardHeader(titleKey: 'perf.actions'),
          AppSpace.gapLg,
          row(
            'perf.actionPause',
            'perf.actionPauseCaption',
            settings.perfActionPauseScans,
            'perf_action_pause_scans',
          ),
          AppSpace.gapLg,
          row(
            'perf.actionPriority',
            'perf.actionPriorityCaption',
            settings.perfActionLowerPriority,
            'perf_action_lower_priority',
          ),
          AppSpace.gapLg,
          row(
            'perf.actionTrim',
            'perf.actionTrimCaption',
            settings.perfActionTrimMemory,
            'perf_action_trim_memory',
          ),
          AppSpace.gapLg,
          row(
            'perf.actionWarn',
            null,
            settings.perfActionWarn,
            'perf_action_warn',
          ),
        ],
      ),
    );
  }

  Widget _learned(BuildContext context, Map<String, dynamic> snap) {
    final learned =
        (snap['learned'] as Map?)?.cast<String, dynamic>() ?? const {};
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppCardHeader(
            titleKey: 'perf.learned',
            subtitle:
                '${_int(learned['samples'])} ${context.tr('perf.samples')}',
          ),
          AppSpace.gapLg,
          Wrap(
            spacing: AppSpace.xl,
            runSpacing: AppSpace.md,
            children: <Widget>[
              AppText.body(
                '${context.tr('perf.avgRam')}: ${_pct(learned['avg_ram_percent'])}',
              ),
              AppText.body(
                '${context.tr('perf.avgCpu')}: ${_pct(learned['avg_cpu_percent'])}',
              ),
              AppText.body(
                '${context.tr('perf.avgTemp')}: ${_temp(learned['avg_cpu_temp_c'])}',
              ),
              AppText.body(
                '${context.tr('perf.peakRam')}: ${_pct(learned['peak_ram_percent'])}',
              ),
              AppText.body(
                '${context.tr('perf.peakTemp')}: ${_temp(learned['peak_cpu_temp_c'])}',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _topProcesses(BuildContext context, Map<String, dynamic> snap) {
    final top = (snap['top_processes'] as List? ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AppCardHeader(
            titleKey: 'perf.top',
            subtitleKey: 'perf.topCaption',
          ),
          AppSpace.gapLg,
          for (final process in top)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.md),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        AppText.body(
                          '${process['name']} ×${_int(process['process_count'])} • PID ${_int(process['pid'])}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        AppText.caption(
                          'CPU ${_num(process['cpu_percent']).toStringAsFixed(1)}% • '
                          '${formatBytes(_int(process['memory_bytes']))} (${_num(process['ram_percent']).toStringAsFixed(1)}% RAM)',
                        ),
                      ],
                    ),
                  ),
                  AppSpace.gapMd,
                  AppButton.ghost(
                    context.tr('perf.trim'),
                    icon: FluentIcons.broom_24_regular,
                    onPressed: process['protected'] == true
                        ? null
                        : () => _trimGroup(
                              process['name'] as String? ?? '',
                              _int(process['process_count']),
                            ),
                  ),
                  AppButton.ghost(
                    context.tr('perf.lower'),
                    icon: FluentIcons.arrow_down_24_regular,
                    onPressed: () => _lowerPriority(
                      _int(process['pid']),
                      process['name'] as String? ?? '',
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _disks(BuildContext context, Map<String, dynamic> snap) =>
      _disksAndNetwork(context, snap, disksOnly: true);

  Widget _network(BuildContext context, Map<String, dynamic> snap) =>
      _disksAndNetwork(context, snap, disksOnly: false);

  Widget _disksAndNetwork(
    BuildContext context,
    Map<String, dynamic> snap, {
    required bool disksOnly,
  }) {
    final disks = (snap['disks'] as List? ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
    final networks = (snap['networks'] as List? ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (disksOnly)
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              AppCardHeader(titleKey: 'perf.disks'),
              AppSpace.gapLg,
              for (final disk in disks) ...<Widget>[
                AppMeter(
                  label:
                      '${disk['mount']} ${disk['name']} • ${formatBytes(_int(disk['available_bytes']))} ${context.tr('perf.free')} / ${formatBytes(_int(disk['total_bytes']))}',
                  value: _num(disk['used_percent']) / 100,
                  color: _heat(_num(disk['used_percent'])),
                ),
                AppSpace.gapMd,
              ],
            ],
          ),
        ),
        if (!disksOnly)
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              AppCardHeader(titleKey: 'perf.network'),
              AppSpace.gapLg,
              for (final net in networks)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpace.md),
                  child: AppText.body(
                    '${net['name']} • ${context.tr('perf.received')} '
                    '${formatBytes(_int(net['received_bytes']))} • '
                    '${context.tr('perf.sent')} '
                    '${formatBytes(_int(net['transmitted_bytes']))}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ModeChoice extends StatelessWidget {
  const _ModeChoice({
    required this.icon,
    required this.titleKey,
    required this.captionKey,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String titleKey;
  final String captionKey;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      variant: AppCardVariant.raised,
      selected: selected,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                icon,
                color: selected ? AppColors.cyan : AppColors.muted,
                size: AppIconSize.lg,
              ),
              AppSpace.gapMd,
              Expanded(child: AppText.title(context.tr(titleKey))),
              Icon(
                selected
                    ? FluentIcons.record_24_regular
                    : FluentIcons.circle_24_regular,
                color: selected ? AppColors.cyan : AppColors.muted,
              ),
            ],
          ),
          AppSpace.gapMd,
          AppText.caption(context.tr(captionKey)),
        ],
      ),
    );
  }
}

