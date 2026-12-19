// The desktop alert surface (D-073), held to its wire shape and its
// placement: the guest window is a second process, so what crosses the
// pipe and where the window lands are the parts that have to hold up
// without a desktop to look at.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/core/notify/alert_card_tile.dart';
import 'package:mics_app/core/notify/alert_window_app.dart';
import 'package:mics_app/core/notify/desktop_alerts.dart';
import 'package:mics_app/models/alert_card.dart';

const _labels = AlertCardLabels(
  open: 'افتح التطبيق',
  dismiss: 'تجاهل',
  dismissTooltip: 'أغلق الإشعار',
  crashNotSent: 'لم يُرسل التقرير إلى أي مكان',
);

void main() {
  group('the state line', () {
    test('carries the stack, the direction, the theme and the words', () {
      const card = AlertCard(
        kind: 'integrity',
        severity: 'high',
        title: 'تنبيه: ملفات البرنامج مختلفة عن النسخة الرسمية',
        body:
            'اكتشف MICS أن ملفًا تغيّر عن النسخة المنشورة. أعد تنزيل البرنامج من المصدر الرسمي.',
        detail: 'data/app.so',
      );
      final line = jsonEncode(encodeAlertState(
        cards: const [card],
        idFor: (_) => 7,
        dark: true,
        rtl: true,
        labels: _labels,
      ));
      final decoded = jsonDecode(line) as Map<String, dynamic>;
      expect(decoded['type'], 'state');
      expect(decoded['dark'], isTrue);
      expect(decoded['rtl'], isTrue);
      expect((decoded['labels'] as Map)['open'], 'افتح التطبيق');
      final cards = decoded['cards'] as List;
      expect(cards, hasLength(1));
      final sent = cards.single as Map<String, dynamic>;
      expect(sent['id'], 7);
      // The guest rebuilds the card from the engine's own field names,
      // so the round trip is the model's own reader.
      final rebuilt = AlertCard.fromJson(sent);
      expect(rebuilt.kind, 'integrity');
      expect(rebuilt.severity, 'high');
      expect(rebuilt.title, 'تنبيه: ملفات البرنامج مختلفة عن النسخة الرسمية');
      // The file name crosses as its own line, never inside the sentence.
      expect(rebuilt.detail, 'data/app.so');
      expect(rebuilt.body, isNot(contains('data/app.so')));
      expect(rebuilt.route, '/settings');
    });

    test('an aggregated card keeps its repeat count across the pipe', () {
      const card = AlertCard(
        kind: 'guard',
        severity: 'high',
        title: 'suspicious',
        body: 'body',
        repeatCount: 4,
      );
      final state = encodeAlertState(
        cards: const [card],
        idFor: (_) => 1,
        dark: true,
        rtl: false,
        labels: _labels,
      );
      final sent = (state['cards'] as List).single as Map<String, dynamic>;
      expect(sent['repeat_count'], 4);
      expect(AlertCard.fromJson(sent).repeatCount, 4);
    });

    test('a crash card keeps its bug id across the pipe', () {
      const card = AlertCard(
        kind: 'crash',
        severity: 'critical',
        title: 'crash',
        body: 'hang',
        bugId: 'MICS-20261102-0d9743',
        reportKind: 'hang',
      );
      final state = encodeAlertState(
        cards: const [card],
        idFor: (_) => 1,
        dark: false,
        rtl: false,
        labels: _labels,
      );
      final sent = (state['cards'] as List).single as Map<String, dynamic>;
      expect(sent['bug_id'], 'MICS-20261102-0d9743');
      expect(AlertCard.fromJson(sent).bugId, 'MICS-20261102-0d9743');
    });
  });

  group('an action line', () {
    test('open and dismiss are read with their card id', () {
      expect(decodeAlertAction('{"type":"open","id":3}'),
          (type: 'open', id: 3));
      expect(decodeAlertAction('{"type":"dismiss","id":4}'),
          (type: 'dismiss', id: 4));
    });

    test('anything else is ignored, never obeyed', () {
      expect(decodeAlertAction('not json'), isNull);
      expect(decodeAlertAction('{"type":"quit","id":1}'), isNull);
      expect(decodeAlertAction('{"type":"open"}'), isNull);
      expect(decodeAlertAction('{"type":"open","id":"3"}'), isNull);
      expect(decodeAlertAction('[1,2]'), isNull);
    });
  });

  group('the window is placed', () {
    const workArea = Rect.fromLTWH(0, 0, 1920, 1040);
    const size = Size(alertWindowWidth, 180);

    test('in the bottom-right corner in LTR', () {
      expect(
        alertWindowOffset(size: size, workArea: workArea, rtl: false),
        const Offset(1920 - alertWindowWidth - alertWindowMargin,
            1040 - 180 - alertWindowMargin),
      );
    });

    test('in the bottom-left corner in RTL, the end side', () {
      expect(
        alertWindowOffset(size: size, workArea: workArea, rtl: true),
        const Offset(
            alertWindowMargin, 1040 - 180 - alertWindowMargin),
      );
    });

    test('against the work area, not the screen, wherever it starts', () {
      const shifted = Rect.fromLTWH(1920, 40, 1280, 1000);
      expect(
        alertWindowOffset(size: size, workArea: shifted, rtl: false),
        const Offset(1920 + 1280 - alertWindowWidth - alertWindowMargin,
            40 + 1000 - 180 - alertWindowMargin),
      );
    });
  });
}
