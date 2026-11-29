import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

const String apiBaseUrl = String.fromEnvironment(
  'HYDROSYNC_API',
  defaultValue: 'http://127.0.0.1:8000',
);
const String defaultDeviceId = 'HYDROSYNC-001';

const Color pageBackground = Color(0xFF08121D);
const Color sidebarBackground = Color(0xFF0B1724);
const Color panelBackground = Color(0xFF101F2D);
const Color panelRaised = Color(0xFF142638);
const Color borderColor = Color(0xFF24394A);
const Color accentColor = Color(0xFF25C6AD);
const Color cyanColor = Color(0xFF64C9E8);
const Color textPrimary = Color(0xFFEAF2F7);
const Color textSecondary = Color(0xFF91A6B7);
const Color goodColor = Color(0xFF43CE9A);
const Color warningColor = Color(0xFFF0B85C);
const Color dangerColor = Color(0xFFEF737B);

void main() {
  runApp(const HydroSyncApp());
}

class HydroSyncApp extends StatelessWidget {
  const HydroSyncApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'HYDROSYNC',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: pageBackground,
        colorScheme: const ColorScheme.dark(
          primary: accentColor,
          secondary: cyanColor,
          surface: panelBackground,
          error: dangerColor,
        ),
        useMaterial3: true,
        fontFamily: 'Arial',
      ),
      home: const DashboardPage(),
    );
  }
}

class Reading {
  const Reading({
    required this.id,
    required this.deviceId,
    required this.timestamp,
    required this.source,
    required this.ph,
    required this.turbidity,
    required this.temperature,
    required this.tds,
  });

  final int id;
  final String deviceId;
  final DateTime? timestamp;
  final String source;
  final double ph;
  final double turbidity;
  final double temperature;
  final double tds;

  factory Reading.fromJson(Map<String, dynamic> json) {
    double number(dynamic value) {
      if (value is num) return value.toDouble();
      return double.tryParse(value?.toString() ?? '') ?? 0;
    }

    return Reading(
      id: (json['id'] as num?)?.toInt() ?? 0,
      deviceId: json['device_id']?.toString() ?? defaultDeviceId,
      timestamp: DateTime.tryParse(json['timestamp']?.toString() ?? '')?.toLocal(),
      source: json['source']?.toString() ?? 'unknown',
      ph: number(json['ph']),
      turbidity: number(json['turbidity_ntu']),
      temperature: number(json['temperature_c']),
      tds: number(json['tds_ppm']),
    );
  }

  double valueFor(String metric) {
    switch (metric) {
      case 'Turbidity':
        return turbidity;
      case 'Temperature':
        return temperature;
      case 'TDS':
        return tds;
      default:
        return ph;
    }
  }

  String unitFor(String metric) {
    switch (metric) {
      case 'Turbidity':
        return 'NTU';
      case 'Temperature':
        return '°C';
      case 'TDS':
        return 'ppm';
      default:
        return 'pH';
    }
  }
}

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  int _selectedPage = 0;
  String _selectedMetric = 'pH';
  List<Reading> _readings = [];
  Map<String, dynamic> _analysisResponse = {};
  Map<String, dynamic> _modelStatus = {};
  Map<String, dynamic> _simulationControl = {};
  List<Map<String, dynamic>> _incidents = [];
  bool _incidentsLoading = false;
  String? _incidentError;
  String _incidentFilter = 'all';
  bool _incidentUpdating = false;
  bool _simulationUpdating = false;
  String? _simulationMessage;
  bool _loading = true;
  bool _apiOnline = false;
  bool _requestInProgress = false;
  String? _errorMessage;
  DateTime? _lastSuccessfulRefresh;
  Timer? _refreshTimer;

  static const List<String> _pageTitles = [
    'Overview',
    'Water analytics',
    'AI insights',
    'Scenario Lab',
    'Device management',
    'Incident Center',
  ];

  static const List<Map<String, String>> _scenarioOptions = [
    {
      'id': 'cycle',
      'title': 'Automatic cycle',
      'description': 'Rotate through normal and all five trained shift categories.',
    },
    {
      'id': 'normal',
      'title': 'Normal baseline',
      'description': 'Generate readings around the simulator training baseline.',
    },
    {
      'id': 'turbidity_shift',
      'title': 'Turbidity shift',
      'description': 'Simulate a higher turbidity measurement.',
    },
    {
      'id': 'acidic_shift',
      'title': 'Lower-pH shift',
      'description': 'Simulate a lower pH measurement.',
    },
    {
      'id': 'thermal_shift',
      'title': 'Temperature shift',
      'description': 'Simulate a higher temperature measurement.',
    },
    {
      'id': 'dissolved_solids_shift',
      'title': 'TDS shift',
      'description': 'Simulate a higher dissolved-solids measurement.',
    },
    {
      'id': 'combined_shift',
      'title': 'Combined shift',
      'description': 'Simulate several measurements changing together.',
    },
  ];

  @override
  void initState() {
    super.initState();

    _refreshData();
    _refreshIncidents();

    _refreshTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) {
        _refreshData(background: true);
        _refreshIncidents();
      },
    );
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _refreshData({bool background = false}) async {
    if (_requestInProgress) return;
    _requestInProgress = true;
    if (mounted && !background) {
      setState(() {
        _loading = true;
        _errorMessage = null;
      });
    }

    try {
      final readingsUri = Uri.parse('$apiBaseUrl/api/v1/readings').replace(
        queryParameters: {'device_id': defaultDeviceId, 'limit': '50'},
      );
      final analysisUri = Uri.parse('$apiBaseUrl/api/v1/analyze/latest').replace(
        queryParameters: {'device_id': defaultDeviceId},
      );
      final modelsUri = Uri.parse('$apiBaseUrl/api/v1/models/status');
      final simulationUri = Uri.parse(
        '$apiBaseUrl/api/v1/simulation/control/$defaultDeviceId',
      );

      final responses = await Future.wait([
        http.get(readingsUri).timeout(const Duration(seconds: 8)),
        http.get(analysisUri).timeout(const Duration(seconds: 8)),
        http.get(modelsUri).timeout(const Duration(seconds: 8)),
        http.get(simulationUri).timeout(const Duration(seconds: 8)),
      ]);

      for (final response in responses) {
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw Exception('API returned HTTP ${response.statusCode}: ${_shortBody(response.body)}');
        }
      }

      final readingsJson = jsonDecode(responses[0].body);
      final analysisJson = jsonDecode(responses[1].body);
      final modelsJson = jsonDecode(responses[2].body);
      final simulationJson = jsonDecode(responses[3].body);

      if (readingsJson is! List ||
          analysisJson is! Map ||
          modelsJson is! Map ||
          simulationJson is! Map) {
        throw const FormatException('The API returned an unexpected JSON structure.');
      }

      final readings = readingsJson
          .whereType<Map>()
          .map((item) => Reading.fromJson(Map<String, dynamic>.from(item)))
          .toList();

      if (!mounted) return;
      setState(() {
        _readings = readings;
        _analysisResponse = Map<String, dynamic>.from(analysisJson);
        _modelStatus = Map<String, dynamic>.from(modelsJson);
        _simulationControl = Map<String, dynamic>.from(simulationJson);
        _apiOnline = true;
        _loading = false;
        _errorMessage = null;
        _lastSuccessfulRefresh = DateTime.now();
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _apiOnline = false;
        _loading = false;
        _errorMessage = _friendlyError(error);
      });
    } finally {
      _requestInProgress = false;
    }
  }

  Future<void> _refreshIncidents() async {
    if (_incidentsLoading) return;

    _incidentsLoading = true;

    try {
      final uri = Uri.parse(
        '$apiBaseUrl/api/v1/incidents',
      ).replace(
        queryParameters: {
          'device_id': defaultDeviceId,
          'limit': '100',
        },
      );

      final response = await http.get(uri).timeout(
        const Duration(seconds: 8),
      );

      if (response.statusCode != 200) {
        throw Exception(
          'Incident API returned HTTP ${response.statusCode}',
        );
      }

      final decoded = jsonDecode(response.body);

      if (decoded is! Map || decoded['incidents'] is! List) {
        throw const FormatException(
          'Unexpected incident API response.',
        );
      }

      final incidents = (decoded['incidents'] as List)
          .whereType<Map>()
          .map(
            (item) => Map<String, dynamic>.from(item),
          )
          .toList();

      if (!mounted) return;

      setState(() {
        _incidents = incidents;
        _incidentError = null;
      });
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _incidentError = error.toString();
      });
    } finally {
      _incidentsLoading = false;
    }
  }

  Future<void> _updateIncidentStatus(
    int incidentId,
    String status,
  ) async {
    if (_incidentUpdating) return;

    setState(() {
      _incidentUpdating = true;
    });

    try {
      final uri = Uri.parse(
        '$apiBaseUrl/api/v1/incidents/$incidentId/status',
      );

      final response = await http.patch(
        uri,
        headers: {
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'status': status,
        }),
      ).timeout(const Duration(seconds: 8));

      if (response.statusCode != 200) {
        throw Exception(
          'Status update failed: ${response.body}',
        );
      }

      await _refreshIncidents();

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Incident #$incidentId updated to $status.',
          ),
          backgroundColor: panelRaised,
        ),
      );
    } catch (error) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not update incident: $error'),
          backgroundColor: dangerColor,
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _incidentUpdating = false;
        });
      }
    }
  }
  Future<void> _updateSimulationControl({
    String? scenario,
    bool? enabled,
  }) async {
    if (_simulationUpdating) return;

    final currentScenario = _simulationControl['scenario']?.toString() ?? 'cycle';
    final currentEnabled = _simulationControl['enabled'] != false;
    final payload = <String, dynamic>{
      'device_id': defaultDeviceId,
      'scenario': scenario ?? currentScenario,
      'enabled': enabled ?? currentEnabled,
    };

    setState(() {
      _simulationUpdating = true;
      _simulationMessage = null;
    });

    try {
      final response = await http
          .post(
            Uri.parse('$apiBaseUrl/api/v1/simulation/control'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 8));

      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception('HTTP ${response.statusCode}: ${_shortBody(response.body)}');
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        throw const FormatException('Unexpected simulation-control response.');
      }

      if (!mounted) return;
      setState(() {
        _simulationControl = Map<String, dynamic>.from(decoded);
        _simulationMessage = 'Simulation control updated. The simulator applies changes on its next cycle.';
      });
      _refreshData(background: true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _simulationMessage = 'Could not update simulation: ${_friendlyError(error)}';
      });
    } finally {
      if (mounted) {
        setState(() => _simulationUpdating = false);
      }
    }
  }

    String _shortBody(String body) {
    final compact = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    return compact.length > 120 ? '${compact.substring(0, 120)}…' : compact;
  }

  String _friendlyError(Object error) {
    final message = error.toString().replaceFirst('Exception: ', '');
    if (message.contains('Failed to fetch') || message.contains('XMLHttpRequest')) {
      return 'The browser could not reach the API. Check that FastAPI is running and that CORS allows the Flutter web origin.';
    }
    if (message.contains('SocketException') || message.contains('Connection refused')) {
      return 'Could not connect to FastAPI at $apiBaseUrl. Start the backend and try again.';
    }
    if (message.contains('TimeoutException')) {
      return 'The API took too long to respond. Check that the backend is running.';
    }
    return message;
  }

  Map<String, dynamic> _map(dynamic value) {
    if (value is Map) return Map<String, dynamic>.from(value);
    return <String, dynamic>{};
  }

  Map<String, dynamic> get _analysis => _map(_analysisResponse['analysis']);
  Map<String, dynamic> get _classification => _map(_analysis['classification']);
  Map<String, dynamic> get _anomaly => _map(_analysis['anomaly_detection']);
  Map<String, dynamic> get _explanation => _map(_analysis['explanation']);
  Map<String, dynamic> get _diagnostic => _map(_analysis['diagnostic']);
  Map<String, dynamic> get _classifierMetrics => _map(_modelStatus['classifier_metrics']);
  Map<String, dynamic> get _anomalyMetrics => _map(_modelStatus['anomaly_metrics']);
  Map<String, dynamic> get _featureImportance => _map(_modelStatus['global_feature_importance']);

  Reading? get _latestReading => _readings.isEmpty ? null : _readings.first;

  bool get _hasFreshReading {
    final timestamp = _latestReading?.timestamp;
    if (timestamp == null) return false;
    return DateTime.now().difference(timestamp).inSeconds <= 30;
  }

  String get _dataFreshness {
    final timestamp = _latestReading?.timestamp;
    if (timestamp == null) return 'No readings';
    final seconds = DateTime.now().difference(timestamp).inSeconds;
    if (seconds < 0) return 'Just updated';
    if (seconds < 10) return 'Updated just now';
    if (seconds < 60) return 'Updated ${seconds}s ago';
    final minutes = (seconds / 60).floor();
    if (minutes < 60) return 'Updated ${minutes}m ago';
    return 'Updated ${(minutes / 60).floor()}h ago';
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 1000;
        if (wide) {
          return Scaffold(
            body: Row(
              children: [
                _buildSidebar(),
                Expanded(
                  child: Column(
                    children: [
                      _buildDesktopTopBar(),
                      Expanded(child: _buildSelectedPage()),
                    ],
                  ),
                ),
              ],
            ),
          );
        }
        return Scaffold(
          body: Column(
            children: [
              _buildMobileTopBar(),
              _buildMobileNavigation(),
              Expanded(child: _buildSelectedPage()),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSidebar() {
    return Container(
      width: 248,
      color: sidebarBackground,
      padding: const EdgeInsets.fromLTRB(20, 28, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 39,
                height: 39,
                decoration: BoxDecoration(
                  color: accentColor.withOpacity(.14),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: accentColor.withOpacity(.35)),
                ),
                child: const Icon(Icons.water_drop_rounded, color: accentColor, size: 23),
              ),
              const SizedBox(width: 11),
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('HYDROSYNC', style: TextStyle(color: textPrimary, fontSize: 16, fontWeight: FontWeight.w800, letterSpacing: 1.1)),
                  Text('WATER INTELLIGENCE', style: TextStyle(color: textSecondary, fontSize: 9, letterSpacing: 1.3)),
                ],
              ),
            ],
          ),
          const SizedBox(height: 42),
          const Text('WORKSPACE', style: TextStyle(color: textSecondary, fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: 1.4)),
          const SizedBox(height: 12),
          _navItem(0, Icons.grid_view_rounded, 'Overview'),
          _navItem(1, Icons.show_chart_rounded, 'Water analytics'),
          _navItem(2, Icons.auto_awesome_rounded, 'AI insights'),
          _navItem(3, Icons.science_outlined, 'Scenario Lab'),
          _navItem(4, Icons.sensors_rounded, 'Device management'),
          _navItem(5, Icons.warning_amber_rounded, 'Incident Center'),
          const Spacer(),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: panelBackground,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: borderColor),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.hub_outlined, color: accentColor, size: 17),
                    SizedBox(width: 8),
                    Text('ACTIVE DEVICE', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w700, letterSpacing: 1.2)),
                  ],
                ),
                const SizedBox(height: 10),
                const Text(defaultDeviceId, style: TextStyle(color: textPrimary, fontWeight: FontWeight.w700, fontSize: 12)),
                const SizedBox(height: 8),
                _statusLine(
                  _apiOnline ? 'API online' : 'API offline',
                  _apiOnline ? goodColor : dangerColor,
                ),
                const SizedBox(height: 5),
                _statusLine(
                  _hasFreshReading ? 'Fresh sensor data' : 'Data is not fresh',
                  _hasFreshReading ? goodColor : warningColor,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          const Text('HYDROSYNC • PROTOTYPE', style: TextStyle(color: textSecondary, fontSize: 9, letterSpacing: 1.0)),
        ],
      ),
    );
  }

  Widget _statusLine(String label, Color color) {
    return Row(
      children: [
        Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 7),
        Expanded(child: Text(label, style: const TextStyle(color: textSecondary, fontSize: 10))),
      ],
    );
  }

  Widget _navItem(int index, IconData icon, String label) {
    final selected = _selectedPage == index;
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => setState(() => _selectedPage = index),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            color: selected ? accentColor.withOpacity(.12) : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: selected ? Border.all(color: accentColor.withOpacity(.22)) : null,
          ),
          child: Row(
            children: [
              Icon(icon, size: 18, color: selected ? accentColor : textSecondary),
              const SizedBox(width: 12),
              Text(label, style: TextStyle(color: selected ? textPrimary : textSecondary, fontSize: 12, fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDesktopTopBar() {
    return Container(
      height: 76,
      padding: const EdgeInsets.symmetric(horizontal: 30),
      decoration: const BoxDecoration(
        color: sidebarBackground,
        border: Border(bottom: BorderSide(color: borderColor, width: .7)),
      ),
      child: Row(
        children: [
          Text(_pageTitles[_selectedPage], style: const TextStyle(color: textPrimary, fontSize: 18, fontWeight: FontWeight.w700)),
          const Spacer(),
          _connectionPill(),
          const SizedBox(width: 12),
          IconButton(
            tooltip: 'Refresh data',
            onPressed: () => _refreshData(),
            icon: const Icon(Icons.refresh_rounded, color: textSecondary),
          ),
          const SizedBox(width: 8),
          const CircleAvatar(
            radius: 17,
            backgroundColor: panelRaised,
            child: Icon(Icons.water_drop_outlined, color: accentColor, size: 17),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileTopBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(17, 18, 12, 15),
      decoration: const BoxDecoration(
        color: sidebarBackground,
        border: Border(bottom: BorderSide(color: borderColor, width: .7)),
      ),
      child: SafeArea(
        bottom: false,
        child: Row(
          children: [
            const Icon(Icons.water_drop_rounded, color: accentColor, size: 23),
            const SizedBox(width: 9),
            const Text('HYDROSYNC', style: TextStyle(color: textPrimary, fontWeight: FontWeight.w800, letterSpacing: 1.1)),
            const Spacer(),
            _connectionPill(compact: true),
            IconButton(onPressed: () => _refreshData(), icon: const Icon(Icons.refresh_rounded, color: textSecondary)),
          ],
        ),
      ),
    );
  }

  Widget _connectionPill({bool compact = false}) {
    final color = _apiOnline ? goodColor : dangerColor;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 11, vertical: 7),
      decoration: BoxDecoration(
        color: color.withOpacity(.09),
        borderRadius: BorderRadius.circular(30),
        border: Border.all(color: color.withOpacity(.28)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          if (!compact) ...[
            const SizedBox(width: 7),
            Text(_apiOnline ? 'BACKEND ONLINE' : 'BACKEND OFFLINE', style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .6)),
          ],
        ],
      ),
    );
  }

  Widget _buildMobileNavigation() {
    return Container(
      color: sidebarBackground,
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: Row(
        children: [
          _mobileNavItem(0, Icons.grid_view_rounded, 'Overview'),
          _mobileNavItem(1, Icons.show_chart_rounded, 'Analytics'),
          _mobileNavItem(2, Icons.auto_awesome_rounded, 'AI'),
          _mobileNavItem(3, Icons.science_outlined, 'Lab'),
          _mobileNavItem(4, Icons.sensors_rounded, 'Devices'),
          _mobileNavItem(5, Icons.warning_amber_rounded, 'Alerts'),
        ],
      ),
    );
  }

  Widget _mobileNavItem(int index, IconData icon, String label) {
    final selected = _selectedPage == index;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _selectedPage = index),
        borderRadius: BorderRadius.circular(9),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: selected ? accentColor.withOpacity(.10) : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Column(
            children: [
              Icon(icon, color: selected ? accentColor : textSecondary, size: 18),
              const SizedBox(height: 4),
              Text(label, style: TextStyle(color: selected ? textPrimary : textSecondary, fontSize: 9, fontWeight: selected ? FontWeight.w700 : FontWeight.w500)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSelectedPage() {
    return RefreshIndicator(
      color: accentColor,
      backgroundColor: panelRaised,
      onRefresh: _refreshData,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(24, 25, 24, 35),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1500),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_errorMessage != null) _buildErrorBanner(),
                if (_loading && _readings.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 100),
                    child: Center(child: CircularProgressIndicator(color: accentColor)),
                  )
                else ...[
                  switch (_selectedPage) {
                    1 => _buildAnalyticsPage(),
                    2 => _buildInsightsPage(),
                    3 => _buildScenarioLabPage(),
                    4 => _buildDevicesPage(),
                    5 => _buildIncidentPage(),
                    _ => _buildOverviewPage(),
                  },
                ],
                const SizedBox(height: 24),
                Row(
                  children: [
                    const Text('HYDROSYNC', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1.1)),
                    const Spacer(),
                    Text(
                      'Auto-refresh: 5 seconds  •  ${_lastSuccessfulRefresh == null ? 'Waiting for data' : 'Synced ${_formatClock(_lastSuccessfulRefresh)}'}',
                      style: const TextStyle(color: textSecondary, fontSize: 9),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorBanner() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 18),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: dangerColor.withOpacity(.08),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: dangerColor.withOpacity(.3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.warning_amber_rounded, color: dangerColor, size: 19),
          const SizedBox(width: 10),
          Expanded(child: Text(_errorMessage!, style: const TextStyle(color: textPrimary, fontSize: 12, height: 1.45))),
          TextButton(onPressed: () => _refreshData(), child: const Text('RETRY')),
        ],
      ),
    );
  }

  Widget _buildOverviewPage() {
    final reading = _latestReading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _pageHeading(
          'Water monitoring overview',
          'Live environmental measurements and system intelligence.',
          trailing: _freshnessBadge(),
        ),
        const SizedBox(height: 22),
        _buildMetricGrid(reading),
        const SizedBox(height: 20),
        _buildOverviewMiddle(),
        const SizedBox(height: 20),
        _buildRecentReadings(),
      ],
    );
  }

  Widget _pageHeading(String title, String subtitle, {Widget? trailing}) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 560;
        return Row(
          crossAxisAlignment: compact ? CrossAxisAlignment.start : CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(color: textPrimary, fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -.4)),
                  const SizedBox(height: 5),
                  Text(subtitle, style: const TextStyle(color: textSecondary, fontSize: 12, height: 1.4)),
                ],
              ),
            ),
            if (trailing != null && !compact) ...[
              const SizedBox(width: 12),
              trailing,
            ],
          ],
        );
      },
    );
  }

  Widget _freshnessBadge() {
    final fresh = _hasFreshReading;
    final color = fresh ? goodColor : warningColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(color: color.withOpacity(.08), borderRadius: BorderRadius.circular(30), border: Border.all(color: color.withOpacity(.25))),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(fresh ? Icons.sensors_rounded : Icons.sensors_off_rounded, color: color, size: 15),
          const SizedBox(width: 7),
          Text(fresh ? 'RECEIVING DATA' : 'DATA NOT FRESH', style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .6)),
        ],
      ),
    );
  }

  Widget _buildMetricGrid(Reading? reading) {
    final metrics = [
      _MetricInfo('pH level', reading == null ? '—' : reading.ph.toStringAsFixed(2), 'pH', Icons.science_outlined, cyanColor, 'Acidity / alkalinity'),
      _MetricInfo('Turbidity', reading == null ? '—' : reading.turbidity.toStringAsFixed(2), 'NTU', Icons.blur_on_rounded, accentColor, 'Water cloudiness'),
      _MetricInfo('Temperature', reading == null ? '—' : reading.temperature.toStringAsFixed(2), '°C', Icons.thermostat_rounded, warningColor, 'Water temperature'),
      _MetricInfo('Dissolved solids', reading == null ? '—' : reading.tds.toStringAsFixed(2), 'ppm', Icons.bubble_chart_rounded, const Color(0xFF9D91F5), 'Total dissolved solids'),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 1100 ? 4 : constraints.maxWidth >= 600 ? 2 : 1;
        final spacing = 13.0;
        final itemWidth = (constraints.maxWidth - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: metrics.map((metric) => SizedBox(width: itemWidth, child: _metricCard(metric))).toList(),
        );
      },
    );
  }

  Widget _metricCard(_MetricInfo metric) {
    return Container(
      padding: const EdgeInsets.all(17),
      decoration: BoxDecoration(
        color: panelBackground,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 33,
                height: 33,
                decoration: BoxDecoration(color: metric.color.withOpacity(.12), borderRadius: BorderRadius.circular(10)),
                child: Icon(metric.icon, color: metric.color, size: 18),
              ),
              const Spacer(),
              const Icon(Icons.more_horiz_rounded, color: textSecondary, size: 18),
            ],
          ),
          const SizedBox(height: 15),
          Text(metric.label, style: const TextStyle(color: textSecondary, fontSize: 11, fontWeight: FontWeight.w600)),
          const SizedBox(height: 5),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Flexible(child: Text(metric.value, style: const TextStyle(color: textPrimary, fontSize: 27, fontWeight: FontWeight.w800, letterSpacing: -.8), overflow: TextOverflow.ellipsis)),
              const SizedBox(width: 6),
              Padding(padding: const EdgeInsets.only(bottom: 4), child: Text(metric.unit, style: TextStyle(color: metric.color, fontSize: 10, fontWeight: FontWeight.w700))),
            ],
          ),
          const SizedBox(height: 5),
          Text(metric.subtitle, style: const TextStyle(color: textSecondary, fontSize: 9)),
        ],
      ),
    );
  }

  Widget _buildOverviewMiddle() {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 850) {
          return Column(
            children: [
              _buildTrendPanel(),
              const SizedBox(height: 16),
              _buildAiSummaryPanel(),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 3, child: _buildTrendPanel()),
            const SizedBox(width: 16),
            Expanded(flex: 2, child: _buildAiSummaryPanel()),
          ],
        );
      },
    );
  }

  Widget _panel({required Widget child, EdgeInsets padding = const EdgeInsets.all(18)}) {
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: panelBackground,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: borderColor),
      ),
      child: child,
    );
  }

  Widget _buildTrendPanel() {
    final ordered = _readings.reversed.toList();
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Measurement trends', style: TextStyle(color: textPrimary, fontSize: 14, fontWeight: FontWeight.w800)),
                    SizedBox(height: 4),
                    Text('Recent readings from the selected device', style: TextStyle(color: textSecondary, fontSize: 10)),
                  ],
                ),
              ),
              const Icon(Icons.query_stats_rounded, color: accentColor, size: 20),
            ],
          ),
          const SizedBox(height: 15),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: ['pH', 'Turbidity', 'Temperature', 'TDS'].map((metric) {
              final selected = _selectedMetric == metric;
              return ChoiceChip(
                label: Text(metric, style: TextStyle(fontSize: 10, color: selected ? pageBackground : textSecondary, fontWeight: FontWeight.w700)),
                selected: selected,
                onSelected: (_) => setState(() => _selectedMetric = metric),
                selectedColor: accentColor,
                backgroundColor: panelRaised,
                side: BorderSide(color: selected ? accentColor : borderColor),
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 4),
              );
            }).toList(),
          ),
          const SizedBox(height: 10),
          SizedBox(height: 205, child: _buildLineChart(ordered, _selectedMetric)),
          const SizedBox(height: 4),
          Text('${ordered.length} readings  •  ${ordered.isEmpty ? 'Waiting for measurements' : 'Oldest to newest'}', style: const TextStyle(color: textSecondary, fontSize: 9)),
        ],
      ),
    );
  }

  Widget _buildLineChart(List<Reading> readings, String metric) {
    if (readings.length < 2) {
      return const Center(child: Text('At least two readings are needed to draw a trend.', style: TextStyle(color: textSecondary, fontSize: 11)));
    }
    final values = readings.map((reading) => reading.valueFor(metric)).toList();
    final minValue = values.reduce((a, b) => a < b ? a : b);
    final maxValue = values.reduce((a, b) => a > b ? a : b);
    final spread = maxValue - minValue;
    final margin = spread == 0 ? (maxValue.abs() * .08 + .5) : spread * .22;
    final minY = minValue - margin;
    final maxY = maxValue + margin;
    final spots = values.asMap().entries.map((entry) => FlSpot(entry.key.toDouble(), entry.value)).toList();
    final chartColor = metric == 'Temperature' ? warningColor : metric == 'TDS' ? const Color(0xFF9D91F5) : metric == 'Turbidity' ? accentColor : cyanColor;
    final maxX = math.max(1, readings.length - 1).toDouble();

    return LineChart(
      LineChartData(
        minX: 0,
        maxX: maxX,
        minY: minY,
        maxY: maxY,
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          horizontalInterval: (maxY - minY) / 4,
          getDrawingHorizontalLine: (value) => FlLine(color: borderColor.withOpacity(.65), strokeWidth: .7, dashArray: [4, 4]),
        ),
        borderData: FlBorderData(show: false),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 42,
              getTitlesWidget: (value, meta) => Padding(
                padding: const EdgeInsets.only(right: 7),
                child: Text(value.toStringAsFixed(metric == 'pH' ? 1 : 0), style: const TextStyle(color: textSecondary, fontSize: 9)),
              ),
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 25,
              interval: math.max(1, (readings.length - 1) / 3).toDouble(),
              getTitlesWidget: (value, meta) {
                final index = value.round();
                if (index < 0 || index >= readings.length) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 7),
                  child: Text(_formatClock(readings[index].timestamp), style: const TextStyle(color: textSecondary, fontSize: 8)),
                );
              },
            ),
          ),
        ),
        lineTouchData: LineTouchData(
          touchTooltipData: LineTouchTooltipData(
            getTooltipItems: (items) => items.map((item) {
              return LineTooltipItem(
                '${item.y.toStringAsFixed(2)} ${readings[item.x.round()].unitFor(metric)}',
                const TextStyle(color: textPrimary, fontSize: 10, fontWeight: FontWeight.w700),
              );
            }).toList(),
          ),
        ),
        lineBarsData: [
          LineChartBarData(
            spots: spots,
            isCurved: true,
            curveSmoothness: .22,
            color: chartColor,
            barWidth: 2.5,
            isStrokeCapRound: true,
            dotData: const FlDotData(show: false),
            belowBarData: BarAreaData(show: true, color: chartColor.withOpacity(.10)),
          ),
        ],
      ),
      duration: const Duration(milliseconds: 250),
    );
  }

  Widget _buildAiSummaryPanel() {
    final condition = _classification['predicted_condition']?.toString() ?? 'Awaiting analysis';
    final confidence = (_classification['confidence'] as num?)?.toDouble();
    final anomaly = _anomaly['is_anomaly'] == true;
    final anomalyColor = anomaly ? dangerColor : goodColor;
    final recommendation = _analysis['recommendation']?.toString() ?? 'No recommendation is available yet.';
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(width: 32, height: 32, decoration: BoxDecoration(color: accentColor.withOpacity(.12), borderRadius: BorderRadius.circular(9)), child: const Icon(Icons.auto_awesome_rounded, color: accentColor, size: 17)),
              const SizedBox(width: 10),
              const Expanded(child: Text('AI water assessment', style: TextStyle(color: textPrimary, fontSize: 14, fontWeight: FontWeight.w800))),
              const Text('ML', style: TextStyle(color: accentColor, fontSize: 9, fontWeight: FontWeight.w900, letterSpacing: 1.2)),
            ],
          ),
          const SizedBox(height: 18),
          const Text('PREDICTED CONDITION', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w700, letterSpacing: 1)),
          const SizedBox(height: 7),
          Text(_prettyLabel(condition), style: const TextStyle(color: textPrimary, fontSize: 21, fontWeight: FontWeight.w800)),
          const SizedBox(height: 5),
          Text(confidence == null ? 'Confidence unavailable' : 'Model-estimated confidence: ${(confidence * 100).toStringAsFixed(1)}%', style: const TextStyle(color: textSecondary, fontSize: 10)),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
            decoration: BoxDecoration(color: anomalyColor.withOpacity(.08), borderRadius: BorderRadius.circular(9), border: Border.all(color: anomalyColor.withOpacity(.22))),
            child: Row(
              children: [
                Icon(anomaly ? Icons.warning_amber_rounded : Icons.verified_outlined, color: anomalyColor, size: 17),
                const SizedBox(width: 8),
                Expanded(child: Text(anomaly ? 'Anomaly detected' : 'No anomaly detected', style: TextStyle(color: anomalyColor, fontSize: 11, fontWeight: FontWeight.w700))),
              ],
            ),
          ),
          const SizedBox(height: 15),
          const Text('RECOMMENDATION', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w700, letterSpacing: 1)),
          const SizedBox(height: 6),
          Text(recommendation, style: const TextStyle(color: textPrimary, fontSize: 11, height: 1.5)),
          const SizedBox(height: 15),
          const Text('Prototype model output — not a certified water-safety determination.', style: TextStyle(color: warningColor, fontSize: 9, height: 1.4)),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(onPressed: () => setState(() => _selectedPage = 2), child: const Text('VIEW AI INSIGHTS  →', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800))),
          ),
        ],
      ),
    );
  }

  Widget _buildRecentReadings() {
    final recent = _readings.take(6).toList();
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(child: Text('Recent readings', style: TextStyle(color: textPrimary, fontSize: 14, fontWeight: FontWeight.w800))),
              TextButton(onPressed: () => setState(() => _selectedPage = 1), child: const Text('VIEW ANALYTICS  →', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800))),
            ],
          ),
          const SizedBox(height: 7),
          if (recent.isEmpty)
            const Text('No readings have been received yet.', style: TextStyle(color: textSecondary, fontSize: 11))
          else ...[
            _readingTableHeader(),
            const Divider(color: borderColor, height: 18),
            ...recent.map(_readingTableRow),
          ],
        ],
      ),
    );
  }

  Widget _readingTableHeader() {
    return const Row(
      children: [
        Expanded(flex: 2, child: Text('TIME', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .7))),
        Expanded(child: Text('pH', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800))),
        Expanded(child: Text('TURBIDITY', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800))),
        Expanded(child: Text('TEMP.', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800))),
        Expanded(child: Text('TDS', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800))),
      ],
    );
  }

  Widget _readingTableRow(Reading reading) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(flex: 2, child: Text(_formatDateTime(reading.timestamp), style: const TextStyle(color: textSecondary, fontSize: 9))),
          Expanded(child: Text(reading.ph.toStringAsFixed(2), style: const TextStyle(color: textPrimary, fontSize: 10, fontWeight: FontWeight.w700))),
          Expanded(child: Text(reading.turbidity.toStringAsFixed(2), style: const TextStyle(color: textPrimary, fontSize: 10))),
          Expanded(child: Text(reading.temperature.toStringAsFixed(1), style: const TextStyle(color: textPrimary, fontSize: 10))),
          Expanded(child: Text(reading.tds.toStringAsFixed(1), style: const TextStyle(color: textPrimary, fontSize: 10))),
        ],
      ),
    );
  }

  Widget _buildAnalyticsPage() {
    final reading = _latestReading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _pageHeading('Water analytics', 'Explore historical sensor measurements for $defaultDeviceId.'),
        const SizedBox(height: 20),
        _buildMetricGrid(reading),
        const SizedBox(height: 18),
        _buildTrendPanel(),
        const SizedBox(height: 18),
        _buildRecentReadings(),
      ],
    );
  }

  Widget _buildInsightsPage() {
    final condition = _classification['predicted_condition']?.toString() ?? 'Unavailable';
    final confidence = (_classification['confidence'] as num?)?.toDouble();
    final anomaly = _anomaly['is_anomaly'] == true;
    final deviations = _explanation['largest_baseline_deviations'];
    final notable = _explanation['notable_parameters'];
    final recommendation = _analysis['recommendation']?.toString() ?? 'No recommendation available.';
    final accuracy = (_classifierMetrics['accuracy'] as num?)?.toDouble();
    final recall = (_anomalyMetrics['recall'] as num?)?.toDouble();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _pageHeading('AI insights', 'Model classifications, anomaly signals and explainability.'),
        const SizedBox(height: 20),
        LayoutBuilder(
          builder: (context, constraints) {
            final twoColumns = constraints.maxWidth >= 760;
            final classificationCard = _panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('CLASSIFICATION', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1)),
                  const SizedBox(height: 10),
                  Text(_prettyLabel(condition), style: const TextStyle(color: textPrimary, fontSize: 22, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 7),
                  Text(confidence == null ? 'Confidence unavailable' : '${(confidence * 100).toStringAsFixed(1)}% model-estimated confidence', style: const TextStyle(color: accentColor, fontSize: 11, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 12),
                  Text(_classification['interpretation']?.toString() ?? 'The classifier output is unavailable.', style: const TextStyle(color: textSecondary, fontSize: 10, height: 1.5)),
                  const SizedBox(height: 14),
                  const Divider(color: borderColor),
                  _simpleInfoRow('Model', 'Random Forest'),
                  _simpleInfoRow('Version', _modelStatus['model_version']?.toString() ?? '—'),
                ],
              ),
            );
            final anomalyCard = _panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('ANOMALY DETECTION', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1)),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Icon(anomaly ? Icons.warning_amber_rounded : Icons.check_circle_outline_rounded, color: anomaly ? dangerColor : goodColor, size: 24),
                      const SizedBox(width: 9),
                      Expanded(child: Text(anomaly ? 'Anomaly detected' : 'No anomaly detected', style: TextStyle(color: anomaly ? dangerColor : goodColor, fontSize: 17, fontWeight: FontWeight.w800))),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(_anomaly['summary']?.toString() ?? 'Anomaly summary unavailable.', style: const TextStyle(color: textSecondary, fontSize: 10, height: 1.5)),
                  const SizedBox(height: 15),
                  const Divider(color: borderColor),
                  _simpleInfoRow('Model', 'Isolation Forest'),
                  _simpleInfoRow('Anomaly score', _anomaly['anomaly_score']?.toString() ?? '—'),
                ],
              ),
            );
            if (!twoColumns) {
              return Column(children: [classificationCard, const SizedBox(height: 14), anomalyCard]);
            }
            return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: classificationCard), const SizedBox(width: 15), Expanded(child: anomalyCard)]);
          },
        ),
        const SizedBox(height: 16),
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Model explanation', style: TextStyle(color: textPrimary, fontSize: 14, fontWeight: FontWeight.w800)),
              const SizedBox(height: 5),
              Text(_explanation['explanation_method']?.toString() ?? 'Explanation unavailable.', style: const TextStyle(color: textSecondary, fontSize: 10)),
              const SizedBox(height: 15),
              if (deviations is List && deviations.isNotEmpty)
                ...deviations.take(4).map((item) {
                  final map = _map(item);
                  final deviation = (map['baseline_deviation'] as num?)?.toDouble() ?? 0;
                  final name = _prettyLabel(map['parameter']?.toString() ?? 'Parameter');
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 13),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(child: Text(name, style: const TextStyle(color: textPrimary, fontSize: 11, fontWeight: FontWeight.w700))),
                            Text('${deviation >= 0 ? '+' : ''}${deviation.toStringAsFixed(2)} SD', style: TextStyle(color: deviation.abs() >= 2 ? warningColor : textSecondary, fontSize: 10, fontWeight: FontWeight.w700)),
                          ],
                        ),
                        const SizedBox(height: 6),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(5),
                          child: LinearProgressIndicator(
                            value: (deviation.abs() / 4).clamp(0.0, 1.0).toDouble(),
                            minHeight: 6,
                            backgroundColor: panelRaised,
                            valueColor: AlwaysStoppedAnimation<Color>(deviation.abs() >= 2 ? warningColor : accentColor),
                          ),
                        ),
                      ],
                    ),
                  );
                })
              else
                const Text('No baseline deviations are available.', style: TextStyle(color: textSecondary, fontSize: 11)),
              if (notable is List && notable.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text('Notable parameters: ${notable.map((item) => _prettyLabel(item.toString())).join(', ')}', style: const TextStyle(color: warningColor, fontSize: 10)),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        _buildModelPerformance(accuracy: accuracy, anomalyRecall: recall),
        const SizedBox(height: 16),
        _buildFeatureImportancePanel(),
        const SizedBox(height: 16),
        _buildDiagnosticPanel(),
        const SizedBox(height: 16),
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('SYSTEM RECOMMENDATION', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1)),
              const SizedBox(height: 8),
              Text(recommendation, style: const TextStyle(color: textPrimary, fontSize: 12, height: 1.5)),
              const SizedBox(height: 10),
              const Text('HYDROSYNC is a research prototype. Its outputs are not a certified assessment of drinking-water safety or contamination.', style: TextStyle(color: warningColor, fontSize: 10, height: 1.5)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDiagnosticPanel() {
    final diagnostic = _diagnostic;
    if (diagnostic.isEmpty) {
      return _panel(
        child: const Text(
          'Diagnostic Advisor data is not available yet. Confirm that the backend diagnostic module is connected to the ML engine.',
          style: TextStyle(color: textSecondary, fontSize: 11, height: 1.5),
        ),
      );
    }

    final status = diagnostic['status']?.toString() ?? 'unknown';
    final statusColor = status == 'routine'
        ? goodColor
        : status == 'uncertain'
            ? warningColor
            : dangerColor;
    final explanations = diagnostic['possible_explanations'] is List
        ? (diagnostic['possible_explanations'] as List)
        : const <dynamic>[];
    final evidence = diagnostic['evidence'] is List
        ? (diagnostic['evidence'] as List)
        : const <dynamic>[];
    final actions = diagnostic['recommended_actions'] is List
        ? (diagnostic['recommended_actions'] as List)
        : const <dynamic>[];

    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'DIAGNOSTIC ADVISOR',
                  style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1),
                ),
              ),
              _smallStatusBadge(status.toUpperCase(), statusColor),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            diagnostic['title']?.toString() ?? 'Diagnostic result',
            style: const TextStyle(color: textPrimary, fontSize: 19, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 7),
          Text(
            diagnostic['summary']?.toString() ?? 'No diagnostic summary is available.',
            style: const TextStyle(color: textSecondary, fontSize: 11, height: 1.5),
          ),
          if (evidence.isNotEmpty) ...[
            const SizedBox(height: 16),
            const Text('SUPPORTING MEASUREMENT EVIDENCE', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .8)),
            const SizedBox(height: 7),
            ...evidence.take(4).map((item) {
              final row = _map(item);
              final deviation = (row['baseline_deviation'] as num?)?.toDouble();
              final observed = row['observed_value'];
              return _simpleInfoRow(
                _prettyLabel(row['parameter']?.toString() ?? 'Parameter'),
                '${observed ?? '—'}  •  ${deviation == null ? '—' : '${deviation >= 0 ? '+' : ''}${deviation.toStringAsFixed(2)} SD'}',
              );
            }),
          ],
          if (explanations.isNotEmpty) ...[
            const SizedBox(height: 15),
            const Text('POSSIBLE EXPLANATIONS', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .8)),
            const SizedBox(height: 7),
            ...explanations.map((item) => _bulletText(item.toString())),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 15),
            const Text('RECOMMENDED NEXT STEPS', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: .8)),
            const SizedBox(height: 7),
            ...actions.map((item) {
              final action = _map(item);
              return Padding(
                padding: const EdgeInsets.only(bottom: 11),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 23,
                      height: 23,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: accentColor.withOpacity(.12), borderRadius: BorderRadius.circular(7)),
                      child: const Icon(Icons.checklist_rounded, color: accentColor, size: 14),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(action['action']?.toString() ?? 'Review this measurement.', style: const TextStyle(color: textPrimary, fontSize: 10, height: 1.45, fontWeight: FontWeight.w600)),
                          if (action['reason'] != null) ...[
                            const SizedBox(height: 3),
                            Text(action['reason'].toString(), style: const TextStyle(color: textSecondary, fontSize: 9, height: 1.4)),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(color: warningColor.withOpacity(.07), borderRadius: BorderRadius.circular(9), border: Border.all(color: warningColor.withOpacity(.2))),
            child: Text(
              diagnostic['limitations']?.toString() ?? 'This prototype is not validated for determining drinking-water safety.',
              style: const TextStyle(color: textSecondary, fontSize: 9, height: 1.5),
            ),
          ),
          if (diagnostic['professional_testing_recommended'] == true) ...[
            const SizedBox(height: 10),
            const Text('Professional testing is recommended if the unusual pattern is confirmed.', style: TextStyle(color: warningColor, fontSize: 10, fontWeight: FontWeight.w700)),
          ],
          if (diagnostic['escalation_guidance'] != null) ...[
            const SizedBox(height: 7),
            Text(diagnostic['escalation_guidance'].toString(), style: const TextStyle(color: textSecondary, fontSize: 9, height: 1.45)),
          ],
        ],
      ),
    );
  }

  Widget _bulletText(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('•  ', style: TextStyle(color: accentColor, fontSize: 11)),
          Expanded(child: Text(text, style: const TextStyle(color: textSecondary, fontSize: 10, height: 1.45))),
        ],
      ),
    );
  }

  Widget _buildScenarioLabPage() {
    final activeScenario = _simulationControl['scenario']?.toString() ?? 'cycle';
    final enabled = _simulationControl['enabled'] != false;
    final updatedAt = DateTime.tryParse(_simulationControl['updated_at']?.toString() ?? '')?.toLocal();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _pageHeading(
          'Scenario Lab',
          'Control synthetic sensor conditions and observe how HYDROSYNC responds.',
        ),
        const SizedBox(height: 18),
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.tune_rounded, color: accentColor, size: 21),
                  const SizedBox(width: 9),
                  const Expanded(child: Text('SIMULATION CONTROL', style: TextStyle(color: textPrimary, fontSize: 13, fontWeight: FontWeight.w800))),
                  _smallStatusBadge(enabled ? 'RUNNING' : 'PAUSED', enabled ? goodColor : warningColor),
                ],
              ),
              const SizedBox(height: 13),
              _simpleInfoRow('Device', defaultDeviceId),
              _simpleInfoRow('Selected scenario', _prettyLabel(activeScenario)),
              _simpleInfoRow('Last control update', updatedAt == null ? 'Default / not changed' : _formatDateTime(updatedAt)),
              const SizedBox(height: 12),
              Wrap(
                spacing: 9,
                runSpacing: 9,
                children: [
                  OutlinedButton.icon(
                    onPressed: _simulationUpdating ? null : () => _updateSimulationControl(enabled: !enabled),
                    icon: Icon(enabled ? Icons.pause_rounded : Icons.play_arrow_rounded),
                    label: Text(enabled ? 'PAUSE SIMULATOR' : 'RESUME SIMULATOR'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _simulationUpdating ? null : () => _updateSimulationControl(scenario: 'normal', enabled: true),
                    icon: const Icon(Icons.restart_alt_rounded),
                    label: const Text('RETURN TO NORMAL'),
                  ),
                  if (_simulationUpdating)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                      child: SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2, color: accentColor)),
                    ),
                ],
              ),
              if (_simulationMessage != null) ...[
                const SizedBox(height: 10),
                Text(_simulationMessage!, style: TextStyle(color: _simulationMessage!.startsWith('Could not') ? dangerColor : accentColor, fontSize: 10, height: 1.45)),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        const Text('SELECT A SCENARIO', style: TextStyle(color: textSecondary, fontSize: 9, fontWeight: FontWeight.w800, letterSpacing: 1)),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth >= 900 ? 3 : constraints.maxWidth >= 560 ? 2 : 1;
            final spacing = 12.0;
            final width = (constraints.maxWidth - spacing * (columns - 1)) / columns;
            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: _scenarioOptions.map((option) {
                final id = option['id']!;
                final selected = id == activeScenario;
                return SizedBox(
                  width: width,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(13),
                    onTap: _simulationUpdating ? null : () => _updateSimulationControl(scenario: id, enabled: true),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: selected ? accentColor.withOpacity(.09) : panelBackground,
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: selected ? accentColor.withOpacity(.6) : borderColor),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(child: Text(option['title']!, style: const TextStyle(color: textPrimary, fontSize: 12, fontWeight: FontWeight.w800))),
                              if (selected) const Icon(Icons.check_circle_rounded, color: accentColor, size: 17),
                            ],
                          ),
                          const SizedBox(height: 7),
                          Text(option['description']!, style: const TextStyle(color: textSecondary, fontSize: 10, height: 1.45)),
                          const SizedBox(height: 12),
                          Text(selected ? (enabled ? 'ACTIVE SCENARIO' : 'SELECTED • PAUSED') : 'SELECT SCENARIO', style: TextStyle(color: selected ? accentColor : textSecondary, fontSize: 8, fontWeight: FontWeight.w900, letterSpacing: .7)),
                        ],
                      ),
                    ),
                  ),
                );
              }).toList(),
            );
          },
        ),
        const SizedBox(height: 16),
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('HOW TO RUN A DEMONSTRATION', style: TextStyle(color: textPrimary, fontSize: 13, fontWeight: FontWeight.w800)),
              const SizedBox(height: 10),
              _bulletText('Keep FastAPI and the HYDROSYNC simulator running in their terminal windows.'),
              _bulletText('Select a scenario above. The simulator checks the control setting on its next polling cycle.'),
              _bulletText('Open AI insights to see the classification, anomaly result, diagnostic evidence and recommended checks.'),
              const SizedBox(height: 10),
              const Text('All scenarios use synthetic measurements aligned with the current training-data distributions. They are demonstrations, not real water samples or validated contamination tests.', style: TextStyle(color: warningColor, fontSize: 9, height: 1.5)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildModelPerformance({double? accuracy, double? anomalyRecall}) {
    final sampleCount = (_modelStatus['sample_count'] as num?)?.toInt();
    final synthetic = _modelStatus['training_data']?.toString() == 'synthetic';
    final validated = _modelStatus['real_world_validated'] == true;
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Model performance & provenance', style: TextStyle(color: textPrimary, fontSize: 14, fontWeight: FontWeight.w800)),
          const SizedBox(height: 5),
          const Text('Held-out evaluation metrics reported by the training pipeline', style: TextStyle(color: textSecondary, fontSize: 10)),
          const SizedBox(height: 15),
          LayoutBuilder(
            builder: (context, constraints) {
              final count = constraints.maxWidth > 620 ? 3 : 1;
              final width = (constraints.maxWidth - (count - 1) * 12) / count;
              final items = [
                _PerformanceMetric('Classifier accuracy', accuracy == null ? '—' : '${(accuracy * 100).toStringAsFixed(1)}%', 'Random Forest'),
                _PerformanceMetric('Anomaly recall', anomalyRecall == null ? '—' : '${(anomalyRecall * 100).toStringAsFixed(1)}%', 'Isolation Forest'),
                _PerformanceMetric('Training samples', sampleCount?.toString() ?? '—', 'Synthetic dataset'),
              ];
              return Wrap(spacing: 12, runSpacing: 12, children: items.map((item) => SizedBox(width: width, child: _performanceTile(item))).toList());
            },
          ),
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: warningColor.withOpacity(.08), borderRadius: BorderRadius.circular(9), border: Border.all(color: warningColor.withOpacity(.25))),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.info_outline_rounded, color: warningColor, size: 17),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    synthetic && !validated
                        ? 'Important: these metrics were calculated using synthetic training and test data. The model has not been validated against real-world water samples; displayed accuracy is not real-world accuracy.'
                        : 'Real-world validation status: ${validated ? 'validated' : 'not validated'}.',
                    style: const TextStyle(color: textPrimary, fontSize: 10, height: 1.5),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFeatureImportancePanel() {
    final entries = _featureImportance.entries.toList()
      ..sort((a, b) => (b.value as num).compareTo(a.value as num));
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Global feature importance', style: TextStyle(color: textPrimary, fontSize: 14, fontWeight: FontWeight.w800)),
          const SizedBox(height: 5),
          const Text('Relative contribution reported by the Random Forest model', style: TextStyle(color: textSecondary, fontSize: 10)),
          const SizedBox(height: 15),
          if (entries.isEmpty)
            const Text('Feature importance data is not available.', style: TextStyle(color: textSecondary, fontSize: 11))
          else
            ...entries.map((entry) {
              final value = (entry.value as num).toDouble();
              return Padding(
                padding: const EdgeInsets.only(bottom: 13),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(child: Text(_prettyLabel(entry.key), style: const TextStyle(color: textPrimary, fontSize: 10, fontWeight: FontWeight.w700))),
                        Text('${(value * 100).toStringAsFixed(1)}%', style: const TextStyle(color: accentColor, fontSize: 10, fontWeight: FontWeight.w800)),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(5),
                      child: LinearProgressIndicator(
                        value: value.clamp(0.0, 1.0).toDouble(),
                        minHeight: 6,
                        backgroundColor: panelRaised,
                        valueColor: const AlwaysStoppedAnimation<Color>(accentColor),
                      ),
                    ),
                  ],
                ),
              );
            }),
          const Text('Importance is a model-level measure, not a causal explanation for an individual reading.', style: TextStyle(color: textSecondary, fontSize: 9, height: 1.45)),
        ],
      ),
    );
  }

  Widget _performanceTile(_PerformanceMetric metric) {
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(color: panelRaised, borderRadius: BorderRadius.circular(10), border: Border.all(color: borderColor)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(metric.label, style: const TextStyle(color: textSecondary, fontSize: 9)),
          const SizedBox(height: 7),
          Text(metric.value, style: const TextStyle(color: textPrimary, fontSize: 22, fontWeight: FontWeight.w800)),
          const SizedBox(height: 3),
          Text(metric.subtitle, style: const TextStyle(color: accentColor, fontSize: 9, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _buildIncidentPage() {
  final openCount = _incidents
      .where((i) => i['status'] == 'open')
      .length;

  final acknowledgedCount = _incidents
      .where((i) => i['status'] == 'acknowledged')
      .length;

  final resolvedCount = _incidents
      .where((i) => i['status'] == 'resolved')
      .length;

  final visibleIncidents = _incidents.where((incident) {
    if (_incidentFilter == 'all') return true;
    return incident['status'] == _incidentFilter;
  }).toList();

  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _pageHeading(
        'Incident Center',
        'Monitor, investigate and manage unusual sensor patterns.',
        trailing: OutlinedButton.icon(
          onPressed: _refreshIncidents,
          icon: const Icon(Icons.refresh, size: 16),
          label: const Text('Refresh'),
        ),
      ),

      const SizedBox(height: 22),

      if (_incidentError != null)
        _panel(
          child: Text(
            'Incident API error: $_incidentError',
            style: const TextStyle(color: dangerColor),
          ),
        ),

      if (_incidentError != null)
        const SizedBox(height: 12),

      LayoutBuilder(
        builder: (context, constraints) {
          final columns = constraints.maxWidth >= 850 ? 3 : 1;

          return GridView.count(
            crossAxisCount: columns,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisSpacing: 12,
            mainAxisSpacing: 12,
            childAspectRatio: columns == 3 ? 2.5 : 4.0,
            children: [
              _incidentStatCard(
                'OPEN INCIDENTS',
                openCount,
                dangerColor,
                Icons.warning_amber_rounded,
              ),
              _incidentStatCard(
                'ACKNOWLEDGED',
                acknowledgedCount,
                warningColor,
                Icons.visibility_outlined,
              ),
              _incidentStatCard(
                'RESOLVED',
                resolvedCount,
                goodColor,
                Icons.check_circle_outline,
              ),
            ],
          );
        },
      ),

      const SizedBox(height: 24),

      _panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'INCIDENT HISTORY',
              style: TextStyle(
                color: textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w800,
                letterSpacing: .6,
              ),
            ),

            const SizedBox(height: 14),

            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _incidentFilterChip('all', 'All'),
                _incidentFilterChip('open', 'Open'),
                _incidentFilterChip('acknowledged', 'Acknowledged'),
                _incidentFilterChip('resolved', 'Resolved'),
              ],
            ),

            const SizedBox(height: 18),

            if (_incidentsLoading && _incidents.isEmpty)
              const Center(
                child: CircularProgressIndicator(
                  color: accentColor,
                ),
              )
            else if (visibleIncidents.isEmpty)
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 35),
                  child: Column(
                    children: [
                      Icon(
                        Icons.verified_user_outlined,
                        color: goodColor,
                        size: 34,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'No incidents in this category',
                        style: TextStyle(
                          color: textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 5),
                      const Text(
                        'New incidents will appear automatically.',
                        style: TextStyle(
                          color: textSecondary,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              ...visibleIncidents.map(_incidentListItem),
          ],
        ),
      ),

      const SizedBox(height: 14),

      const Text(
        'Incident severity represents prototype monitoring priority, '
        'not a confirmed health-risk assessment.',
        style: TextStyle(
          color: textSecondary,
          fontSize: 10,
          height: 1.5,
        ),
      ),
    ],
  );
}

Widget _incidentStatCard(
  String label,
  int count,
  Color color,
  IconData icon,
) {
  return _panel(
    child: Row(
      children: [
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: color.withOpacity(.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: color, size: 21),
        ),
        const SizedBox(width: 13),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: const TextStyle(
                  color: textSecondary,
                  fontSize: 9,
                  fontWeight: FontWeight.w800,
                  letterSpacing: .5,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                '$count',
                style: const TextStyle(
                  color: textPrimary,
                  fontSize: 23,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

Widget _incidentFilterChip(String value, String label) {
  final selected = _incidentFilter == value;

  return ChoiceChip(
    label: Text(label),
    selected: selected,
    onSelected: (_) {
      setState(() {
        _incidentFilter = value;
      });
    },
    selectedColor: accentColor.withOpacity(.18),
    backgroundColor: panelRaised,
    labelStyle: TextStyle(
      color: selected ? accentColor : textSecondary,
      fontSize: 10,
      fontWeight: FontWeight.w700,
    ),
    side: BorderSide(
      color: selected ? accentColor : borderColor,
    ),
  );
}

Widget _incidentListItem(Map<String, dynamic> incident) {
  final id = (incident['id'] as num?)?.toInt() ?? 0;
  final title = incident['title']?.toString() ?? 'Monitoring incident';
  final classification =
      incident['classification']?.toString() ?? 'unknown';
  final severity = incident['severity']?.toString() ?? 'medium';
  final status = incident['status']?.toString() ?? 'open';
  final count =
      (incident['occurrence_count'] as num?)?.toInt() ?? 1;

  final color = severity == 'high'
      ? dangerColor
      : warningColor;

  final statusColor = status == 'resolved'
      ? goodColor
      : status == 'acknowledged'
          ? warningColor
          : dangerColor;

  final lastSeen = DateTime.tryParse(
    incident['last_seen']?.toString() ?? '',
  )?.toLocal();

  return Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _showIncidentDetails(incident),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: panelRaised,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderColor),
        ),
        child: Row(
          children: [
            Container(
              width: 4,
              height: 55,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(5),
              ),
            ),

            const SizedBox(width: 13),

            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'INC-$id  •  ${_prettyLabel(classification)}',
                    style: const TextStyle(
                      color: textSecondary,
                      fontSize: 9,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Device: ${incident['device_id'] ?? defaultDeviceId}'
                    '  •  Occurrences: $count',
                    style: const TextStyle(
                      color: textSecondary,
                      fontSize: 9,
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(width: 8),

            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  severity.toUpperCase(),
                  style: TextStyle(
                    color: color,
                    fontSize: 9,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  status.toUpperCase(),
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 8,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  _formatDateTime(lastSeen),
                  style: const TextStyle(
                    color: textSecondary,
                    fontSize: 8,
                  ),
                ),
              ],
            ),

            const SizedBox(width: 6),
            const Icon(
              Icons.chevron_right,
              color: textSecondary,
              size: 18,
            ),
          ],
        ),
      ),
    ),
  );
}

void _showIncidentDetails(Map<String, dynamic> incident) {
  final id = (incident['id'] as num?)?.toInt() ?? 0;
  final status = incident['status']?.toString() ?? 'open';

  final recommendations =
      incident['recommendations'] is List
          ? incident['recommendations'] as List
          : [];

  showDialog<void>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        backgroundColor: panelBackground,
        title: Text(
          incident['title']?.toString() ?? 'Incident details',
          style: const TextStyle(
            color: textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'INCIDENT #$id',
                  style: const TextStyle(
                    color: accentColor,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                  ),
                ),

                const SizedBox(height: 15),

                _simpleInfoRow(
                  'Classification',
                  _prettyLabel(
                    incident['classification']?.toString() ?? '',
                  ),
                ),

                _simpleInfoRow(
                  'Severity',
                  _prettyLabel(
                    incident['severity']?.toString() ?? '',
                  ),
                ),

                _simpleInfoRow(
                  'Status',
                  _prettyLabel(status),
                ),

                _simpleInfoRow(
                  'Device',
                  incident['device_id']?.toString() ?? 'Unknown',
                ),

                _simpleInfoRow(
                  'Occurrences',
                  '${incident['occurrence_count'] ?? 1}',
                ),

                const Divider(color: borderColor, height: 25),

                const Text(
                  'DIAGNOSTIC',
                  style: TextStyle(
                    color: cyanColor,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    letterSpacing: .7,
                  ),
                ),

                const SizedBox(height: 8),

                Text(
                  incident['diagnostic']?.toString() ??
                      'No diagnostic information available.',
                  style: const TextStyle(
                    color: textPrimary,
                    fontSize: 12,
                    height: 1.6,
                  ),
                ),

                const SizedBox(height: 20),

                const Text(
                  'RECOMMENDED ACTIONS',
                  style: TextStyle(
                    color: cyanColor,
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    letterSpacing: .7,
                  ),
                ),

                const SizedBox(height: 8),

                if (recommendations.isEmpty)
                  const Text(
                    'No recommendations available.',
                    style: TextStyle(
                      color: textSecondary,
                      fontSize: 11,
                    ),
                  )
                else
                  ...recommendations.map(
                    (recommendation) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.check_circle_outline,
                            color: accentColor,
                            size: 15,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(
                              recommendation.toString(),
                              style: const TextStyle(
                                color: textPrimary,
                                fontSize: 11,
                                height: 1.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                const SizedBox(height: 12),

                const Text(
                  'These are automated monitoring suggestions. '
                  'Verify measurements independently before '
                  'making operational decisions.',
                  style: TextStyle(
                    color: textSecondary,
                    fontSize: 10,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ),

        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('CLOSE'),
          ),

          if (status == 'open')
            OutlinedButton(
              onPressed: _incidentUpdating
                  ? null
                  : () {
                      Navigator.pop(dialogContext);
                      _updateIncidentStatus(id, 'acknowledged');
                    },
              child: const Text('ACKNOWLEDGE'),
            ),

          if (status != 'resolved')
            FilledButton(
              onPressed: _incidentUpdating
                  ? null
                  : () {
                      Navigator.pop(dialogContext);
                      _updateIncidentStatus(id, 'resolved');
                    },
              style: FilledButton.styleFrom(
                backgroundColor: goodColor,
                foregroundColor: pageBackground,
              ),
              child: const Text('RESOLVE'),
            ),

          if (status == 'resolved')
            OutlinedButton(
              onPressed: _incidentUpdating
                  ? null
                  : () {
                      Navigator.pop(dialogContext);
                      _updateIncidentStatus(id, 'open');
                    },
              child: const Text('REOPEN'),
            ),
        ],
      );
    },
  );
}

  Widget _buildDevicesPage() {
    final latest = _latestReading;
    final online = _apiOnline;
    final fresh = _hasFreshReading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _pageHeading('Device management', 'Connectivity and incoming data for your HYDROSYNC node.'),
        const SizedBox(height: 20),
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(width: 46, height: 46, decoration: BoxDecoration(color: accentColor.withOpacity(.12), borderRadius: BorderRadius.circular(12)), child: const Icon(Icons.sensors_rounded, color: accentColor, size: 24)),
                  const SizedBox(width: 13),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(defaultDeviceId, style: TextStyle(color: textPrimary, fontSize: 15, fontWeight: FontWeight.w800)),
                        SizedBox(height: 4),
                        Text('HYDROSYNC monitoring node', style: TextStyle(color: textSecondary, fontSize: 10)),
                      ],
                    ),
                  ),
                  _smallStatusBadge(online ? 'API ONLINE' : 'API OFFLINE', online ? goodColor : dangerColor),
                ],
              ),
              const Divider(color: borderColor, height: 27),
              _simpleInfoRow('Backend endpoint', apiBaseUrl),
              _simpleInfoRow('Latest reading', latest == null ? 'None received' : '#${latest.id}'),
              _simpleInfoRow('Data freshness', _dataFreshness),
              _simpleInfoRow('Reading source', latest?.source ?? 'Unknown'),
              _simpleInfoRow('Last timestamp', _formatDateTime(latest?.timestamp)),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: (fresh ? goodColor : warningColor).withOpacity(.08), borderRadius: BorderRadius.circular(9)),
                child: Row(
                  children: [
                    Icon(fresh ? Icons.check_circle_outline : Icons.info_outline, color: fresh ? goodColor : warningColor, size: 18),
                    const SizedBox(width: 9),
                    Expanded(child: Text(fresh ? 'New readings are arriving recently.' : 'The API is reachable, but the latest sensor reading is older than 30 seconds. Check that the simulator or physical device is running.', style: const TextStyle(color: textPrimary, fontSize: 10, height: 1.45))),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Connection checklist', style: TextStyle(color: textPrimary, fontSize: 14, fontWeight: FontWeight.w800)),
              const SizedBox(height: 13),
              _checklistRow('FastAPI service responds', online),
              _checklistRow('Readings endpoint returns data', _readings.isNotEmpty),
              _checklistRow('Latest reading is recent', fresh),
              _checklistRow('ML models are loaded', _modelStatus['available'] == true),
            ],
          ),
        ),
      ],
    );
  }

  Widget _smallStatusBadge(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(color: color.withOpacity(.09), borderRadius: BorderRadius.circular(20), border: Border.all(color: color.withOpacity(.25))),
      child: Text(label, style: TextStyle(color: color, fontSize: 8, fontWeight: FontWeight.w900, letterSpacing: .5)),
    );
  }

  Widget _checklistRow(String label, bool complete) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Icon(complete ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded, color: complete ? goodColor : warningColor, size: 17),
          const SizedBox(width: 10),
          Expanded(child: Text(label, style: const TextStyle(color: textPrimary, fontSize: 11))),
          Text(complete ? 'READY' : 'CHECK', style: TextStyle(color: complete ? goodColor : warningColor, fontSize: 8, fontWeight: FontWeight.w800, letterSpacing: .7)),
        ],
      ),
    );
  }

  Widget _simpleInfoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Text(label, style: const TextStyle(color: textSecondary, fontSize: 10))),
          const SizedBox(width: 12),
          Flexible(child: Text(value, textAlign: TextAlign.right, style: const TextStyle(color: textPrimary, fontSize: 10, fontWeight: FontWeight.w700))),
        ],
      ),
    );
  }

  String _prettyLabel(String value) {
    if (value.isEmpty) return 'Unavailable';
    return value.split('_').map((word) => word.isEmpty ? word : '${word[0].toUpperCase()}${word.substring(1)}').join(' ');
  }

  String _formatClock(DateTime? dateTime) {
    if (dateTime == null) return '—';
    final hour = dateTime.hour.toString().padLeft(2, '0');
    final minute = dateTime.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  String _formatDateTime(DateTime? dateTime) {
    if (dateTime == null) return '—';
    final month = dateTime.month.toString().padLeft(2, '0');
    final day = dateTime.day.toString().padLeft(2, '0');
    return '$month/$day ${_formatClock(dateTime)}';
  }
}

class _MetricInfo {
  const _MetricInfo(this.label, this.value, this.unit, this.icon, this.color, this.subtitle);
  final String label;
  final String value;
  final String unit;
  final IconData icon;
  final Color color;
  final String subtitle;
}

class _PerformanceMetric {
  const _PerformanceMetric(this.label, this.value, this.subtitle);
  final String label;
  final String value;
  final String subtitle;
}
