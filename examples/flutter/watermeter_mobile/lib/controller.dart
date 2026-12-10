import 'dart:async';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'api.dart';
import 'recognition_result.dart';
import 'session.dart';
import 'task_feedback.dart';

typedef ApiFactory = MeterApi Function(String key);

class MeterController extends ChangeNotifier {
  final SessionStore store;
  final ApiFactory apiFactory;
  final Duration pollInterval, pollTimeout;
  MeterSession session = MeterSession();
  List<MeterSession> history = [];
  Map<String, dynamic> quota = {};
  MeterApi? _api;
  Uint8List? image;
  String? imageDigest;
  String message = '';
  String waitHint = '';
  DateTime? lastCheckedAt;
  int querySeconds = 0;
  bool busy = false, connected = false, _paused = false, _disposed = false;
  bool foreground = true, _manualPaused = false;
  bool demoConnected = false;
  Future<void> Function(MeterSession)? onCompleted;
  MeterController(this.store, {ApiFactory? apiFactory, this.pollInterval = const Duration(seconds: 2),
    this.pollTimeout = const Duration(seconds: 120)}) : apiFactory = apiFactory ?? ((key) => MeterApi(key));
  bool get pending => session.taskId != null;
  TaskFeedbackView get feedback => TaskFeedbackView.read(session.feedback, session.feedbackReceivedAt, session.createdAt);
  String get feedbackPhase => !pending ? session.phase :
      {'starting', 'preparing'}.contains(feedback.phase) ? 'feedback_preparing_phase' :
      {'processing', 'saving'}.contains(feedback.phase) ? 'feedback_processing_phase' :
      {'queued', 'submitted'}.contains(feedback.phase) ? 'queued' : 'pending';
  bool get canResume => connected && pending && session.keyMode == (demoConnected ? 'demo' : 'personal') && !session.uncertain;
  bool get canPick => !busy && !pending && !session.uncertain;
  bool get canRetry => session.terminal && session.aiReading == null && !session.demo && !pending && !session.uncertain;
  bool get canSubmit => connected && canPick && !session.demo && image != null &&
      (session.phase == 'idle' || imageDigest != session.digest || canRetry);
  void changed() { if (!_disposed) notifyListeners(); }
  Future<void> initialize() async {
    session = await store.load(); history = await store.history();
    if (session.digest != null) { image = await store.loadImage(session.digest!); imageDigest = session.digest; }
    changed();
  }
  Future<void> _save() async { await store.save(session); history = await store.history(); }
  void _fail(Object error) { message = error is ApiFailure ? error.kind : 'storage'; }

  Future<void> connect(String key, {bool demo = false}) async {
    if (busy) return;
    busy = true; connected = false; message = ''; changed();
    MeterApi? candidate;
    try {
      candidate = apiFactory(key);
      final value = await candidate.quota();
      _api?.close(); _api = candidate; candidate = null;
      connected = true; quota = value; demoConnected = demo;
      if (pending && !canResume) message = 'key_mismatch';
    } catch (error) { _fail(error); }
    finally { candidate?.close(); busy = false; changed(); }
  }

  Future<void> selectImage(Uint8List bytes) async {
    if (!canPick) throw const ApiFailure('busy');
    imageExtension(bytes);
    final digest = sha256.convert(bytes).toString();
    await store.saveImage(digest, bytes);
    image = bytes; imageDigest = digest; message = '';
    if (session.digest != digest || session.demo) { session = MeterSession(digest: digest); await _save(); }
    else { message = session.phase == 'idle' ? '' : canRetry ? 'retry_available' : 'duplicate'; }
    changed();
  }

  Future<void> demo() async {
    if (!canPick) return;
    image = null; imageDigest = null; message = '';
    session = MeterSession(phase: 'done', demo: true, aiReading: '00123.45', source: 'demo');
    await _save(); changed();
  }

  Future<void> recognize() async {
    if (!canSubmit) return;
    busy = true; _paused = false; _manualPaused = false; message = ''; changed();
    session = MeterSession(phase: 'submitting', digest: imageDigest, keyMode: demoConnected ? 'demo' : 'personal');
    try {
      // Persist the uncertain upload marker before sending any image bytes.
      await _save(); changed();
      try {
        session.taskId = await _api!.submit(image!);
      } on ApiFailure catch (error) {
        final rejected = [400, 401, 403, 409, 413, 415, 422, 429].contains(error.status);
        session.phase = rejected ? 'failed' : 'uncertain'; session.uncertain = !rejected;
        if (error.status == 401) connected = false;
        await _save(); rethrow;
      }
      session.phase = 'queued'; await _save(); changed();
      await _poll();
    } catch (error) { _fail(error); }
    finally { busy = false; changed(); }
  }

  Future<void> resume() async {
    if (busy || !canResume) return;
    busy = true; _paused = false; _manualPaused = false; message = ''; changed();
    try { await _poll(); }
    catch (error) { _fail(error); }
    finally { busy = false; changed(); }
  }

  void pause() { _paused = true; _manualPaused = true; }

  void setForeground(bool value) {
    foreground = value;
    if (value && canResume && !busy && !_manualPaused) unawaited(resume());
  }

  Future<void> _poll() async {
    final started = DateTime.now();
    final deadline = started.add(pollTimeout);
    waitHint = ''; lastCheckedAt = null; querySeconds = 0;
    while (!_paused && !_disposed && DateTime.now().isBefore(deadline)) {
      Map<String, dynamic> result;
      try { result = await _api!.task(session.taskId!); }
      on ApiFailure catch (error) {
        if (error.status == 429) {
          final remaining = deadline.difference(DateTime.now());
          if (remaining.isNegative) break;
          await Future<void>.delayed(error.retryAfter < remaining ? error.retryAfter : remaining);
          continue;
        }
        if (error.status == 401) connected = false;
        session.feedback = null; session.feedbackReceivedAt = null;
        session.phase = 'pending'; await _save(); rethrow;
      }
      lastCheckedAt = DateTime.now();
      session.feedback = safeTaskFeedback(result['feedback']);
      session.feedbackReceivedAt = lastCheckedAt!.toUtc().toIso8601String();
      querySeconds = lastCheckedAt!.difference(started).inSeconds;
      final phase = result['status']?.toString();
      if (['done', 'failed', 'canceled'].contains(phase)) {
        waitHint = ''; message = '';
        session.phase = phase == 'done' ? 'done' : 'failed';
        session.completedTaskId = session.taskId; session.taskId = null;
        session.completedAt = DateTime.now().toUtc().toIso8601String();
        session.result = RecognitionResult.fromTask(result);
        if (session.result == null) {
          session.aiReading = phase == 'done' ? acceptedReading(result) : null;
          session.reasons = qualityReasons(result);
          if (phase != 'done' && session.reasons.isEmpty) session.reasons = ['task_failed'];
          if (session.aiReading == null) message = 'recognition_help';
        }
        session.source = result['result_source'] is String ? result['result_source'] as String : null;
        await _save(); changed();
        try { quota = await _api!.quota(); }
        on ApiFailure { message = 'quota_refresh'; }
        if (!foreground && onCompleted != null) {
          try { await onCompleted!(session.copy()); } catch (_) { /* Notification failures never invalidate readings. */ }
        }
        return;
      }
      session.phase = ['queued', 'running', 'waiting_ai'].contains(phase) ? phase! : 'pending';
      waitHint = phase == 'waiting_ai'
          ? (result['ai_online'] == false ? 'ai_offline' : 'ai_wait')
          : phase == 'queued' ? 'queue_wait' : phase == 'running' ? '' : 'status_wait';
      await _save(); changed();
      await Future<void>.delayed(pollInterval);
    }
    message = _paused ? 'query_paused' : 'query_timeout';
    session.phase = 'pending'; await _save(); changed();
  }

  Future<void> confirm(String value) async {
    if (busy || !['done', 'failed'].contains(session.phase) || !validReading(value.trim())) {
      throw const ApiFailure('reading');
    }
    session.confirmedReading = value.trim(); await _save(); changed();
  }

  Future<void> resetAfterHistoryCheck({required bool historyChecked}) async {
    if (busy || !historyChecked) throw const ApiFailure('history_check');
    session = MeterSession(); message = ''; await _save(); changed();
  }

  @override
  void dispose() { _disposed = true; _paused = true; _api?.close(); super.dispose(); }
}
