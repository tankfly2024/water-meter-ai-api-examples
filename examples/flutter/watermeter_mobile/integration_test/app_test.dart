import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:watermeter_mobile/api.dart';
import 'package:watermeter_mobile/controller.dart';
import 'package:watermeter_mobile/main.dart';
import 'package:watermeter_mobile/mobile_tools.dart';
import 'package:watermeter_mobile/session.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // A simulator can enable platform accessibility after testWidgets records its
  // initial handle count (flutter/flutter#18015). Keep semantics ON throughout
  // this fixture so the platform handle is already present at that baseline.
  // Test-owned handles must still be disposed; the framework check stays active.
  const runId = String.fromEnvironment('WATERMETER_FIXTURE_RUN', defaultValue: 'manual');
  late Directory reportDirectory;
  setUpAll(() async {
    binding.platformDispatcher.semanticsEnabledTestValue = true;
    final documents = await getApplicationDocumentsDirectory();
    reportDirectory = await Directory('${documents.path}/watermeter-native-$runId').create(recursive: true);
  });
  tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  tearDownAll(() async {
    final passed = binding.results.length == 1 && binding.failureMethodsDetails.isEmpty &&
      binding.results.values.every((value) => value == 'success');
    final path = '${reportDirectory.path}/watermeter-native-check.json';
    final pending = await File('$path.tmp').writeAsString(jsonEncode({
      'run_id': runId, 'passed': passed, 'tests': binding.results.keys.toList(),
      'failures': binding.failureMethodsDetails.map((failure) => failure.details).toList(),
    }), flush: true);
    await pending.rename(path);
  });
  testWidgets('simulator demo and mock recognition workflow', (tester) async {
    // enterText sends Flutter test keyboard events. The integration binding
    // normally leaves the native IME connected, which can overwrite those events.
    tester.testTextInput.register();
    addTearDown(tester.testTextInput.unregister);
    final store = MemorySessionStore(); var posts = 0;
    final c = MeterController(store, pollInterval: Duration.zero, apiFactory: (key) => MeterApi(key,
      client: MockClient((request) async {
        if (request.headers['Authorization'] != 'Bearer fixture-key') return http.Response('', 401);
        if (request.url.path.endsWith('/quota')) return http.Response('{"quota":{"account_type":"free","daily_limit":20,"used":1,"remaining":19}}', 200);
        if (request.method == 'POST') { posts++; return http.Response('{"task_id":"simulator-fixture-1"}', 200); }
        return http.Response(jsonEncode({'status': 'done', 'result': {
          'status': 'partial', 'meter_type': 'digital', 'reading': '00123.4?', 'candidate_reading': '00123.45',
          'uncertain_positions': [7], 'barcode': null, 'issues': ['digit_unconfirmed'],
        }}), 200);
      })));
    final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');
    // Exercise native iOS startup before injecting a photo for the mock upload.
    await tester.pumpWidget(WaterMeterApp(controller: c, autoConnectDemo: false));
    // Lost-photo recovery runs after the first frame. Other platform animations
    // can continue independently of this startup check.
    await tester.pump(const Duration(milliseconds: 100));
    expect(c.message, isEmpty);
    await tester.pumpWidget(WaterMeterApp(controller: c, autoConnectDemo: false, photoPicker: (_) async => png, linkOpener: (_) async {}));
    Future<void> frames() async {
      for (var attempt = 0; attempt < 100; attempt++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (!c.busy) { await tester.pump(const Duration(milliseconds: 400)); return; }
      }
      fail('The mock workflow did not finish within its bounded wait');
    }
    Future<void> screenshot(String name) async {
      await frames();
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('app-surface')));
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('${reportDirectory.path}/watermeter-$name.png').writeAsBytes(data!.buffer.asUint8List(), flush: true);
      image.dispose();
    }
    Future<void> tap(String key) async {
      await tester.scrollUntilVisible(find.byKey(Key(key)), 180, scrollable: find.byType(Scrollable).first);
      await frames();
      await tester.ensureVisible(find.byKey(Key(key))); await frames();
      await tester.tap(find.byKey(Key(key))); await frames();
    }
    Future<void> enter(String key, String value) async {
      final field = find.byKey(Key(key));
      await tester.ensureVisible(field);
      await tester.enterText(field, value);
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text, value, reason: 'Edited value in $key');
      FocusManager.instance.primaryFocus?.unfocus();
      await frames();
    }
    // Exercise the real Swift channel, without claiming this PNG verifies HEIC.
    final jpeg = await tester.runAsync(() => MobileTools.channel.invokeMethod<Uint8List>('convertHeic', png));
    expect(jpeg, isNotNull); expect(imageExtension(jpeg!), 'jpg');
    await tap('demo');
    await screenshot('demo-en');
    await tester.tap(find.byKey(const Key('language'))); await frames();
    await screenshot('demo-zh');
    await tester.scrollUntilVisible(find.byKey(const Key('api-key')), -180, scrollable: find.byType(Scrollable).first);
    await frames();
    await enter('api-key', 'fixture-key');
    await tap('connect');
    expect(c.connected, isTrue, reason: 'The quota request must use the edited key');
    expect(c.demoConnected, isFalse);
    final keyField = tester.widget<TextField>(find.byKey(const Key('api-key')));
    expect(keyField.obscureText, isFalse); expect(keyField.controller!.text, 'fixture-key');
    await tap('gallery'); await tap('recognize');
    expect(posts, 1); expect(c.session.displayReading, '00123.4?'); expect(c.session.aiReading, isNull);
    await tester.scrollUntilVisible(find.byKey(const Key('review-input')), 180, scrollable: find.byType(Scrollable).first);
    await frames();
    expect(tester.widget<SelectableText>(find.byKey(const Key('ai-reading'))).data, '00123.4?');
    expect(find.textContaining('第7位数字'), findsOneWidget);
    expect(find.text('模型候选（未经确认）: 00123.45'), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const Key('review-input'))).controller!.text, isEmpty);
    expect(c.session.result!.candidateReading, '00123.45');
    await enter('review-input', '00123.46'); await tap('confirm');
    expect(c.session.confirmedReading, '00123.46'); expect(c.session.displayReading, '00123.4?');
    expect(c.session.aiReading, isNull); expect(posts, 1);
    expect(jsonEncode(store.value), isNot(contains('fixture-key')));
    expect(tester.takeException(), isNull);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 500)); c.dispose();
  });
}
