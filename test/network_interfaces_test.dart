import 'package:flutter_test/flutter_test.dart';
import 'package:mics_app/models/network_models.dart';

NetworkInterfaceCounters row(
  String name, {
  int received = 0,
  int sent = 0,
  bool operational = true,
}) =>
    NetworkInterfaceCounters(
      name: name,
      receivedBytes: received,
      sentBytes: sent,
      operational: operational,
    );

void main() {
  test('the engine row parses, counters past 4 GiB kept as integers', () {
    final parsed = NetworkInterfaceCounters.fromJson({
      'name': 'Ethernet',
      'description': 'Intel(R) Ethernet Connection I219-V',
      'received_bytes': 5368709127,
      'sent_bytes': 4294967296,
      'link_speed_bps': 1000000000,
      'operational': true,
      'loopback': false,
    });

    expect(parsed.name, 'Ethernet');
    expect(parsed.description, 'Intel(R) Ethernet Connection I219-V');
    expect(parsed.receivedBytes, 5368709127);
    expect(parsed.sentBytes, 4294967296);
    expect(parsed.linkSpeedBps, 1000000000);
    expect(parsed.operational, isTrue);
    expect(parsed.loopback, isFalse);
  });

  test('a row the engine shortens reads as zeros, not as absent fields', () {
    final parsed = NetworkInterfaceCounters.fromJson({'name': 'vEthernet'});

    expect(parsed.name, 'vEthernet');
    expect(parsed.receivedBytes, 0);
    expect(parsed.sentBytes, 0);
    expect(parsed.linkSpeedBps, 0);
    expect(parsed.operational, isFalse);
    expect(parsed.loopback, isFalse);
  });

  test('two reads apart give the rate the counters and the gap imply', () {
    final before = NetworkInterfaceRead(
      const Duration(seconds: 10),
      [row('Ethernet', received: 1000000, sent: 500000)],
    );
    final after = NetworkInterfaceRead(
      const Duration(seconds: 12),
      [row('Ethernet', received: 5000000, sent: 3000000)],
    );

    final rates = after.throughputAgainst(before);

    expect(rates.keys, ['Ethernet']);
    expect(rates['Ethernet']!.receivedBytesPerSecond, 2000000);
    expect(rates['Ethernet']!.sentBytesPerSecond, 1250000);
    expect(rates['Ethernet']!.elapsed, const Duration(seconds: 2));
  });

  test('a gap shorter than a second is divided in microseconds, not rounded '
      'to a whole second', () {
    final before =
        NetworkInterfaceRead(const Duration(milliseconds: 4), [row('Wi-Fi')]);
    final after = NetworkInterfaceRead(
      const Duration(milliseconds: 504),
      [row('Wi-Fi', received: 1500)],
    );

    expect(after.throughputAgainst(before)['Wi-Fi']!.receivedBytesPerSecond,
        3000);
  });

  test('the first read of a session publishes no rate at all', () {
    final first =
        NetworkInterfaceRead(const Duration(seconds: 1), [row('Ethernet')]);

    expect(first.throughputAgainst(null), isEmpty);
  });

  test('two reads on one stamp publish no rate, rather than a division by '
      'zero', () {
    final before =
        NetworkInterfaceRead(const Duration(seconds: 3), [row('Ethernet')]);
    final after = NetworkInterfaceRead(
      const Duration(seconds: 3),
      [row('Ethernet', received: 1024)],
    );

    expect(after.throughputAgainst(before), isEmpty);
  });

  test('an adapter that restarted has no rate: a counter that went backwards '
      'is not traffic', () {
    final before = NetworkInterfaceRead(const Duration(seconds: 1), [
      row('Ethernet', received: 9000000, sent: 9000000),
      row('Wi-Fi', received: 1000, sent: 1000),
    ]);
    final after = NetworkInterfaceRead(const Duration(seconds: 2), [
      row('Ethernet', received: 4096, sent: 9000128),
      row('Wi-Fi', received: 3000, sent: 3000),
    ]);

    final rates = after.throughputAgainst(before);

    expect(rates.containsKey('Ethernet'), isFalse);
    expect(rates['Wi-Fi']!.receivedBytesPerSecond, 2000);
    expect(rates['Wi-Fi']!.sentBytesPerSecond, 2000);
  });

  test('an adapter that appeared mid-gap gets no rate, and one that is '
      'unchanged still does', () {
    final before = NetworkInterfaceRead(
      const Duration(seconds: 1),
      [row('Ethernet', received: 1000, sent: 1000)],
    );
    final after = NetworkInterfaceRead(const Duration(seconds: 3), [
      row('Ethernet', received: 1000, sent: 1000),
      row('vEthernet (WSL)', received: 7000, sent: 7000),
    ]);

    final rates = after.throughputAgainst(before);

    expect(rates.keys, ['Ethernet']);
    expect(rates['Ethernet']!.receivedBytesPerSecond, 0);
    expect(rates['Ethernet']!.sentBytesPerSecond, 0);
  });

  test('an interface the second read dropped is simply gone, and the reads '
      'themselves are untouched by the derivation', () {
    final before = NetworkInterfaceRead(const Duration(seconds: 1), [
      row('Ethernet', received: 1000),
      row('Wi-Fi', received: 1000),
    ]);
    final after = NetworkInterfaceRead(
      const Duration(seconds: 2),
      [row('Ethernet', received: 3000)],
    );

    final rates = after.throughputAgainst(before);

    expect(rates.keys, ['Ethernet']);
    expect(before.interfaces.length, 2);
    expect(after.interfaces.single.receivedBytes, 3000);
  });

  test('the interface name is the key, so two adapters of the same kind are '
      'not added together', () {
    final before = NetworkInterfaceRead(const Duration(seconds: 1), [
      row('Ethernet 2', received: 100),
      row('Ethernet 3', received: 900),
    ]);
    final after = NetworkInterfaceRead(const Duration(seconds: 2), [
      row('Ethernet 2', received: 1100),
      row('Ethernet 3', received: 1900),
    ]);

    final rates = after.throughputAgainst(before);

    expect(rates['Ethernet 2']!.receivedBytesPerSecond, 1000);
    expect(rates['Ethernet 3']!.receivedBytesPerSecond, 1000);
    expect(rates.length, 2);
  });
}
