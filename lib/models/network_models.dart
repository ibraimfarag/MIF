/// The spec a one-click block sends, built by the engine (`NetworkBlock` in
/// `traits.rs`). The UI forwards it untouched: the field names are the ones
/// `fw.wfp.block` reads, and the engine already validated them, so nothing here
/// turns a display string back into a filter.
class NetworkBlock {
  final String app;
  final int port;
  final int protocol;
  final String note;

  const NetworkBlock({
    required this.app,
    required this.port,
    required this.protocol,
    required this.note,
  });

  factory NetworkBlock.fromJson(Map<String, dynamic> j) => NetworkBlock(
        app: j['app'] as String? ?? '',
        port: (j['port'] as num?)?.toInt() ?? 0,
        protocol: (j['protocol'] as num?)?.toInt() ?? 0,
        note: j['note'] as String? ?? '',
      );

  /// Exactly the params `fw.wfp.block` takes.
  Map<String, dynamic> toJson() => <String, dynamic>{
        'app': app,
        'port': port,
        'protocol': protocol,
        'note': note,
      };

  String get appName {
    final parts = app.split(RegExp(r'[\\/]'));
    return parts.isEmpty ? app : parts.last;
  }
}

/// Mirrors engine JSON for net.connections (traits.rs NetworkConnection).
class NetworkConnection {
  final String localAddress;
  final String remoteAddress;
  final String protocol;
  final String state;
  final int processId;
  final String processName;
  final String country;

  /// The owning process's image path, empty when the token could not query it.
  final String processPath;

  /// 6 (TCP) or 17 (UDP), so a row can be sent to the filtering engine without
  /// parsing [protocol] back.
  final int protocolNumber;

  /// The peer port, 0 when the row has no peer (UDP, or a TCP listener).
  final int remotePort;

  /// The block this row would become, or null when it cannot become one - the
  /// tile then says why instead of offering a button that fails.
  final NetworkBlock? block;

  NetworkConnection({
    required this.localAddress,
    required this.remoteAddress,
    required this.protocol,
    required this.state,
    required this.processId,
    required this.processName,
    this.country = '',
    this.processPath = '',
    this.protocolNumber = 0,
    this.remotePort = 0,
    this.block,
  });

  factory NetworkConnection.fromJson(Map<String, dynamic> j) =>
      NetworkConnection(
        localAddress: j['local_address'] as String? ?? '',
        remoteAddress: j['remote_address'] as String? ?? '',
        protocol: j['protocol'] as String? ?? '',
        state: j['state'] as String? ?? '',
        processId: (j['process_id'] as num?)?.toInt() ?? 0,
        processName: j['process_name'] as String? ?? '',
        country: j['country'] as String? ?? '',
        processPath: j['process_path'] as String? ?? '',
        protocolNumber: (j['protocol_number'] as num?)?.toInt() ?? 0,
        remotePort: (j['remote_port'] as num?)?.toInt() ?? 0,
        block: j['block'] == null
            ? null
            : NetworkBlock.fromJson(j['block'] as Map<String, dynamic>),
      );

  bool get isLoopback =>
      remoteAddress.startsWith('127.') || remoteAddress.startsWith('::1');

  /// Suspicious heuristics (v1): external established connections and
  /// listeners bound to all interfaces by non-system processes.
  bool get suspicious {
    if (state == 'ESTABLISHED' && !isPrivateOrLocal) return true;
    if (state == 'LISTENING' &&
        localAddress.startsWith('0.0.0.0') &&
        !_wellKnown.contains(processName.toLowerCase())) {
      return true;
    }
    return false;
  }

  bool get isPrivateOrLocal {
    final host = remoteAddress.split(':').first;
    if (host.startsWith('127.') ||
        host.startsWith('10.') ||
        host.startsWith('192.168.')) {
      return true;
    }
    if (host.startsWith('172.')) {
      final second = int.tryParse(host.split('.').elementAt(1)) ?? 0;
      if (second >= 16 && second <= 31) return true;
    }
    return remoteAddress == '*:*';
  }

  static const _wellKnown = {
    'system', 'svchost.exe', 'lsass.exe', 'services.exe', 'wininit.exe',
    'chrome.exe', 'msedge.exe', 'firefox.exe', 'explorer.exe', 'nginx.exe',
    'php.exe', 'httpd.exe', 'mysqld.exe', 'node.exe', 'docker.exe',
    'com.docker.backend.exe', 'code.exe', 'dart.exe', 'flutter.exe',
    'python.exe', 'java.exe', 'git.exe', 'steam.exe', 'discord.exe',
  };
}

/// Mirrors engine JSON for net.interfaces (traits.rs NetworkInterface).
///
/// Named for the counters rather than the engine's bare `NetworkInterface`
/// because `dart:io` has owned that name since long before this app, and seven
/// files under `lib/` import both.
class NetworkInterfaceCounters {
  /// The adapter alias Windows shows in `Get-NetAdapter` ("Ethernet").
  final String name;

  /// The adapter's description ("Intel(R) Ethernet Connection ...").
  final String description;

  /// Bytes received since boot. Cumulative, never a rate.
  final int receivedBytes;

  /// Bytes sent since boot. Cumulative, never a rate.
  final int sentBytes;

  /// The link's nominal speed in bits per second, 0 when the OS reports none.
  final int linkSpeedBps;

  /// Operationally up, per the table's own status.
  final bool operational;

  /// A software loopback adapter, carried by the engine and marked here: what
  /// to draw with it is the caller's decision, not the collector's.
  final bool loopback;

  const NetworkInterfaceCounters({
    required this.name,
    this.description = '',
    this.receivedBytes = 0,
    this.sentBytes = 0,
    this.linkSpeedBps = 0,
    this.operational = false,
    this.loopback = false,
  });

  factory NetworkInterfaceCounters.fromJson(Map<String, dynamic> j) =>
      NetworkInterfaceCounters(
        name: j['name'] as String? ?? '',
        description: j['description'] as String? ?? '',
        receivedBytes: (j['received_bytes'] as num?)?.toInt() ?? 0,
        sentBytes: (j['sent_bytes'] as num?)?.toInt() ?? 0,
        linkSpeedBps: (j['link_speed_bps'] as num?)?.toInt() ?? 0,
        operational: j['operational'] as bool? ?? false,
        loopback: j['loopback'] as bool? ?? false,
      );

  /// The share of this link's own nominal capacity the last measured rate
  /// used, or `null` when there is no rate to divide - a level, not an
  /// animation, and never invented: no rate, no level.
  ///
  /// The divisor is the link's nominal speed halved into bytes (bits -> bytes
  /// is /8); the ratio is clamped, so a burst above the nominal ceiling reads
  /// as full, not as an overflow.
  double? utilization(InterfaceThroughput? rate) {
    if (rate == null || linkSpeedBps <= 0) return null;
    final double capacityBytesPerSecond = linkSpeedBps / 8;
    final double used =
        (rate.receivedBytesPerSecond + rate.sentBytesPerSecond).toDouble();
    return (used / capacityBytesPerSecond).clamp(0.0, 1.0).toDouble();
  }
}

/// What two reads of one interface, and the real time between them, say.
///
/// Every field is measured: the two counters came from the kernel and [elapsed]
/// from the caller's clock. There is no partial answer - a rate that cannot be
/// computed is absent from the map, never present as zero.
class InterfaceThroughput {
  const InterfaceThroughput({
    required this.receivedBytesPerSecond,
    required this.sentBytesPerSecond,
    required this.elapsed,
  });

  final int receivedBytesPerSecond;
  final int sentBytesPerSecond;

  /// The gap the two reads were actually taken over, which is the divisor a
  /// caller that guessed it would be publishing a number it never measured.
  final Duration elapsed;
}

/// One read of the whole table, stamped with the reading clock's own elapsed
/// time.
///
/// The stamp is a [Duration] off a stopwatch rather than a wall clock reading,
/// on purpose: a wall clock can be corrected or stepped mid-session, and a
/// corrected clock would turn every rate drawn from this read into a lie. Only
/// the gap between two stamps is ever used, so any monotonic scale will do.
class NetworkInterfaceRead {
  const NetworkInterfaceRead(this.at, this.interfaces);

  /// Monotonic - comparable to another read's stamp, meaningless as a time.
  final Duration at;

  final List<NetworkInterfaceCounters> interfaces;

  /// The rate each interface showed over the gap since [before], keyed by
  /// interface name.
  ///
  /// An interface is left out of the result - rather than carried with a
  /// fabricated or zero rate - whenever there is nothing honest to divide:
  ///
  ///  * there is no [before] read at all;
  ///  * the gap between the two stamps is not positive, which is what two
  ///    reads asked for back to back produce, and a rate over no time is not a
  ///    number;
  ///  * the interface is not in [before], so it appeared in between and there
  ///    is no earlier counter for it;
  ///  * either counter went backwards, which means the adapter restarted or the
  ///    machine rebooted and the kernel began counting again - that difference
  ///    is not traffic that happened during the gap.
  Map<String, InterfaceThroughput> throughputAgainst(
      NetworkInterfaceRead? before) {
    if (before == null) return const <String, InterfaceThroughput>{};
    final micros = (at - before.at).inMicroseconds;
    if (micros <= 0) return const <String, InterfaceThroughput>{};

    final earlier = <String, NetworkInterfaceCounters>{
      for (final row in before.interfaces) row.name: row,
    };

    final rates = <String, InterfaceThroughput>{};
    for (final row in interfaces) {
      final was = earlier[row.name];
      if (was == null) continue;
      final received = row.receivedBytes - was.receivedBytes;
      final sent = row.sentBytes - was.sentBytes;
      if (received < 0 || sent < 0) continue;
      rates[row.name] = InterfaceThroughput(
        receivedBytesPerSecond: received * 1000000 ~/ micros,
        sentBytesPerSecond: sent * 1000000 ~/ micros,
        elapsed: Duration(microseconds: micros),
      );
    }
    return rates;
  }
}

/// Mirrors engine FirewallRule JSON.
class FirewallRule {
  final String name;
  final bool enabled;
  final String direction;
  final String action;
  final String remoteIp;
  FirewallRule({
    required this.name,
    required this.enabled,
    required this.direction,
    required this.action,
    required this.remoteIp,
  });

  factory FirewallRule.fromJson(Map<String, dynamic> j) => FirewallRule(
        name: j['name'] as String? ?? '',
        enabled: j['enabled'] as bool? ?? false,
        direction: j['direction'] as String? ?? '',
        action: j['action'] as String? ?? '',
        remoteIp: j['remote_ip'] as String? ?? '',
      );
}

/// Mirrors engine SoftwareVulns JSON.
class SoftwareVulns {
  final String software;
  final String version;
  final List<Vuln> vulnerabilities;
  final bool fromCache;
  SoftwareVulns({
    required this.software,
    required this.version,
    required this.vulnerabilities,
    required this.fromCache,
  });

  factory SoftwareVulns.fromJson(Map<String, dynamic> j) => SoftwareVulns(
        software: j['software'] as String? ?? '',
        version: j['version'] as String? ?? '',
        fromCache: j['from_cache'] as bool? ?? false,
        vulnerabilities: (j['vulnerabilities'] as List? ?? [])
            .map((v) => Vuln.fromJson(v as Map<String, dynamic>))
            .toList(),
      );
}

class Vuln {
  final String cveId;
  final double cvss;
  final String description;
  final String published;

  /// CISA lists this CVE as exploited in the wild, which outranks its score.
  final bool knownExploited;

  /// The catalog's remediation due date (only when [knownExploited]).
  final String? kevDue;

  Vuln({
    required this.cveId,
    required this.cvss,
    required this.description,
    required this.published,
    this.knownExploited = false,
    this.kevDue,
  });

  factory Vuln.fromJson(Map<String, dynamic> j) => Vuln(
        cveId: j['cve_id'] as String? ?? '',
        cvss: (j['cvss'] as num?)?.toDouble() ?? 0,
        description: j['description'] as String? ?? '',
        published: j['published'] as String? ?? '',
        knownExploited: j['known_exploited'] as bool? ?? false,
        kevDue: j['kev_due'] as String?,
      );
}
