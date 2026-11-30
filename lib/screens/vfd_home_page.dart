import 'dart:async';

import 'package:flutter/material.dart';

import '../models/fault_history_entry.dart';
import '../models/vfd_status.dart';
import '../services/esp32_service.dart';

import 'control_screen.dart';
import 'dashboard_screen.dart';
import 'fault_page.dart';
import 'faults_screen.dart';
import 'settings_screen.dart';

class VfdHomePage extends StatefulWidget {
  const VfdHomePage({super.key});

  @override
  State<VfdHomePage> createState() => _VfdHomePageState();
}

class _VfdHomePageState extends State<VfdHomePage>
    with WidgetsBindingObserver {

  // ESP32 access point address
  static const String controllerAddress = 'http://192.168.4.1';

  // False = ESP32 Wi-Fi communication
  // True = standalone application simulation
  static const bool demoMode = false;

  late final Esp32Service _service;

  VfdStatus _status = VfdStatus.initial();

  final List<FaultHistoryEntry> _faultHistory = [];

  Timer? _pollTimer;

  int _selectedIndex = 0;

  bool _busy = false;
  bool _foreground = true;
  bool _polling = false;
  bool _editingSpeed = false;

  double _requestedRpm = 0;

  // Initialize application and ESP32 service
  @override
  void initState() {
    super.initState();

    _service = Esp32Service(
      baseUrl: controllerAddress,
      demoMode: demoMode,
    );

    _service.addListener(_sessionChanged);

    WidgetsBinding.instance.addObserver(this);

    _startPolling();
  }

  // Request ESP32 status every second
  void _startPolling() {
    _pollTimer?.cancel();

    _refreshStatus();

    _pollTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _refreshStatus(),
    );
  }

  // Invalidate access when the app enters the background
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      _startPolling();
    } else if (_foreground) {
      _foreground = false;

      _pollTimer?.cancel();

      _service.invalidateAccess();
    }
  }

  // Clean up resources when the application closes
  @override
  void dispose() {
    _pollTimer?.cancel();

    WidgetsBinding.instance.removeObserver(this);

    _service.removeListener(_sessionChanged);
    _service.dispose();

    super.dispose();
  }

  // Update all screens when ESP32 status changes
  void _sessionChanged() {
    if (!mounted) return;

    final next = _service.latestStatus;

    setState(() {
      // Clear measurements when access is lost
      if (next == null || !next.connected) {
        _status = VfdStatus.initial();

        _faultHistory.clear();

        _requestedRpm = 0;
        _editingSpeed = false;

        return;
      }

      // Record newly detected faults
      if (next.faultActive &&
          (!_status.faultActive ||
              next.faultCode != _status.faultCode)) {

        _faultHistory.insert(
          0,
          FaultHistoryEntry(
            code: next.faultCode,
            description: next.faultDescription,
            time: DateTime.now(),
            commandedRpm: next.commandedRpm,
            actualRpm: next.actualRpm,
          ),
        );

        // Keep the latest 20 fault entries
        if (_faultHistory.length > 20) {
          _faultHistory.removeLast();
        }
      }

      _status = next;

      // Avoid overwriting the speed slider during adjustment
      if (!_editingSpeed) {
        _requestedRpm = next.commandedRpm;
      }
    });
  }

  // Prevent overlapping status requests
  Future<void> _refreshStatus() async {
    if (!_foreground || _polling || !mounted) {
      return;
    }

    _polling = true;

    try {
      await _service.getStatus();
    } finally {
      _polling = false;
    }
  }

  // Execute authorized motor commands
  Future<void> _runCommand(
    Future<void> Function() command, {
    bool propagateError = false,
    bool simulationOnly = false,
  }) async {

    final allowed = simulationOnly
        ? _service.canUseDemoControls
        : _service.canUseMotorControls;

    if (_busy || !_foreground || !allowed) {
      if (propagateError) {
        throw StateError('Controls unavailable');
      }

      return;
    }

    setState(() => _busy = true);

    try {
      await command();

      // Request updated status after the command
      await _refreshStatus();

    } catch (e) {
      if (propagateError) rethrow;

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  // Submit commanded speed
  Future<void> _setSpeed(double rpm) async {
    if (!mounted) return;

    setState(() => _editingSpeed = false);

    await _runCommand(
      () => _service.setSpeed(rpm),
    );
  }

  // START command
  Future<void> _start() =>
      _runCommand(_service.requestStart);

  // STOP command
  Future<void> _stop() =>
      _runCommand(_service.requestStop);

  // Forward/Reverse command
  Future<void> _setDirection(String direction) =>
      _runCommand(
        () => _service.setDirection(direction),
      );

  // Operating mode remains simulation-only
  Future<void> _setOperatingMode(String mode) =>
      _runCommand(
        () => _service.setOperatingMode(mode),
        simulationOnly: true,
      );

  // Fault reset remains simulation-only
  Future<void> _resetFault() =>
      _runCommand(
        _service.resetFault,
        propagateError: true,
        simulationOnly: true,
      );

  // Open fault information when authorized
  void _openFaultDetails() {
    if (!_service.hasMeasurements || !_status.faultActive) {
      return;
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => FaultPage(
          service: _service,
          onReset: _resetFault,
        ),
      ),
    );
  }

  // Build application interface
  @override
  Widget build(BuildContext context) {

    // Enable controls during an authorized session
    final controlsEnabled =
        _foreground &&
        _service.canUseMotorControls &&
        !_busy;

    final screens = [

      // Dashboard
      DashboardScreen(
        service: _service,
        onFaultPressed: _openFaultDetails,
      ),

      // Motor Control
      ControlScreen(
        service: _service,
        requestedRpm: _requestedRpm,
        controlsEnabled: controlsEnabled,

        onSpeedChanged: (value) {
          if (!controlsEnabled ||
              !_service.canUseMotorControls) {
            return;
          }

          setState(() {
            _editingSpeed = true;
            _requestedRpm = value;
          });
        },

        onSpeedSubmitted: _setSpeed,
        onDirectionChanged: _setDirection,
        onModeChanged: _setOperatingMode,
        onStart: _start,
        onStop: _stop,
      ),

      // Faults
      FaultsScreen(
        service: _service,
        history: _faultHistory,
        onActiveFaultPressed: _openFaultDetails,
      ),

      // Settings
      SettingsScreen(
        service: _service,
        controllerAddress: controllerAddress,
        demoMode: demoMode,
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('VFD Controller'),
      ),

      body: IndexedStack(
        index: _selectedIndex,
        children: screens,
      ),

      // Bottom navigation bar
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,

        onDestinationSelected: (index) {
          setState(() => _selectedIndex = index);
        },

        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard),
            label: 'Dashboard',
          ),

          NavigationDestination(
            icon: Icon(Icons.tune_outlined),
            selectedIcon: Icon(Icons.tune),
            label: 'Control',
          ),

          NavigationDestination(
            icon: Icon(Icons.warning_amber_outlined),
            selectedIcon: Icon(Icons.warning),
            label: 'Faults',
          ),

          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}