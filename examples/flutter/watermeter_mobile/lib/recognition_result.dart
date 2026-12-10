enum ReadingStatus { complete, partial, unreadable, error }

/// The seven fields inside a V3.8 task's result. Keep all readings as strings.
class RecognitionResult {
  final ReadingStatus status;
  final String meterType;
  final String? reading, candidateReading, barcode;
  final List<int> uncertainPositions;
  final List<String> issues;

  const RecognitionResult._(this.status, this.meterType, this.reading, this.candidateReading,
      this.uncertainPositions, this.barcode, this.issues);

  static const invalid = RecognitionResult._(
      ReadingStatus.error, 'unknown', null, null, [], null, ['invalid_recognition_result']);
  static const failed = RecognitionResult._(
      ReadingStatus.error, 'unknown', null, null, [], null, ['task_failed']);

  static const _fields = {
    'status', 'meter_type', 'reading', 'candidate_reading', 'uncertain_positions', 'barcode', 'issues',
  };
  static final _states = ReadingStatus.values.asNameMap();
  static final _number = RegExp(r'^[0-9]+(?:\.[0-9]+)?$');
  static final _partial = RegExp(r'^[0-9?]+(?:\.[0-9?]+)?$');
  static final _issue = RegExp(r'^[a-z0-9_]+$');

  String? get acceptedReading => status == ReadingStatus.complete ? reading : null;

  /// Absent result selects the legacy response. A present, invalid result is an error.
  static RecognitionResult? fromTask(Map<String, dynamic> task) {
    if (!task.containsKey('result')) return null;
    final value = fromJson(task['result']);
    if ((task['status'] == 'failed' || task['status'] == 'canceled') && value.status != ReadingStatus.error) {
      return failed;
    }
    return value;
  }

  static RecognitionResult fromJson(Object? raw) {
    if (raw is! Map || !_fields.every(raw.containsKey)) return invalid;
    final status = _states[raw['status']];
    final meter = raw['meter_type'];
    final text = raw['reading'];
    final candidate = raw['candidate_reading'];
    final positions = raw['uncertain_positions'];
    final code = raw['barcode'];
    final issues = raw['issues'];
    if (status == null || meter is! String || positions is! List || issues is! List) return invalid;
    if (code != null && code is! String) return invalid;
    if (candidate != null && (candidate is! String || !_number.hasMatch(candidate))) return invalid;
    if (!positions.every((p) => p is int) || !issues.every((i) => i is String && _issue.hasMatch(i))) {
      return invalid;
    }

    switch (status) {
      case ReadingStatus.complete:
        if (text is! String || !_number.hasMatch(text) || candidate != text || positions.isNotEmpty) return invalid;
      case ReadingStatus.partial:
        if (text is! String || !_partial.hasMatch(text)) return invalid;
        final digits = text.replaceAll('.', '');
        final unknown = [for (var i = 0; i < digits.length; i++) if (digits[i] == '?') i + 1];
        if (unknown.isEmpty || unknown.length == digits.length || unknown.length != positions.length) return invalid;
        for (var i = 0; i < unknown.length; i++) {
          if (unknown[i] != positions[i]) return invalid;
        }
        if (candidate is String) {
          if (candidate.length != text.length || candidate.indexOf('.') != text.indexOf('.')) return invalid;
          for (var i = 0; i < text.length; i++) {
            if (text[i] != '?' && text[i] != candidate[i]) return invalid;
          }
        }
      case ReadingStatus.unreadable:
      case ReadingStatus.error:
        if (text != null || positions.isNotEmpty || (status == ReadingStatus.error && candidate != null)) return invalid;
    }

    final barcode = (code as String?)?.trim();
    return RecognitionResult._(status, meter, text as String?, candidate as String?,
        List<int>.unmodifiable(positions), {null, '', 'not_found', 'unreadable'}.contains(barcode) ? null : barcode,
        List<String>.unmodifiable(issues));
  }

  Map<String, dynamic> toJson() => {
    'status': status.name, 'meter_type': meterType, 'candidate_reading': candidateReading, 'reading': reading,
    'uncertain_positions': uncertainPositions, 'barcode': barcode, 'issues': issues,
  };
}
