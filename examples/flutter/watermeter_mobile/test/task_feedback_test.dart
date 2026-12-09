import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watermeter_mobile/controller.dart';
import 'package:watermeter_mobile/main.dart';
import 'package:watermeter_mobile/session.dart';
import 'package:watermeter_mobile/task_feedback.dart';

void main() {
  final now = DateTime.utc(2026, 12, 9, 10);
  Map<String, dynamic> snapshot(int seconds) => {
    'phase': 'processing', 'reason_code': 'none', 'elapsed_seconds': seconds,
    'observed_at': now.toIso8601String(),
  };
  test('60 seconds uses original server age, survives reload, and becomes unknown when stale', () {
    final saved = snapshot(59);
    final received = now.toIso8601String();
    final created = now.subtract(const Duration(seconds: 59)).toIso8601String();
    expect(TaskFeedbackView.read(saved, received, created, now: now).reason, 'processing');
    expect(TaskFeedbackView.read(saved, received, created, now: now.add(const Duration(seconds: 1))).reason, 'processing_delayed');
    final session = MeterSession(taskId: 'existing', feedback: saved, feedbackReceivedAt: received, createdAt: created);
    final restored = MeterSession.fromJson(session.toJson());
    expect(TaskFeedbackView.read(restored.feedback, restored.feedbackReceivedAt, restored.createdAt,
      now: now.add(const Duration(seconds: 2))).elapsed, 61);
    expect(TaskFeedbackView.read(saved, received, created, now: now.add(const Duration(seconds: 46))).reason, 'unknown');
  });
  test('private or malformed values never become display strings or persisted feedback', () {
    final value = safeTaskFeedback({'phase': 'private-path', 'reason_code': 'Bearer secret',
      'elapsed_seconds': -100, 'headers': 'secret', 'ram_free_mib': 123});
    expect(value!.keys, unorderedEquals(['phase', 'reason_code', 'elapsed_seconds', 'observed_at']));
    expect(value['reason_code'], 'unknown');
    expect(value['elapsed_seconds'], 0);
    expect(safeTaskFeedback('raw exception'), isNull);
  });
  testWidgets('pending resource wait and one-minute message display without any API call', (tester) async {
    final c = MeterController(MemorySessionStore(), apiFactory: (_) => throw StateError('No API request expected'));
    final clock = DateTime.now().toUtc();
    c.session = MeterSession(taskId: 'original-task', phase: 'running', feedback: {
      'phase': 'queued', 'reason_code': 'resource_wait', 'elapsed_seconds': 61,
      'observed_at': clock.toIso8601String(),
    }, feedbackReceivedAt: clock.toIso8601String());
    await tester.pumpWidget(WaterMeterApp(controller: c, autoConnectDemo: false, lostPhotoLoader: () async => null));
    await tester.pump();
    await tester.scrollUntilVisible(find.byKey(const Key('task-delay')), 300, maxScrolls: 15,
      scrollable: find.byType(Scrollable).first);
    expect(find.byKey(const Key('task-delay')), findsOneWidget);
    expect(find.text('Server resources are not ready yet. Your task is saved and waiting.'), findsOneWidget);
    expect(find.text('Queued'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });
}
