import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:permission_handler/permission_handler.dart';

void main() {
  runApp(const DiscoveryApp());
}

enum DeviceKind { satBridge, dvbNip, other }

enum ServiceFilter { targets, satBridge, dvbNip, all }

class DiscoveredEndpoint {
  DiscoveredEndpoint({
    required this.id,
    required this.name,
    required this.type,
    required this.kind,
    this.host,
    this.port,
    Map<String, String>? txtRecords,
    List<String>? addresses,
    DateTime? firstSeen,
    DateTime? lastSeen,
  })  : txtRecords = txtRecords ?? <String, String>{},
        addresses = addresses ?? <String>[],
        firstSeen = firstSeen ?? DateTime.now(),
        lastSeen = lastSeen ?? DateTime.now();

  final String id;
  final String name;
  final String type;
  DeviceKind kind;
  String? host;
  int? port;
  Map<String, String> txtRecords;
  List<String> addresses;
  final DateTime firstSeen;
  DateTime lastSeen;
  bool isNew = true;

  String get bestAddress {
    if (addresses.isNotEmpty) {
      return addresses.first;
    }
    if (host != null && host!.isNotEmpty) {
      return host!;
    }
    return '—';
  }

  bool get hasHttpEndpoint => port != null && port! > 0;
}

class DiscoveryApp extends StatelessWidget {
  const DiscoveryApp({super.key});

  @override
  Widget build(BuildContext context) {
    final base = ThemeData.dark(useMaterial3: true);
    const scheme = ColorScheme.dark(
      primary: Color(0xFF22D3EE),
      secondary: Color(0xFF34D399),
      tertiary: Color(0xFFA78BFA),
      surface: Color(0xFF0B1020),
      onSurface: Color(0xFFE6ECFF),
      error: Color(0xFFF87171),
    );

    return MaterialApp(
      title: 'SatBridge Discovery',
      debugShowCheckedModeBanner: false,
      theme: base.copyWith(
        colorScheme: scheme,
        scaffoldBackgroundColor: const Color(0xFF070B18),
        textTheme: GoogleFonts.soraTextTheme(base.textTheme).copyWith(
          titleLarge: GoogleFonts.sora(fontWeight: FontWeight.w800),
          titleMedium: GoogleFonts.sora(fontWeight: FontWeight.w700),
          bodyMedium: GoogleFonts.sora(height: 1.4),
          labelMedium: GoogleFonts.jetBrainsMono(fontWeight: FontWeight.w600),
        ),
        chipTheme: base.chipTheme.copyWith(
          side: const BorderSide(color: Color(0x334A90E2)),
          backgroundColor: const Color(0x22101A3A),
          labelStyle: GoogleFonts.sora(color: Colors.white70),
        ),
      ),
      home: const DiscoveryScreen(),
    );
  }
}

class DiscoveryScreen extends StatefulWidget {
  const DiscoveryScreen({super.key});

  @override
  State<DiscoveryScreen> createState() => _DiscoveryScreenState();
}

class _DiscoveryScreenState extends State<DiscoveryScreen> {
  static const String _appVersionLabel = 'v0.2.0+3';
  static const List<String> _serviceTypes = <String>[
    '_satbridge._tcp',
    '_dvbservdsc._tcp',
  ];
  static const MethodChannel _mdnsControl =
      MethodChannel('satbridge/mdns_control');
  static const EventChannel _mdnsEvents = EventChannel('satbridge/mdns_events');

  final LinkedHashMap<String, DiscoveredEndpoint> _services =
      LinkedHashMap<String, DiscoveredEndpoint>();

  bool _permissionsReady = false;
  bool _scanning = false;
  bool _autoRefresh = false;
  double _timeoutSeconds = 4.0;
  int _eventsSeen = 0;
  String _status = 'Prêt';
  ServiceFilter _filter = ServiceFilter.targets;
  Timer? _autoTimer;
  StreamSubscription<dynamic>? _mdnsSubscription;

  @override
  void initState() {
    super.initState();
    _bindMdnsEvents();
    unawaited(_preparePermissions());
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    unawaited(_mdnsSubscription?.cancel());
    unawaited(_stopNativeScan());
    super.dispose();
  }

  void _bindMdnsEvents() {
    _mdnsSubscription = _mdnsEvents.receiveBroadcastStream().listen(
      _onMdnsEvent,
      onError: (Object error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _scanning = false;
          _status = 'Erreur mDNS';
        });
      },
    );
  }

  Future<void> _preparePermissions() async {
    if (!Platform.isAndroid) {
      if (mounted) {
        setState(() => _permissionsReady = true);
      }
      return;
    }

    final status = await Permission.nearbyWifiDevices.status;
    if (status.isGranted || status.isLimited) {
      if (mounted) {
        setState(() => _permissionsReady = true);
      }
      return;
    }

    final result = await Permission.nearbyWifiDevices.request();
    if (!mounted) {
      return;
    }
    setState(() => _permissionsReady = result.isGranted || result.isLimited);
  }

  Future<bool> _ensurePermissions() async {
    if (_permissionsReady) {
      return true;
    }
    await _preparePermissions();
    if (_permissionsReady) {
      return true;
    }
    _setStatus('Permission Wi-Fi proche refusée');
    return false;
  }

  Future<void> _toggleScan() async {
    if (_scanning) {
      return;
    }
    if (!await _ensurePermissions()) {
      return;
    }
    await _startScan();
  }

  Future<void> _startScan() async {
    await _stopNativeScan();

    if (!mounted) {
      return;
    }

    setState(() {
      _scanning = true;
      _status = 'Scan en cours';
      _eventsSeen = 0;
      _services.clear();
    });

    try {
      await _mdnsControl.invokeMethod<void>('startScan', <String, Object?>{
        'serviceTypes': _serviceTypes,
        'timeoutMs': (_timeoutSeconds * 1000).round(),
      });
    } on PlatformException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _scanning = false;
        _status = error.message ?? 'Erreur de démarrage';
      });
    }
  }

  Future<void> _stopNativeScan() async {
    try {
      await _mdnsControl.invokeMethod<void>('stopScan');
    } catch (_) {}
  }

  void _onMdnsEvent(dynamic event) {
    if (!mounted) {
      return;
    }

    if (event is! Map) {
      return;
    }

    final payload = Map<Object?, Object?>.from(event);
    final eventName = payload['event']?.toString() ?? '';

    setState(() => _eventsSeen += 1);

    switch (eventName) {
      case 'scanStarted':
        setState(() {
          _scanning = true;
          _status = 'Scan en cours';
        });
        break;
      case 'snapshot':
        final services = payload['services'] as List<dynamic>? ?? <dynamic>[];
        _applySnapshot(services);
        break;
      case 'scanCompleted':
        setState(() {
          _scanning = false;
          _status =
              _services.isEmpty ? 'Aucun résultat' : '${_services.length} OK';
        });
        break;
      case 'scanStopped':
        setState(() {
          _scanning = false;
          _status = _services.isEmpty
              ? 'Scan arrêté'
              : '${_services.length} service(s)';
        });
        break;
      case 'scanError':
        setState(() {
          _scanning = false;
          _status = payload['message']?.toString() ?? 'Erreur mDNS';
        });
        break;
    }
  }

  void _applySnapshot(List<dynamic> services) {
    final previous = LinkedHashMap<String, DiscoveredEndpoint>.from(_services);
    final next = <String, DiscoveredEndpoint>{};

    for (final entry in services) {
      if (entry is! Map) {
        continue;
      }

      final payload = Map<Object?, Object?>.from(entry);
      final type = payload['type']?.toString() ?? '<unknown>';
      final name = payload['name']?.toString() ?? '<unnamed>';
      final key = payload['id']?.toString() ?? '$type|$name';
      final host = payload['host']?.toString();
      final port = (payload['port'] as num?)?.toInt();
      final txtRaw = Map<Object?, Object?>.from(
        payload['txtRecords'] as Map? ?? const <Object?, Object?>{},
      );
      final addresses = (payload['addresses'] as List<dynamic>? ?? <dynamic>[])
          .map((dynamic value) => value.toString())
          .where((String value) => value.isNotEmpty)
          .toList();
      final txt = <String, String>{
        for (final entry in txtRaw.entries)
          entry.key.toString(): entry.value?.toString() ?? '',
      };
      final kind = _classify(type: type, name: name, txt: txt);
      final seenEpoch = (payload['lastSeenEpochMs'] as num?)?.toInt();
      final seenAt = seenEpoch == null
          ? DateTime.now()
          : DateTime.fromMillisecondsSinceEpoch(seenEpoch);
      final existing = previous[key];

      next[key] = DiscoveredEndpoint(
        id: key,
        name: name,
        type: type,
        kind: kind,
        host: host,
        port: port,
        txtRecords: txt,
        addresses: addresses,
        firstSeen: existing?.firstSeen ?? seenAt,
        lastSeen: seenAt,
      )..isNew = existing == null;
    }

    setState(() {
      _services
        ..clear()
        ..addAll(next);
      _status = _services.isEmpty ? 'Aucun' : '${_services.length} service(s)';
    });
  }

  void _setStatus(String value) {
    if (!mounted) {
      return;
    }
    setState(() => _status = value);
  }

  void _toggleAutoRefresh(bool value) {
    setState(() => _autoRefresh = value);
    _autoTimer?.cancel();
    if (!value) {
      return;
    }
    _autoTimer = Timer.periodic(const Duration(seconds: 12), (_) {
      if (!_scanning) {
        unawaited(_toggleScan());
      }
    });
  }

  DeviceKind _classify({
    required String type,
    required String name,
    required Map<String, String> txt,
  }) {
    final service = type.toLowerCase();
    final instance = name.toLowerCase();
    if (service.contains('_satbridge._tcp') || txt['proto'] == 'satbridge/1') {
      return DeviceKind.satBridge;
    }
    if (service.contains('_dvbservdsc._tcp') ||
        instance.startsWith('dvb:nip:gw:') ||
        txt.containsKey('dvbi_sep') ||
        txt.containsKey('dvbi_sl')) {
      return DeviceKind.dvbNip;
    }
    return DeviceKind.other;
  }

  List<DiscoveredEndpoint> _filteredServices() {
    final list = _services.values.toList()
      ..sort((a, b) {
        final kindOrder = _kindOrder(a.kind).compareTo(_kindOrder(b.kind));
        if (kindOrder != 0) {
          return kindOrder;
        }
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });

    return list.where((service) {
      switch (_filter) {
        case ServiceFilter.targets:
          return service.kind != DeviceKind.other;
        case ServiceFilter.satBridge:
          return service.kind == DeviceKind.satBridge;
        case ServiceFilter.dvbNip:
          return service.kind == DeviceKind.dvbNip;
        case ServiceFilter.all:
          return true;
      }
    }).toList();
  }

  int _kindOrder(DeviceKind kind) {
    switch (kind) {
      case DeviceKind.satBridge:
        return 0;
      case DeviceKind.dvbNip:
        return 1;
      case DeviceKind.other:
        return 2;
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final list = _services.values.toList();
    final filtered = _filteredServices();
    final satBridgeCount =
        list.where((item) => item.kind == DeviceKind.satBridge).length;
    final dvbNipCount =
        list.where((item) => item.kind == DeviceKind.dvbNip).length;
    final otherCount = list.length - satBridgeCount - dvbNipCount;

    return Scaffold(
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[
              Color(0xFF060914),
              Color(0xFF0B1020),
              Color(0xFF03050B),
            ],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final width = constraints.maxWidth;
              final crossAxisCount = width >= 1200
                  ? 3
                  : width >= 720
                      ? 2
                      : 1;
              final useListLayout = width < 720;

              return CustomScrollView(
                slivers: <Widget>[
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          _buildLivePill(cs),
                          const SizedBox(height: 14),
                          _buildHeroTitle(),
                          const SizedBox(height: 12),
                          Text(
                            'Application Android de découverte mDNS pour SatBridge et passerelles DVB-NIP. '
                            'Elle s’appuie sur un scanner Android natif en UDP multicast, '
                            'avec parsing manuel des enregistrements PTR, SRV, TXT et A.',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.74),
                              height: 1.55,
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(height: 18),
                          _buildControlPanel(
                            cs: cs,
                            total: list.length,
                            satBridge: satBridgeCount,
                            dvbNip: dvbNipCount,
                            other: otherCount,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 18)),
                  if (filtered.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: _buildEmptyState(cs),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      sliver: useListLayout
                          ? SliverList(
                              delegate: SliverChildBuilderDelegate(
                                (BuildContext context, int index) {
                                  return Padding(
                                    padding: EdgeInsets.only(
                                      bottom: index == filtered.length - 1
                                          ? 0
                                          : 16,
                                    ),
                                    child: _EndpointCard(
                                      endpoint: filtered[index],
                                      colorScheme: cs,
                                    ),
                                  );
                                },
                                childCount: filtered.length,
                              ),
                            )
                          : SliverGrid(
                              delegate: SliverChildBuilderDelegate(
                                (BuildContext context, int index) {
                                  return _EndpointCard(
                                    endpoint: filtered[index],
                                    colorScheme: cs,
                                  );
                                },
                                childCount: filtered.length,
                              ),
                              gridDelegate:
                                  SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: crossAxisCount,
                                mainAxisSpacing: 16,
                                crossAxisSpacing: 16,
                                mainAxisExtent: 420,
                              ),
                            ),
                    ),
                  const SliverToBoxAdapter(child: SizedBox(height: 30)),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildLivePill(ColorScheme cs) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: cs.primary.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: cs.secondary,
              shape: BoxShape.circle,
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: cs.secondary.withValues(alpha: 0.8),
                  blurRadius: 10,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            'ANDROID · RAW mDNS / UDP · $_appVersionLabel',
            style: GoogleFonts.jetBrainsMono(
              color: cs.primary,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.3,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeroTitle() {
    return Text.rich(
      TextSpan(
        style: GoogleFonts.sora(
          fontSize: 34,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.6,
          height: 1.05,
          color: Colors.white,
        ),
        children: const <InlineSpan>[
          TextSpan(text: 'SatBridge '),
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: _GradientText(text: 'Discovery'),
          ),
          TextSpan(text: '\nPhone + Tablet'),
        ],
      ),
    );
  }

  Widget _buildControlPanel({
    required ColorScheme cs,
    required int total,
    required int satBridge,
    required int dvbNip,
    required int other,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xAA0F183A),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: cs.primary.withValues(alpha: 0.20)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              FilledButton.icon(
                onPressed: _scanning ? null : _toggleScan,
                icon: Icon(
                  _scanning
                      ? Icons.wifi_find_rounded
                      : Icons.wifi_tethering_rounded,
                ),
                label: Text(_scanning ? 'Scan en cours…' : 'Lancer un scan'),
              ),
              FilterChip(
                selected: _autoRefresh,
                onSelected: _toggleAutoRefresh,
                label: const Text('Auto-refresh 12s'),
                selectedColor: cs.primary.withValues(alpha: 0.25),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: Colors.white10),
                ),
                child: Text(
                  _status,
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 12,
                    color: Colors.white70,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(
                '$_eventsSeen évènement(s)',
                style: GoogleFonts.jetBrainsMono(
                  color: Colors.white54,
                  fontSize: 11,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              _StatCard(
                label: 'Total',
                value: total,
                color: cs.primary,
                icon: Icons.developer_board_rounded,
              ),
              _StatCard(
                label: 'SatBridge',
                value: satBridge,
                color: cs.secondary,
                icon: Icons.router_rounded,
              ),
              _StatCard(
                label: 'DVB-NIP',
                value: dvbNip,
                color: cs.tertiary,
                icon: Icons.settings_input_antenna_rounded,
              ),
              _StatCard(
                label: 'Autres',
                value: other,
                color: const Color(0xFFFB923C),
                icon: Icons.public_rounded,
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            'Durée du scan: ${_timeoutSeconds.toStringAsFixed(1)} s',
            style: GoogleFonts.jetBrainsMono(
              color: cs.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
          Slider.adaptive(
            value: _timeoutSeconds,
            min: 4.0,
            max: 10,
            divisions: 12,
            onChanged: (double value) {
              setState(() => _timeoutSeconds = value);
            },
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: <Widget>[
              _buildFilterChip('Cibles projet', ServiceFilter.targets),
              _buildFilterChip('SatBridge', ServiceFilter.satBridge),
              _buildFilterChip('DVB-NIP', ServiceFilter.dvbNip),
              _buildFilterChip('Tout le LAN', ServiceFilter.all),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFilterChip(String label, ServiceFilter filter) {
    return ChoiceChip(
      label: Text(label),
      selected: _filter == filter,
      onSelected: (_) => setState(() => _filter = filter),
    );
  }

  Widget _buildEmptyState(ColorScheme cs) {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: const Color(0xFF0E1633),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: cs.primary.withValues(alpha: 0.22)),
      ),
      child: Column(
        children: <Widget>[
          Icon(Icons.search_off_rounded, size: 44, color: cs.primary),
          const SizedBox(height: 12),
          Text(
            'Aucun service affiché',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          Text(
            'Vérifiez que le smartphone ou la tablette sont sur le même Wi-Fi que '
            'SatBridge et la box DVB-NIP, puis relancez un scan.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.7),
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({
    required this.label,
    required this.value,
    required this.color,
    required this.icon,
  });

  final String label;
  final int value;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 120),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFF0C1330),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: color),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  label,
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 10,
                    letterSpacing: 1,
                    color: Colors.white60,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value.toString(),
                  style: GoogleFonts.sora(
                    fontSize: 24,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _EndpointCard extends StatelessWidget {
  const _EndpointCard({
    required this.endpoint,
    required this.colorScheme,
  });

  final DiscoveredEndpoint endpoint;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    final badgeColor = switch (endpoint.kind) {
      DeviceKind.satBridge => colorScheme.secondary,
      DeviceKind.dvbNip => colorScheme.tertiary,
      DeviceKind.other => const Color(0xFFFB923C),
    };

    return Card(
      color: const Color(0xCC0B1020),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: badgeColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(
                    switch (endpoint.kind) {
                      DeviceKind.satBridge => Icons.router_rounded,
                      DeviceKind.dvbNip => Icons.settings_input_antenna_rounded,
                      DeviceKind.other => Icons.public_rounded,
                    },
                    color: badgeColor,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        endpoint.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        endpoint.type,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.jetBrainsMono(
                          fontSize: 12,
                          color: Colors.white60,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _Badge(label: _kindLabel(endpoint.kind), color: badgeColor),
                _Badge(label: endpoint.bestAddress, color: colorScheme.primary),
                if (endpoint.port != null)
                  _Badge(
                    label: ':${endpoint.port}',
                    color: colorScheme.secondary,
                  ),
                if (endpoint.isNew)
                  const _Badge(label: 'NEW', color: Color(0xFFFB923C)),
              ],
            ),
            const SizedBox(height: 12),
            _InfoRow(label: 'Hostname', value: endpoint.host ?? '—'),
            _InfoRow(
                label: 'Adresses',
                value: endpoint.addresses.join(', ').ifEmpty('—')),
            _InfoRow(label: 'TXT', value: _formatTxt(endpoint.txtRecords)),
            const SizedBox(height: 8),
            const Divider(color: Color(0x224A90E2)),
            Text(
              'Premier vu: ${_formatDate(endpoint.firstSeen)}\n'
              'Dernier vu: ${_formatDate(endpoint.lastSeen)}',
              style: GoogleFonts.jetBrainsMono(
                fontSize: 12,
                height: 1.5,
                color: Colors.white60,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _kindLabel(DeviceKind kind) {
    switch (kind) {
      case DeviceKind.satBridge:
        return 'SatBridge';
      case DeviceKind.dvbNip:
        return 'DVB-NIP';
      case DeviceKind.other:
        return 'Autre';
    }
  }

  String _formatTxt(Map<String, String> records) {
    if (records.isEmpty) {
      return '—';
    }
    return records.entries
        .map((entry) => '${entry.key}=${entry.value}')
        .join('\n');
  }

  String _formatDate(DateTime value) {
    final hh = value.hour.toString().padLeft(2, '0');
    final mm = value.minute.toString().padLeft(2, '0');
    final ss = value.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 78,
            child: Text(
              label,
              style: GoogleFonts.jetBrainsMono(
                fontSize: 11,
                color: Colors.white54,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              maxLines: 6,
              minLines: 1,
              style: GoogleFonts.jetBrainsMono(
                fontSize: 12,
                height: 1.45,
                color: Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({
    required this.label,
    required this.color,
  });

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: GoogleFonts.jetBrainsMono(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _GradientText extends StatelessWidget {
  const _GradientText({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      shaderCallback: (Rect bounds) {
        return const LinearGradient(
          colors: <Color>[
            Color(0xFF22D3EE),
            Color(0xFF34D399),
            Color(0xFFA78BFA),
          ],
        ).createShader(bounds);
      },
      child: Text(
        text,
        style: GoogleFonts.sora(
          color: Colors.white,
          fontSize: 34,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.6,
        ),
      ),
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}
