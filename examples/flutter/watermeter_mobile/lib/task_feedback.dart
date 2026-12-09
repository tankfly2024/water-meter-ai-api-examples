const feedbackPhases = {'submitted', 'queued', 'starting', 'preparing', 'processing', 'saving', 'done', 'failed', 'cancelled', 'unknown'};
const feedbackReasons = {'none', 'queue_wait', 'queue_busy', 'resource_wait', 'service_starting', 'service_unavailable', 'processing_delayed', 'image_unreadable', 'task_failed', 'unknown'};

Map<String, dynamic>? safeTaskFeedback(dynamic value) {
  if (value is! Map) return null;
  final seconds = value['elapsed_seconds'];
  final observed = value['observed_at'];
  return {
    'phase': feedbackPhases.contains(value['phase']) ? value['phase'] : 'unknown',
    'reason_code': feedbackReasons.contains(value['reason_code']) ? value['reason_code'] : 'unknown',
    'elapsed_seconds': seconds is num && seconds.isFinite ? seconds.toInt().clamp(0, 31536000) : 0,
    'observed_at': observed is String && observed.length < 80 && DateTime.tryParse(observed) != null ? observed : null,
  };
}

class TaskFeedbackView {
  final String phase, reason;
  final int elapsed;
  TaskFeedbackView(this.phase, this.reason, this.elapsed);
  factory TaskFeedbackView.read(Map<String, dynamic>? raw, String? receivedAt, String createdAt, {DateTime? now}) {
    final clock = (now ?? DateTime.now()).toUtc();
    final value = safeTaskFeedback(raw);
    final received = DateTime.tryParse(receivedAt ?? '')?.toUtc();
    final original = DateTime.tryParse(createdAt)?.toUtc() ?? clock;
    final extra = received == null ? 0 : clock.difference(received).inSeconds.clamp(0, 31536000);
    final elapsed = value == null ? clock.difference(original).inSeconds.clamp(0, 31536000)
        : ((value['elapsed_seconds'] as int) + extra).clamp(0, 31536000);
    final phase = value?['phase'] as String? ?? 'unknown';
    var reason = value?['reason_code'] as String? ?? 'unknown';
    final observed = DateTime.tryParse(value?['observed_at'] as String? ?? '')?.toUtc();
    final age = observed == null ? 999999 : clock.difference(observed).inSeconds;
    if (age > 45 || age < -5 || phase == 'unknown') reason = 'unknown';
    if (reason == 'none') {
      reason = {'starting', 'preparing'}.contains(phase) ? 'service_starting'
          : {'processing', 'saving'}.contains(phase) ? (elapsed >= 60 ? 'processing_delayed' : 'processing')
          : {'queued', 'submitted'}.contains(phase) ? 'queue_wait' : 'unknown';
    }
    return TaskFeedbackView(phase, reason, elapsed);
  }
}
