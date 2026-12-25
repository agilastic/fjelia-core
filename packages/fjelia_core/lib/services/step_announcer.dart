/// When a recording that follows a planned workout has something to say.
library;

import '../models/indoor_recording.dart';

/// A step to read aloud; null: the last one is done. [soon]: it comes in
/// [stepNoticeSeconds], else it begins now.
typedef StepAnnouncement = ({IndoorStep? step, bool soon});

/// How long before its start the next step is told.
const stepNoticeSeconds = 10;

class StepAnnouncer {
  String? _id;
  int _index = -1;

  /// The step whose end was already told ahead.
  int _noticed = -1;

  /// What changed since the last call: a step that began, or one about to. A
  /// recording first seen on its way (restored) tells nothing it already
  /// passed.
  StepAnnouncement? observe(IndoorCapture capture) {
    if (capture.steps.isEmpty) return null;
    final index = capture.stepIndex;
    if (capture.id != _id) {
      _id = capture.id;
      _noticed = -1;
      _index = index;
      return index == 0 && capture.elapsedMs < 5000
          ? (step: capture.steps.first, soon: false)
          : null;
    }
    if (index != _index) {
      _index = index;
      return (step: capture.currentStep, soon: false);
    }
    final step = capture.currentStep, left = capture.remainingSeconds;
    // After a short step the next one would be told twice in a row.
    if (left == null ||
        left > stepNoticeSeconds ||
        step!.seconds! < 3 * stepNoticeSeconds ||
        _noticed == index ||
        index + 1 >= capture.steps.length) {
      return null;
    }
    _noticed = index;
    return (step: capture.steps[index + 1], soon: true);
  }
}
