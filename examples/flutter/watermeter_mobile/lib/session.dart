import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:path_provider/path_provider.dart';
import 'recognition_result.dart';

class MeterSession {
  static int _sequence = 0;
  String phase, recordId, createdAt, keyMode;
  String? taskId, completedTaskId, digest, confirmedReading, source, completedAt;
  RecognitionResult? result;
  String? _legacyReading;
  List<String> _legacyReasons;
  String? get aiReading => result == null ? _legacyReading : result!.acceptedReading;
  set aiReading(String? value) => _legacyReading = value;
  List<String> get reasons => result?.issues ?? _legacyReasons;
  set reasons(List<String> value) => _legacyReasons = value;
  String? get displayReading => result?.reading ?? aiReading;
  bool uncertain, demo;
  Map<String, dynamic>? feedback;
  String? feedbackReceivedAt;
  MeterSession({this.phase = 'idle', this.taskId, this.completedTaskId, this.digest, String? aiReading, this.result,
    this.confirmedReading, this.source, this.uncertain = false, this.demo = false,
    String? recordId, String? createdAt, this.completedAt, List<String>? reasons, this.keyMode = 'personal',
    this.feedback, this.feedbackReceivedAt})
      : recordId = recordId ?? '${DateTime.now().microsecondsSinceEpoch}-${_sequence++}',
        createdAt = createdAt ?? DateTime.now().toUtc().toIso8601String(),
        _legacyReading = aiReading, _legacyReasons = reasons ?? [];
  bool get terminal => ['done', 'failed'].contains(phase);
  Map<String, dynamic> toJson() => {'version': result == null ? 2 : 3, 'record_id': recordId, 'created_at': createdAt,
    'completed_at': completedAt, 'phase': phase, 'task_id': taskId, 'completed_task_id': completedTaskId,
    'digest': digest, 'confirmed_reading': confirmedReading,
    if (result != null) 'result': result!.toJson() else ...{'ai_reading': _legacyReading, 'reasons': _legacyReasons},
    'source': source, 'uncertain': uncertain, 'demo': demo, 'key_mode': keyMode,
    'feedback': feedback, 'feedback_received_at': feedbackReceivedAt};
  factory MeterSession.fromJson(Map<String, dynamic> data) {
    if (![1, 2, 3].contains(data['version'])) throw const FormatException('Session version');
    String? field(String name) => data[name] is String ? data[name] as String : null;
    final submitting = data['phase'] == 'submitting';
    return MeterSession(phase: submitting ? 'uncertain' : (field('phase') ?? 'idle'),
      taskId: field('task_id'), completedTaskId: field('completed_task_id'), digest: field('digest'),
      aiReading: field('ai_reading'), confirmedReading: field('confirmed_reading'), source: field('source'),
      result: data['version'] == 3 ? RecognitionResult.fromJson(data['result']) : null,
      recordId: field('record_id'), createdAt: field('created_at'), completedAt: field('completed_at'),
      keyMode: field('key_mode') ?? 'personal',
      feedback: data['feedback'] is Map ? Map<String, dynamic>.from(data['feedback'] as Map) : null,
      feedbackReceivedAt: field('feedback_received_at'),
      reasons: data['reasons'] is List ? (data['reasons'] as List).whereType<String>().toList() : [],
      uncertain: data['uncertain'] == true || submitting, demo: data['demo'] == true);
  }
  MeterSession copy() => MeterSession.fromJson(toJson());
}

String historyCsv(List<MeterSession> records) {
  String cell(String? value) {
    var text = value ?? '';
    if (RegExp(r'^[=+\-@\t\r]').hasMatch(text)) text = "'$text";
    return '"${text.replaceAll('"', '""')}"';
  }
  final rows = <List<String?>>[
    ['record_id', 'created_at_utc', 'completed_at_utc', 'task_id', 'status', 'ai_reading', 'confirmed_reading', 'source', 'quality_reasons', 'demo', 'key_mode'],
    for (final r in records) [r.recordId, r.createdAt, r.completedAt, r.completedTaskId ?? r.taskId,
      r.phase, r.aiReading, r.confirmedReading, r.source, r.reasons.join(';'), '${r.demo}', r.keyMode],
  ];
  return '\uFEFF${rows.map((r) => r.map(cell).join(',')).join('\r\n')}\r\n';
}

abstract class SessionStore {
  Future<MeterSession> load();
  Future<void> save(MeterSession session);
  Future<List<MeterSession>> history();
  Future<void> saveImage(String digest, Uint8List bytes);
  Future<Uint8List?> loadImage(String digest);
}

class FileSessionStore implements SessionStore {
  final Directory directory;
  FileSessionStore(this.directory);
  Future<void> _tail = Future.value();
  final Map<String, MeterSession> _records = {};
  static Future<FileSessionStore> create() async => FileSessionStore(await getApplicationSupportDirectory());
  File get _file => File('${directory.path}/watermeter_session.json');
  File get _temporary => File('${_file.path}.tmp');
  @override
  Future<MeterSession> load() async {
    if (await _temporary.exists()) return MeterSession(phase: 'uncertain', uncertain: true);
    if (!await _file.exists()) return MeterSession();
    try {
      final data = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      if (data['archive_version'] == 1) {
        for (final raw in data['history'] as List) {
          final r = MeterSession.fromJson(Map<String, dynamic>.from(raw as Map)); _records[r.recordId] = r;
        }
        return MeterSession.fromJson(Map<String, dynamic>.from(data['current'] as Map));
      }
      final legacy = MeterSession.fromJson(data);
      if (legacy.terminal) _records[legacy.recordId] = legacy.copy();
      return legacy;
    } catch (_) { return MeterSession(phase: 'uncertain', uncertain: true); }
  }
  @override
  Future<void> save(MeterSession session) {
    final snapshot = session.toJson();
    final work = _tail.catchError((Object _) {}).then((_) async {
      final record = MeterSession.fromJson(snapshot);
      final next = {..._records};
      if (record.terminal) next[record.recordId] = record;
      final encoded = jsonEncode({'archive_version': 1, 'current': snapshot,
        'history': next.values.map((r) => r.toJson()).toList()});
      await directory.create(recursive: true);
      await _temporary.writeAsString(encoded, flush: true); await _temporary.rename(_file.path);
      _records..clear()..addAll(next);
    });
    _tail = work; return work;
  }
  @override
  Future<List<MeterSession>> history() async => _records.values.map((r) => r.copy()).toList().reversed.toList();
  File _image(String digest) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) throw const FormatException('Image digest');
    return File('${directory.path}/photos/$digest.image');
  }
  @override
  Future<void> saveImage(String digest, Uint8List bytes) async {
    final file = _image(digest); if (await file.exists()) return;
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp'); await temp.writeAsBytes(bytes, flush: true); await temp.rename(file.path);
  }
  @override
  Future<Uint8List?> loadImage(String digest) async {
    final file = _image(digest); return await file.exists() ? file.readAsBytes() : null;
  }
}

class MemorySessionStore implements SessionStore {
  Map<String, dynamic>? value;
  final Map<String, MeterSession> _records = {};
  final Map<String, Uint8List> _images = {};
  @override
  Future<MeterSession> load() async => value == null ? MeterSession() : MeterSession.fromJson(value!);
  @override
  Future<void> save(MeterSession session) async {
    value = jsonDecode(jsonEncode(session.toJson()));
    if (session.terminal) _records[session.recordId] = session.copy();
  }
  @override
  Future<List<MeterSession>> history() async => _records.values.map((r) => r.copy()).toList().reversed.toList();
  @override
  Future<void> saveImage(String digest, Uint8List bytes) async { _images[digest] = Uint8List.fromList(bytes); }
  @override
  Future<Uint8List?> loadImage(String digest) async => _images[digest] == null ? null : Uint8List.fromList(_images[digest]!);
}
