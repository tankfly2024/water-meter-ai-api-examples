import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watermeter_mobile/api.dart';
import 'package:watermeter_mobile/controller.dart';
import 'package:watermeter_mobile/main.dart';
import 'package:watermeter_mobile/recognition_result.dart';
import 'package:watermeter_mobile/session.dart';

const partial = <String, dynamic>{
  'status': 'partial', 'meter_type': 'digital', 'candidate_reading': '00123.45',
  'reading': '00123.4?', 'uncertain_positions': [7], 'barcode': 'TEST-0042', 'issues': ['digit_unconfirmed'],
};

Map<String, dynamic> task(Map<String, dynamic> result) => {'status': 'done', 'result': result};

void main() {
  test('complete readings preserve their exact digits; the nested result takes precedence', () {
    final result = {...partial, 'status': 'complete', 'reading': '00123.45', 'uncertain_positions': [], 'issues': []};
    final response = {...task(result), 'final_reading': '888'};
    expect(acceptedReading(response), '00123.45');
    expect(RecognitionResult.fromTask(response)!.toJson(), result);
    expect(qualityReasons(response), isEmpty);
    expect(acceptedReading({'status': 'done', 'final_reading': '00420'}), '00420');
  });

  test('partial digit positions skip the decimal point and a pointer can lack a full candidate', () {
    final value = RecognitionResult.fromJson(partial);
    expect(value.status, ReadingStatus.partial);
    expect(value.uncertainPositions, [7]);
    expect(value.barcode, 'TEST-0042');
    expect(value.toJson(), partial);
    expect(acceptedReading({...task(partial), 'final_reading': '00123.45'}), isNull);
    final pointer = RecognitionResult.fromJson({...partial, 'meter_type': 'pointer', 'reading': '0?1.?',
      'uncertain_positions': [2, 4], 'candidate_reading': null, 'barcode': 'not_found'});
    expect(pointer.reading, '0?1.?');
    expect(pointer.candidateReading, isNull);
    expect(pointer.barcode, isNull);
  });

  test('unreadable results retain optional candidates independently; execution errors have none', () {
    final unreadable = {...partial, 'status': 'unreadable', 'reading': null,
      'uncertain_positions': [], 'issues': ['reading_unconfirmed']};
    final value = RecognitionResult.fromJson(unreadable);
    expect(value.status, ReadingStatus.unreadable);
    expect(value.candidateReading, '00123.45');
    expect(value.acceptedReading, isNull);
    final failed = {...unreadable, 'status': 'error', 'candidate_reading': null, 'issues': ['task_failed']};
    expect(RecognitionResult.fromJson(failed).toJson(), failed);
    expect(RecognitionResult.fromTask({'status': 'failed', 'result': partial})!.status, ReadingStatus.error);
  });

  test('malformed new results cannot fall back to a numeric candidate or a legacy reading', () {
    final missing = {...partial}..remove('candidate_reading');
    final invalid = <Object?>[null, [], missing,
      {...partial, 'status': 'unknown'}, {...partial, 'status': 'complete'},
      {...partial, 'status': 'complete', 'reading': '00123.46', 'uncertain_positions': []},
      {...partial, 'reading': 123}, {...partial, 'candidate_reading': '00123.4?'},
      {...partial, 'candidate_reading': '00122.45'}, {...partial, 'reading': '12?.?5',
        'candidate_reading': '12.345', 'uncertain_positions': [3, 4]},
      {...partial, 'uncertain_positions': [8]}, {...partial, 'uncertain_positions': [7, 7]},
      {...partial, 'uncertain_positions': ['7']}, {...partial, 'reading': '?', 'uncertain_positions': [1]},
      {...partial, 'barcode': 123}, {...partial, 'issues': ['private/path']},
      {...partial, 'status': 'error', 'reading': null, 'uncertain_positions': []},
    ];
    for (final item in invalid) {
      final response = {'status': 'done', 'result': item, 'final_reading': '999'};
      expect(RecognitionResult.fromTask(response), same(RecognitionResult.invalid), reason: '$item');
      expect(acceptedReading(response), isNull);
      expect(qualityReasons(response), ['invalid_recognition_result']);
    }
  });

  test('normal upload, confirmation, reopening and disk history keep the partial result intact', () async {
    final dir = await Directory.systemTemp.createTemp('watermeter-result-');
    addTearDown(() => dir.delete(recursive: true));
    var posts = 0;
    final controller = MeterController(FileSessionStore(dir), pollInterval: Duration.zero,
      apiFactory: (key) => MeterApi(key, client: MockClient((request) async {
        if (request.url.path == '/api/open/quota') return http.Response('{"quota":{"daily_limit":200}}', 200);
        if (request.method == 'POST') {
          posts++;
          return http.Response('{"task_id":"fixture-task"}', 200);
        }
        expect(request.url.path, '/api/open/tasks/fixture-task');
        return http.Response(jsonEncode(task(partial)), 200);
      })));
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.connect('test-only');
    await controller.selectImage(Uint8List.fromList([255, 216, 255, 0]));
    await controller.recognize();
    expect(controller.session.displayReading, '00123.4?');
    expect(controller.session.aiReading, isNull);
    expect(controller.message, isEmpty);
    await expectLater(controller.confirm('00123.4?'), throwsA(isA<ApiFailure>()));
    await controller.confirm('00123.46');
    final reopened = FileSessionStore(dir);
    final record = await reopened.load();
    expect(record.toJson()['result'], partial);
    expect(record.toJson().containsKey('ai_reading'), isFalse);
    expect(record.confirmedReading, '00123.46');
    expect((await reopened.history()).single.displayReading, '00123.4?');
    expect(record.result!.candidateReading, '00123.45');
    final csv = historyCsv([record]);
    expect(csv, contains('"","00123.46"'));
    expect(csv, isNot(contains('00123.45')));
    expect(posts, 1);
    for (final version in [1, 2]) {
      final old = MeterSession.fromJson({'version': version, 'phase': 'done', 'ai_reading': '00042'});
      expect(old.displayReading, '00042'); expect(old.result, isNull);
    }
  });

  testWidgets('partial reading, candidate, positions and barcode appear on screen and in saved details', (tester) async {
    final store = MemorySessionStore();
    await store.save(MeterSession(phase: 'done', result: RecognitionResult.fromJson(partial)));
    final controller = MeterController(store);
    await controller.initialize();
    await tester.pumpWidget(WaterMeterApp(controller: controller, autoConnectDemo: false,
      photoPicker: (_) async => null));
    await tester.tap(find.byKey(const Key('language')));
    await tester.pumpAndSettle();
    final scroll = find.byType(Scrollable).first;
    final input = find.byKey(const Key('review-input'));
    await tester.scrollUntilVisible(input, 220, scrollable: scroll);
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(find.text('00123.4?'), findsOneWidget);
    expect(find.text('模型候选（未经确认）: 00123.45'), findsOneWidget);
    expect(find.textContaining('第7位数字'), findsOneWidget);
    expect(find.text('条码: TEST-0042'), findsOneWidget);
    await tester.tap(find.byKey(const Key('records')));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ListTile).first);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(find.descendant(of: dialog, matching: find.text('部分 AI 读数: 00123.4?')), findsOneWidget);
    expect(find.descendant(of: dialog, matching: find.text('模型候选（未经确认）: 00123.45')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}
