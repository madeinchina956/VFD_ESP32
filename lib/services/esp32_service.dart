import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/vfd_status.dart';
import 'demo_simulator.dart';
import 'esp32_api.dart';
import 'session_access.dart';

class Esp32Service extends ChangeNotifier {
  final String baseUrl;
  final bool demoMode;

  final Esp32Api _api;
  final DemoSessionAuthority _demoAuthority;

  final DemoSimulator _demo = DemoSimulator();
  final Object _demoIdentity = Object();

  static final _sharedDemo = DemoSessionAuthority();

  SessionAccess _access = SessionAccess.disconnected;

  VfdStatus? _latest;
  String? _token;
  String? _message;

  bool _working = false;
  bool _disposed = false;

  int _epoch = 0;

  Future<VfdStatus>? _poll;
  Timer? _freshness;

  Esp32Service({
    this.baseUrl = 'http://192.168.4.1',
    this.demoMode = true,
    http.Client? client,
    DemoSessionAuthority? demoAuthority,
  })  : _api = Esp32Api(
          baseUrl: baseUrl,
          client: client,
        ),
        _demoAuthority = demoAuthority ?? _sharedDemo;

  // Session information
  SessionAccess get access => _access;
  bool get working => _working;
  String? get message => _message;
  bool get demoRemote => _demoAuthority.remote;

  bool get _demoOwns =>
      _demoAuthority.stateFor(_demoIdentity) ==
      SessionAccess.authorized;

  // Only expose measurements during an authorized session.
  VfdStatus? get latestStatus =>
      _access == SessionAccess.authorized &&
              !_working &&
              !_disposed &&
              (!demoMode || _demoOwns)
          ? _latest
          : null;

  bool get hasMeasurements => latestStatus?.connected == true;

  // Simulation-only controls
  bool get canUseDemoControls => demoMode && hasMeasurements;

  // Authorized Start, Stop, speed and direction controls
  bool get canUseMotorControls =>
      hasMeasurements && _access == SessionAccess.authorized;

  VfdStatus _unavailable() =>
      VfdStatus.initial().copyWith(connected: false);

  // Reject outdated asynchronous responses.
  bool _current(int epoch) =>
      !_disposed && epoch == _epoch;

  void _publish() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  // Clear current session and measurement data.
  void _clear(SessionAccess state, [String? message]) {
    _freshness?.cancel();

    _latest = null;
    _token = null;
    _access = state;
    _message = message;

    if (demoMode) {
      _demo.reset();
    }

    _publish();
  }

  // Invalidate access when the app leaves the foreground.
  void invalidateAccess() {
    if (_disposed) return;

    _epoch++;
    _working = false;

    if (demoMode) {
      _demoAuthority.release(_demoIdentity);
    }

    _clear(SessionAccess.disconnected);
  }

  // Accept new measurements and restart the freshness timer.
  void _accept(VfdStatus status) {
    if (!status.connected) {
      throw StateError('Disconnected status');
    }

    _latest = status;
    _message = null;

    _freshness?.cancel();

    _freshness = Timer(
      const Duration(seconds: 4),
      () {
        _epoch++;

        if (demoMode) {
          _demoAuthority.release(_demoIdentity);
        }

        _clear(
          SessionAccess.disconnected,
          'Measurement refresh expired.',
        );
      },
    );

    _publish();
  }

  // Simulated LOCAL/REMOTE selector.
  void setDemoRemote(bool remote) {
    if (!demoMode || _disposed || _working) return;

    _epoch++;
    _demoAuthority.setRemote(remote);

    final state = _demoAuthority.stateFor(_demoIdentity);

    if (state != SessionAccess.authorized) {
      _clear(state);
    } else {
      _publish();
    }
  }

  // Shared helper for acquiring and releasing access.
  Future<void> _sessionAction(
    Future<void> Function(int) action,
    String errorMessage,
  ) async {
    final epoch = ++_epoch;

    _working = true;
    _latest = null;

    _freshness?.cancel();
    _publish();

    try {
      if (_current(epoch)) {
        await action(epoch);
      }
    } catch (_) {
      if (_current(epoch)) {
        _clear(SessionAccess.disconnected, errorMessage);
      }
    } finally {
      if (_current(epoch)) {
        _working = false;
        _publish();
      }
    }
  }

  // Request exclusive wireless access.
  Future<void> requestAccess() async {
    if (_disposed ||
        _working ||
        _access != SessionAccess.available) {
      return;
    }

    await _sessionAction(
      (epoch) async {
        if (demoMode) {
          _access = _demoAuthority.acquire(_demoIdentity);
        } else {
          try {
            final token = await _api.acquireSession();

            // Ignore responses from an outdated session.
            if (!_current(epoch)) return;

            _token = token;
            _access = SessionAccess.authorized;
          } on Esp32ApiException catch (e) {
            if (!_current(epoch)) return;

            if (e.access != null) {
              _clear(e.access!);
              return;
            }

            rethrow;
          }
        }

        _message = null;
      },
      'Could not establish session.',
    );
  }

  // Release exclusive wireless access.
  Future<void> releaseAccess() async {
    if (_disposed ||
        _working ||
        _access != SessionAccess.authorized) {
      return;
    }

    final token = _token;

    await _sessionAction(
      (epoch) async {
        _clear(SessionAccess.disconnected);

        if (demoMode) {
          _demoAuthority.release(_demoIdentity);
          _access = _demoAuthority.stateFor(_demoIdentity);
        } else if (token != null && _current(epoch)) {
          await _api.releaseSession(token);
        }
      },
      'Release unconfirmed; server lease must expire.',
    );
  }

  // Prevent overlapping status requests.
  Future<VfdStatus> getStatus() {
    if (_disposed || _working) {
      return Future.value(_unavailable());
    }

    return _poll ??= _readStatus(_epoch).whenComplete(
      () => _poll = null,
    );
  }

  // Read simulated or ESP32 network measurements.
  Future<VfdStatus> _readStatus(int epoch) async {
    try {
      // Standalone simulation mode
      if (demoMode) {
        final state = _demoAuthority.stateFor(_demoIdentity);

        if (state != SessionAccess.authorized ||
            !_demoAuthority.renew(_demoIdentity)) {
          _clear(_demoAuthority.stateFor(_demoIdentity));
          return _unavailable();
        }

        _access = state;
        _accept(_demo.simulate());

        return _latest ?? _unavailable();
      }

      // ESP32 network mode
      final token = _token;

      if (token == null ||
          _access != SessionAccess.authorized) {
        final state = await _api.getSessionState();

        // Prevent an old request from overwriting a new session.
        if (!_current(epoch)) return _unavailable();

        _clear(state);
        return _unavailable();
      }

      final body = await _api.getStatus(token);

      if (!_current(epoch)) return _unavailable();

      _accept(_validatedStatus(body));

      return _latest ?? _unavailable();
    } on Esp32ApiException catch (e) {
      if (_current(epoch)) {
        _clear(
          e.access ?? SessionAccess.disconnected,
          e.access == null
              ? 'Session or connection lost.'
              : 'Session no longer authorized.',
        );
      }

      return _unavailable();
    } catch (_) {
      if (_current(epoch)) {
        if (demoMode) {
          _demoAuthority.release(_demoIdentity);
        }

        _clear(
          SessionAccess.disconnected,
          'Session or connection lost.',
        );
      }

      return _unavailable();
    }
  }

  // Validate authorized simulated measurements from the ESP32.
  VfdStatus _validatedStatus(Map<String, dynamic> body) {
    if (body['simulated'] != true ||
        body['session_authorized'] != true ||
        body['running'] is! bool ||
        body['fault_active'] is! bool ||
        body['fault_code'] is! int ||
        body['fault_description'] is! String ||
        !['forward', 'reverse'].contains(body['direction']) ||
        !['speed', 'manual'].contains(body['mode'])) {
      throw const FormatException(
        'Invalid authorized snapshot',
      );
    }

    // Check that all numerical measurements are valid.
    for (final key in [
      'commanded_rpm',
      'actual_rpm',
      'motor_current',
      'dc_link_voltage',
      'estimated_torque',
    ]) {
      final value = body[key];

      if (value is! num || !value.isFinite) {
        throw FormatException('Invalid $key');
      }
    }

    return VfdStatus.fromJson(body);
  }

  // Send an authenticated HTTP command.
  Future<void> _sendCommand(String path) async {
    final token = _token;
    final epoch = _epoch;

    if (token == null || !canUseMotorControls) {
      throw StateError('Remote session not authorized.');
    }

    try {
      await _api.sendCommand(path, token);

      if (!_current(epoch) || _token != token) {
        throw StateError('Remote session changed.');
      }
    } on Esp32ApiException catch (e) {
      if (_current(epoch) &&
          _token == token &&
          e.access != null) {
        _epoch++;

        _clear(e.access!, 'Remote command denied.');
      }

      rethrow;
    }
  }

  // Update the standalone simulator.
  Future<void> _updateDemo(
    VfdStatus Function(VfdStatus) update,
  ) async {
    if (!canUseDemoControls) {
      throw StateError('Demo session not authorized.');
    }

    _demo.update(update);
  }

  // Select simulation or ESP32 HTTP communication.
  Future<void> _motorCommand(
    String path,
    VfdStatus Function(VfdStatus) demoUpdate,
  ) async {
    if (!canUseMotorControls) {
      throw StateError('Motor controls unavailable.');
    }

    if (demoMode) {
      await _updateDemo(demoUpdate);
    } else {
      await _sendCommand(path);
    }
  }

  // START command
  Future<void> requestStart() => _motorCommand(
        '/api/command/start',
        (s) {
          if (s.faultActive) {
            throw StateError(
              'Cannot start while a fault is active.',
            );
          }

          return s.copyWith(running: true);
        },
      );

  // STOP command
  Future<void> requestStop() => _motorCommand(
        '/api/command/stop',
        (s) => s.copyWith(
          running: false,
          actualRpm: 0,
        ),
      );

  // SPEED command
  Future<void> setSpeed(double rpm) {
    if (!rpm.isFinite || rpm < 0 || rpm > 3600) {
      throw ArgumentError('RPM must be between 0 and 3600.');
    }

    return _motorCommand(
      '/api/command/speed?rpm=${rpm.round()}',
      (s) => s.copyWith(commandedRpm: rpm),
    );
  }

  // DIRECTION command
  Future<void> setDirection(String direction) {
    if (!['forward', 'reverse'].contains(direction)) {
      throw ArgumentError(
        'Direction must be forward or reverse.',
      );
    }

    return _motorCommand(
      '/api/command/direction?value=$direction',
      (s) => s.copyWith(direction: direction),
    );
  }

  // Simulation-only operating mode.
  Future<void> setOperatingMode(String mode) => _updateDemo(
        (s) => s.copyWith(operatingMode: mode),
      );

  // Simulation-only fault reset.
  Future<void> resetFault() => _updateDemo(
        (s) => s.copyWith(
          faultActive: false,
          faultCode: 0,
          faultDescription: 'No fault',
        ),
      );

  // Clean up timers, sessions and HTTP resources.
  @override
  void dispose() {
    _disposed = true;
    _epoch++;

    _freshness?.cancel();

    if (demoMode) {
      _demoAuthority.release(_demoIdentity);
    }

    _token = null;
    _latest = null;

    _api.dispose();

    super.dispose();
  }
}