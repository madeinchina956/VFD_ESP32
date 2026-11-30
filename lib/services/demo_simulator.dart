import 'dart:math';

import '../models/vfd_status.dart';

class DemoSimulator {
  final Random _random = Random();

  VfdStatus _status = _initial();

  static VfdStatus _initial() =>
      VfdStatus.initial().copyWith(
        connected: true,
        dcLinkVoltage: 48.0,
      );

  void reset() {
    _status = _initial();
  }

  void update(
    VfdStatus Function(VfdStatus) change,
  ) {
    _status = change(_status);
  }

  VfdStatus simulate() {
    final s = _status;

    final rpm = s.running
        ? max(
            0.0,
            s.actualRpm +
                (s.commandedRpm -
                        s.actualRpm) *
                    0.25 +
                _random.nextDouble() * 4 -
                2,
          )
        : (s.actualRpm * 0.5 < 1
            ? 0.0
            : s.actualRpm * 0.5);

    _status = s.copyWith(
      connected: true,
      actualRpm: rpm,
      motorCurrent: s.running
          ? 1.5 +
              _random.nextDouble() * 0.5
          : 0.0,
      estimatedTorque: s.running
          ? 1.0 +
              _random.nextDouble() * 0.3
          : 0.0,
      dcLinkVoltage:
          47.5 + _random.nextDouble(),
    );

    return _status;
  }
}