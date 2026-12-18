// Periodic update check: every 6 hours (first shortly after start).
// A newer signed manifest raises a desktop card and an in-app prompt;
// installing still needs the user's explicit Install now.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mics_app/core/i18n/app_i18n.dart';
import 'package:mics_app/core/ipc/ipc_client.dart';
import 'package:mics_app/core/notify/alert_cards.dart';
import 'package:mics_app/models/alert_card.dart';

class UpdateOffer {
  const UpdateOffer(this.info);
  final Map<String, dynamic> info;
  String get latest => info['latest']?.toString() ?? '';
  String get current => info['current']?.toString() ?? '';
  String notes(bool arabic) =>
      (arabic ? info['notes_ar'] : info['notes_en'])?.toString() ?? '';
}

class UpdateWatcher extends Notifier<UpdateOffer?> {
  Timer? _timer;
  Timer? _initial;
  String? _promptedVersion;
  bool _installing = false;
  bool get installing => _installing;

  @override
  UpdateOffer? build() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(hours: 6), (_) => check());
    _initial = Timer(const Duration(seconds: 20), check);
    ref.onDispose(() { _timer?.cancel(); _initial?.cancel(); });
    return null;
  }

  Future<void> check() async {
    try {
      final res = await ref.read(engineIpcProvider).request('update.check');
      final info = (res as Map).cast<String, dynamic>();
      if (info['status'] != 'available') return;
      final offer = UpdateOffer(info);
      if (offer.latest == _promptedVersion) return;
      _promptedVersion = offer.latest;
      state = offer;
      final settings = ref.read(settingsProvider).value;
      final tables = ref.read(i18nProvider).value ?? const <String, Map<String, String>>{};
      final lang = settings?.lang ?? AppLang.ar;
      String tr(String k) => lookup(tables, lang, k);
      final notes = offer.notes(lang.isRtl);
      ref.read(alertCardsProvider.notifier).addLocal(AlertCard(
            kind: 'update',
            severity: 'low',
            title: tr('update.available').replaceAll('{version}', offer.latest),
            body: notes.isNotEmpty ? notes : tr('update.prompt'),
          ));
    } catch (_) {
      // Offline or no published manifest: stay quiet, retry next cycle.
    }
  }

  void later() => state = null;

  Future<void> installNow() async {
    if (_installing) return;
    _installing = true;
    try {
      final ipc = ref.read(engineIpcProvider);
      await ipc.request('update.download', null, const Duration(minutes: 10));
      await ipc.request('update.apply');
      state = null;
    } finally {
      _installing = false;
    }
  }
}

final updateWatcherProvider =
    NotifierProvider<UpdateWatcher, UpdateOffer?>(UpdateWatcher.new);
