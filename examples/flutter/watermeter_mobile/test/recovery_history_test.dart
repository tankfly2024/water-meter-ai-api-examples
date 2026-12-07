import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watermeter_mobile/api.dart';
import 'package:watermeter_mobile/controller.dart';
import 'package:watermeter_mobile/main.dart';
import 'package:watermeter_mobile/mobile_tools.dart';
import 'package:watermeter_mobile/session.dart';

final photo = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');
final otherPhoto = Uint8List.fromList([...photo, 0]);
class FixtureService {
  int posts = 0, gets = 0;
  String status = 'done';
  bool unreadable = false, timeout = false;
  Future<http.Response> Function()? getOverride;
  MeterApi api(String key) => MeterApi(key, client: MockClient((request) async {
    if (request.url.path.endsWith('/quota')) return http.Response('{"quota":{"account_type":"free","daily_limit":20,"remaining":19}}', 200);
    if (request.method == 'POST') {
      posts++;
      if (timeout) throw TimeoutException('fixture');
      return http.Response('{"task_id":"history-$posts"}', 200);
    }
    gets++;
    if (getOverride != null) return getOverride!();
    return http.Response(jsonEncode({'status': status, 'final_reading': '00123.45',
      'result_summary': {'quality': {'status': unreadable ? 'unreadable' : 'accepted',
        'reasons': unreadable ? ['image_blur'] : []}}}), 200);
  }));
}
MeterController make(MemorySessionStore store, FixtureService service, {Duration timeout = const Duration(seconds: 2)}) =>
    MeterController(store, apiFactory: service.api, pollInterval: Duration.zero, pollTimeout: timeout);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('completed failure retries once only after an explicit new recognize action', () async {
    final store = MemorySessionStore(); final service = FixtureService()..status = 'failed'; final c = make(store, service);
    await c.connect('fixture'); await c.selectImage(photo); await c.recognize();
    expect(c.canSubmit, isTrue); expect(c.history.single.completedTaskId, 'history-1');
    final first = c.session.recordId; await c.selectImage(photo); expect(service.posts, 1);
    await c.recognize(); expect(service.posts, 2); expect(c.session.recordId, isNot(first)); expect(c.history, hasLength(2)); c.dispose();
  });
  test('quality rejection keeps reasons and enables a manual retry without accepting a number', () async {
    final store = MemorySessionStore(); final service = FixtureService()..unreadable = true; final c = make(store, service);
    await c.connect('fixture'); await c.selectImage(photo); await c.recognize();
    expect(c.session.aiReading, isNull); expect(c.session.reasons, ['image_blur']); expect(c.canRetry, isTrue);
    expect(c.history.single.reasons, ['image_blur']); expect(service.posts, 1); c.dispose();
  });
  test('unknown submission still cannot be retried or replaced', () async {
    final store = MemorySessionStore(); final service = FixtureService()..timeout = true; final c = make(store, service);
    await c.connect('fixture'); await c.selectImage(photo); await c.recognize();
    expect(c.session.uncertain, isTrue); expect(c.canRetry, isFalse); expect(c.canSubmit, isFalse);
    await expectLater(c.selectImage(otherPhoto), throwsA(isA<ApiFailure>())); expect(service.posts, 1); c.dispose();
  });
  test('an unsubmitted photo survives restart and can still be submitted once', () async {
    final store = MemorySessionStore(); final service = FixtureService(); final first = make(store, service);
    await first.selectImage(photo); first.dispose(); final c = make(store, service); await c.initialize(); await c.connect('fixture');
    expect(c.image, photo); expect(c.session.phase, 'idle'); expect(c.canSubmit, isTrue); expect(service.posts, 0);
    await c.recognize(); expect(service.posts, 1); expect(c.canSubmit, isFalse); c.dispose();
  });
  test('two confirmed readings and completed task IDs survive switching photos and restart', () async {
    final store = MemorySessionStore(); final service = FixtureService(); final c = make(store, service);
    await c.connect('fixture'); await c.selectImage(photo); await c.recognize(); await c.confirm('00123.46');
    await c.selectImage(otherPhoto); await c.recognize(); await c.confirm('00124.00'); c.dispose();
    final next = make(store, service); await next.initialize();
    expect(next.history.map((r) => r.confirmedReading), ['00124.00', '00123.46']);
    expect(next.history.map((r) => r.completedTaskId), ['history-2', 'history-1']);
    expect(next.image, otherPhoto); expect(await store.loadImage(next.history.last.digest!), photo); next.dispose();
  });
  test('CSV keeps both AI and manual columns, separate records, and safe cells', () {
    final csv = historyCsv([MeterSession(phase: 'done', aiReading: '00123.45', confirmedReading: '00123.46', source: '=1+1')]);
    expect(csv, contains('"00123.45","00123.46"')); expect(csv, contains("\"'=1+1\"")); expect(csv.startsWith('\uFEFF'), isTrue);
  });
  test('file archive migrates v1 without discarding its manual value', () async {
    final directory = await Directory.systemTemp.createTemp('mobile-fix-');
    try {
      await File('${directory.path}/watermeter_session.json').writeAsString(jsonEncode({'version': 1, 'phase': 'failed', 'confirmed_reading': '0042.0'}));
      final store = FileSessionStore(directory); final old = await store.load(); expect(old.confirmedReading, '0042.0');
      await store.save(MeterSession()); final restored = FileSessionStore(directory); await restored.load();
      expect((await restored.history()).single.confirmedReading, '0042.0');
    } finally {
      expect(directory.absolute.parent.path, Directory.systemTemp.absolute.path);
      expect(directory.path.split(Platform.pathSeparator).last, startsWith('mobile-fix-'));
      await directory.delete(recursive: true);
    }
  });
  test('foreground return resumes an existing task with GET, never another upload', () async {
    final store = MemorySessionStore(); final service = FixtureService();
    final initial = make(store, service, timeout: Duration.zero);
    await initial.connect('fixture'); await initial.selectImage(photo); await initial.recognize(); initial.dispose();
    final c = make(store, service); await c.initialize(); await c.connect('fixture'); c.setForeground(false); c.setForeground(true);
    for (var i = 0; i < 30 && c.pending; i++) { await Future<void>.delayed(const Duration(milliseconds: 5)); }
    expect(c.session.aiReading, '00123.45'); expect(service.posts, 1); expect(service.gets, 1); c.dispose();
  });
  test('background completion calls notifier and keeps result even if notification fails', () async {
    final store = MemorySessionStore(); final service = FixtureService(); final c = make(store, service); var calls = 0;
    c.onCompleted = (_) async { calls++; throw StateError('Notifications disabled'); }; c.setForeground(false);
    await c.connect('fixture'); await c.selectImage(photo); await c.recognize();
    expect(calls, 1); expect(c.session.aiReading, '00123.45'); expect(c.history.single.aiReading, '00123.45'); c.dispose();
  });
  test('a pending demo task is not queried using a personal key or uploaded again', () async {
    final store = MemorySessionStore(); final service = FixtureService(); final initial = make(store, service, timeout: Duration.zero);
    await initial.connect('fixture-demo', demo: true); await initial.selectImage(photo); await initial.recognize(); initial.dispose();
    final c = make(store, service); await c.initialize(); await c.connect('fixture-personal');
    expect(c.message, 'key_mismatch'); await c.resume(); expect(service.gets, 0); expect(service.posts, 1);
    await c.connect('fixture-demo', demo: true); await c.resume(); expect(service.gets, 1); expect(service.posts, 1); c.dispose();
  });
  test('manual pause is respected on foreground return', () async {
    final store = MemorySessionStore(); final service = FixtureService(); final initial = make(store, service, timeout: Duration.zero);
    await initial.connect('fixture'); await initial.selectImage(photo); await initial.recognize(); initial.dispose();
    final c = make(store, service); await c.initialize(); await c.connect('fixture'); c.pause(); c.setForeground(false); c.setForeground(true);
    await Future<void>.delayed(const Duration(milliseconds: 10)); expect(service.gets, 0);
    await c.resume(); expect(service.gets, 1); expect(service.posts, 1); c.dispose();
  });
  test('file history and photos survive a real store reload with confirmation updates', () async {
    final directory = await Directory.systemTemp.createTemp('mobile-fix-');
    try {
      final store = FileSessionStore(directory); final c = MeterController(store); await c.initialize();
      await c.selectImage(photo); c.session.phase = 'done'; c.session.aiReading = '00001.2';
      await c.confirm('00001.3'); await c.confirm('00001.4'); final digest = c.session.digest!;
      await c.selectImage(otherPhoto); c.dispose();
      final restored = FileSessionStore(directory); await restored.load(); final history = await restored.history();
      expect(history, hasLength(1)); expect(history.single.confirmedReading, '00001.4'); expect(await restored.loadImage(digest), photo);
    } finally {
      expect(directory.absolute.parent.path, Directory.systemTemp.absolute.path);
      expect(directory.path.split(Platform.pathSeparator).last, startsWith('mobile-fix-'));
      await directory.delete(recursive: true);
    }
  });
  test('HEIC is converted locally through the platform bridge before validation', () async {
    final bytes = Uint8List.fromList([0,0,0,24,...ascii.encode('ftypheic'),0,0,0,0]); var calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(MobileTools.channel, (call) async {
      expect(call.method, 'convertHeic'); calls++; return Uint8List.fromList([255,216,255,0]);
    });
    try { expect(imageExtension(await MobileTools.preparePhoto(bytes)), 'jpg'); expect(calls, 1); }
    finally { TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(MobileTools.channel, null); }
  });
  test('unsupported HEIC conversion provides a specific recoverable error', () async {
    final bytes = Uint8List.fromList([0,0,0,24,...ascii.encode('ftypheic'),0,0,0,0]);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(MobileTools.channel, (_) async => throw PlatformException(code: 'unsupported'));
    try { await expectLater(MobileTools.preparePhoto(bytes), throwsA(isA<ApiFailure>().having((e) => e.kind, 'kind', 'heic_conversion'))); }
    finally { TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(MobileTools.channel, null); }
  });
  testWidgets('manual text is cleared between failed photos and restored for a saved manual-only record', (tester) async {
    final store = MemorySessionStore(); final service = FixtureService()..status = 'failed'; final c = make(store, service);
    await tester.runAsync(() => c.connect('fixture')); c.session = MeterSession(phase: 'failed', confirmedReading: '00222.22');
    await tester.pumpWidget(WaterMeterApp(controller: c, autoConnectDemo: false, photoPicker: (_) async => null));
    await tester.scrollUntilVisible(find.byKey(const Key('review-input')), 200, scrollable: find.byType(Scrollable).first); await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const Key('review-input'))).controller!.text, '00222.22');
    await tester.enterText(find.byKey(const Key('review-input')), '00111.11'); await c.confirm('00111.11');
    await tester.runAsync(() async { await c.selectImage(otherPhoto); await c.recognize(); }); await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const Key('review-input'))).controller!.text, '');
    expect(c.session.confirmedReading, isNull); expect(c.history.any((r) => r.confirmedReading == '00111.11'), isTrue);
    await tester.pumpWidget(const SizedBox.shrink()); c.dispose();
  });
  testWidgets('lost camera result is restored locally without an automatic upload', (tester) async {
    final store = MemorySessionStore(); final service = FixtureService(); final c = make(store, service);
    await tester.pumpWidget(WaterMeterApp(controller: c, autoConnectDemo: false, photoPicker: (_) async => null, lostPhotoLoader: () async => photo));
    await tester.pumpAndSettle(); expect(c.image, photo); expect(c.message, 'photoRecovered'); expect(service.posts, 0);
    await tester.pumpWidget(const SizedBox.shrink()); c.dispose();
  });
}
