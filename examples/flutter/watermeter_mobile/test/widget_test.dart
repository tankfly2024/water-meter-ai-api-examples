import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watermeter_mobile/api.dart';
import 'package:watermeter_mobile/controller.dart';
import 'package:watermeter_mobile/demo_config.dart';
import 'package:watermeter_mobile/main.dart';
import 'package:watermeter_mobile/session.dart';

void main() {
  testWidgets('iOS can edit the plaintext demo key while busy and applies it on connect', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 844); tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize); addTearDown(tester.view.resetDevicePixelRatio);
    final keys = <String>[];
    final c = MeterController(MemorySessionStore(), apiFactory: (key) {
      keys.add(key);
      return MeterApi(key, client: MockClient((request) async {
        expect(request.url.path, '/api/open/quota');
        return http.Response('{"quota":{"daily_limit":20,"remaining":20}}', 200);
      }));
    });
    await tester.pumpWidget(WaterMeterApp(controller: c, autoConnectDemo: false));
    final input = find.byKey(const Key('api-key'));
    await tester.scrollUntilVisible(input, 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    final initial = tester.widget<TextField>(input);
    expect(initial.controller!.text, demoApiKey); expect(initial.obscureText, isFalse);
    c.busy = true; c.changed(); await tester.pump();
    await tester.enterText(input, 'fixture-ios-key'); await tester.pump();
    expect(tester.widget<TextField>(input).controller!.text, 'fixture-ios-key');
    expect(keys, isEmpty);
    c.busy = false; c.changed(); await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('connect'))); await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const Key('connect')));
      for (var attempt = 0; attempt < 100 && c.busy; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    expect(c.busy, isFalse); await tester.pumpAndSettle();
    expect(keys, ['fixture-ios-key']); expect(c.connected, isTrue);
    expect(tester.widget<TextField>(input).controller!.text, 'fixture-ios-key');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink()); c.dispose();
  });
  testWidgets('390px preview promotes free API, supports Chinese and offline review', (tester) async {
    tester.view.physicalSize = const Size(390, 844); tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize); addTearDown(tester.view.resetDevicePixelRatio);
    final c = MeterController(MemorySessionStore()); final links = <Uri>[];
    await tester.pumpWidget(WaterMeterApp(controller: c, autoConnectDemo: false, linkOpener: (url) async { links.add(url); }));
    expect(find.text('Free account: 20 recognitions per day'), findsOneWidget);
    await tester.tap(find.byKey(const Key('free-key'))); await tester.pumpAndSettle();
    expect(links.single.toString(), 'https://watermeterai.com/en/api-keys');
    await tester.scrollUntilVisible(find.byKey(const Key('demo')), 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('demo'))); await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('demo')));
    await tester.pumpAndSettle(); expect(c.session.demo, isTrue);
    await tester.scrollUntilVisible(find.byKey(const Key('review-input')), 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('review-input')), '00123.46');
    await tester.ensureVisible(find.byKey(const Key('confirm'))); await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirm'))); await tester.pumpAndSettle();
    expect(c.session.confirmedReading, '00123.46');
    await tester.tap(find.byKey(const Key('language'))); await tester.pumpAndSettle();
    expect(find.text('WaterMeter 水表识别'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink()); c.dispose();
  });
}
