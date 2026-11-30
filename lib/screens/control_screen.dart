import 'package:flutter/material.dart';

import '../models/vfd_status.dart';
import '../services/esp32_service.dart';

import '../widgets/session_notice.dart';
import '../widgets/motor_controls.dart';
import '../widgets/speed_control.dart';

class ControlScreen extends StatelessWidget {
  final Esp32Service service;
  final double requestedRpm;
  final bool controlsEnabled;

  final ValueChanged<double> onSpeedChanged;
  final ValueChanged<double> onSpeedSubmitted;

  final ValueChanged<String> onDirectionChanged;
  final ValueChanged<String> onModeChanged;

  final VoidCallback onStart;
  final VoidCallback onStop;

  // Current VFD status
  VfdStatus get status =>
      service.latestStatus ?? VfdStatus.initial();

  // Enable controls only during an authorized session
  bool get _enabled =>
      controlsEnabled && service.canUseMotorControls;

  // Prevent setting changes during an active fault
  bool get _settingsEnabled =>
      _enabled && !status.faultActive;

  const ControlScreen({
    super.key,
    required this.service,
    required this.requestedRpm,
    required this.controlsEnabled,
    required this.onSpeedChanged,
    required this.onSpeedSubmitted,
    required this.onDirectionChanged,
    required this.onModeChanged,
    required this.onStart,
    required this.onStop,
  });

  // Rebuild the screen when the ESP32 service updates
  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(
        listenable: service,
        builder: (context, _) {
          if (!service.hasMeasurements) {
            return SessionNotice(
              service: service,
              title: 'Motor Control',
            );
          }

          return _buildAuthorized(context);
        },
      );

  // Motor control interface
  Widget _buildAuthorized(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Motor Control',
          style: Theme.of(context)
              .textTheme
              .headlineSmall
              ?.copyWith(fontWeight: FontWeight.bold),
        ),

        const SizedBox(height: 6),

        // Display current control mode
        Text(
          service.demoMode
              ? 'SIMULATION ONLY — local demo controls.'
              : 'ESP32 network demo — simulated motor operation.',
        ),

        const SizedBox(height: 16),

        // Commanded motor speed
        SpeedControl(
          rpm: requestedRpm,
          maximumRpm: 3600,
          enabled: _settingsEnabled,
          onChanged: onSpeedChanged,
          onChangeEnd: onSpeedSubmitted,
        ),

        const SizedBox(height: 16),

        _buildDirectionControl(),

        const SizedBox(height: 16),

        _buildModeControl(),

        const SizedBox(height: 16),

        // Motor Start and Stop controls
        MotorControls(
          running: status.running,
          enabled: _enabled,
          startAllowed: !status.faultActive,
          onStart: onStart,
          onStop: onStop,
        ),
      ],
    );
  }

  // Forward and reverse direction selector
  Widget _buildDirectionControl() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Direction',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 14),

            Row(
              children: [
                Expanded(
                  child: ChoiceChip(
                    label: const Text('Forward'),
                    selected: status.direction == 'forward',
                    onSelected: _settingsEnabled
                        ? (_) => onDirectionChanged('forward')
                        : null,
                  ),
                ),

                const SizedBox(width: 10),

                Expanded(
                  child: ChoiceChip(
                    label: const Text('Reverse'),
                    selected: status.direction == 'reverse',
                    onSelected: _settingsEnabled
                        ? (_) => onDirectionChanged('reverse')
                        : null,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // Operating mode selector
  Widget _buildModeControl() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Operating Mode',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 12),

            DropdownButtonFormField<String>(
              key: ValueKey(status.operatingMode),

              initialValue: const ['speed', 'manual']
                      .contains(status.operatingMode)
                  ? status.operatingMode
                  : null,

              decoration: const InputDecoration(
                border: OutlineInputBorder(),
              ),

              items: const [
                DropdownMenuItem(
                  value: 'speed',
                  child: Text('Speed Control'),
                ),

                DropdownMenuItem(
                  value: 'manual',
                  child: Text('Manual'),
                ),
              ],

              // Operating mode is simulation-only
              // until its HTTP endpoint is implemented
              onChanged: _settingsEnabled &&
                      service.canUseDemoControls
                  ? (value) {
                      if (value != null) {
                        onModeChanged(value);
                      }
                    }
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}