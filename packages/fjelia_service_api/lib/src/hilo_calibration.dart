import 'dart:async';

/// The optional calibration capability, separate from ordinary device syncing.
abstract interface class HiloCalibrationService {
  bool get calibrationAvailable;
  HiloCalibrationState get calibrationState;
  Stream<HiloCalibrationState> get calibrationStates;
  Future<void> startCalibration();

  /// The same paired recording of pod and cuff, kept on the phone for
  /// research: nothing is sent to the manufacturer and the device's
  /// calibration stays as it is.
  Future<void> startResearchMeasurement();

  /// The pod's recording alone, kept on the phone like a research
  /// measurement, while any cuff measures: Hilo's, an Omron or one typed in.
  /// The reading is paired with the recording by its time. No Hilo cuff is
  /// needed.
  Future<void> startPodRecording();
  Future<void> cancelCalibration();

  /// While [on], the cuff is kept connected between measurements and asked
  /// for its state about once a minute, so it does not switch itself off
  /// (it does after some minutes without a connection): a day of hourly
  /// measurements finds it. Off releases it.
  Future<void> keepCuffAwake(bool on);
}

enum HiloCalibrationPhase {
  idle,
  preparing,
  qualityRecording,
  qualityChecking,
  countdown,
  measuring,
  uploading,
  complete,
  attention,
  failed,
  cancelled,
}

enum HiloCalibrationProblem {
  unavailable,
  busy,
  accountRequired,
  pairingRequired,
  bluetoothOff,
  disconnected,
  timeout,
  movement,
  signalQuality,
  invalidCuffData,
  deviceError,
  network,
  serverRejected,
}

class HiloCalibrationState {
  const HiloCalibrationState({
    this.phase = HiloCalibrationPhase.idle,
    this.round = 0,
    this.secondsRemaining = 0,
    this.coachingCode,
    this.problem,
    this.systolic,
    this.diastolic,
    this.heartRate,
    this.research = false,
  });
  final HiloCalibrationPhase phase;
  final int round;
  final int secondsRemaining;
  final int? coachingCode;
  final HiloCalibrationProblem? problem;
  final int? systolic;
  final int? diastolic;
  final int? heartRate;

  /// A research measurement rather than a calibration.
  final bool research;
  bool get running => switch (phase) {
    HiloCalibrationPhase.preparing ||
    HiloCalibrationPhase.qualityRecording ||
    HiloCalibrationPhase.qualityChecking ||
    HiloCalibrationPhase.countdown ||
    HiloCalibrationPhase.measuring ||
    HiloCalibrationPhase.uploading => true,
    _ => false,
  };
}

class HiloCalibrationException implements Exception {
  const HiloCalibrationException(this.problem, {this.coachingCode});
  final HiloCalibrationProblem problem;
  final int? coachingCode;
  @override
  String toString() => 'Hilo calibration: ${problem.name}';
}

/// Public/stub builds expose the page without pretending to calibrate a device.
class UnavailableHiloCalibrationService implements HiloCalibrationService {
  const UnavailableHiloCalibrationService();
  @override
  bool get calibrationAvailable => false;
  @override
  HiloCalibrationState get calibrationState => const HiloCalibrationState(
    phase: HiloCalibrationPhase.failed,
    problem: HiloCalibrationProblem.unavailable,
  );
  @override
  Stream<HiloCalibrationState> get calibrationStates => const Stream.empty();
  @override
  Future<void> startCalibration() async {}
  @override
  Future<void> startResearchMeasurement() async {}
  @override
  Future<void> startPodRecording() async {}
  @override
  Future<void> cancelCalibration() async {}
  @override
  Future<void> keepCuffAwake(bool on) async {}
}
