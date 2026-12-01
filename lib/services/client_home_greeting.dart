/// Label shown after "Good afternoon," on client home (new + legacy).
///
/// Prefers the ERP project name and strips a leading/trailing project number
/// so "Vinod S N - 707" / "Vinod S N 707" become "Vinod S N". If no usable
/// name is found, returns [fallback] unchanged (today's greeting text).
String clientHomeGreetingLabel({
  String? projectName,
  String? projectNumber,
  String? fallback,
  String emptyDefault = 'there',
}) {
  final cleanedName = _nameWithoutProjectNumber(projectName, projectNumber);
  if (cleanedName != null) return cleanedName;

  final cleanedFallback = _nameWithoutProjectNumber(fallback, projectNumber);
  if (cleanedFallback != null) return cleanedFallback;

  final rawFallback = (fallback ?? '').trim();
  if (rawFallback.isNotEmpty && rawFallback != ' ') return rawFallback;
  return emptyDefault;
}

String? _nameWithoutProjectNumber(String? raw, String? projectNumber) {
  var text = (raw ?? '').trim();
  if (text.isEmpty || text == ' ' || text.toLowerCase() == 'null') return null;

  final number = (projectNumber ?? '').trim();
  if (number.isNotEmpty && number.toLowerCase() != 'null') {
    text = _stripNumber(text, number);
  } else {
    text = text.replaceFirst(RegExp(r'(?:\s*-\s*)\d+$'), '').trim();
  }

  if (text.isEmpty) return null;
  if (RegExp(r'^\d+$').hasMatch(text)) return null;
  return text;
}

String _stripNumber(String text, String number) {
  final escaped = RegExp.escape(number);
  var out = text;
  out = out.replaceFirst(RegExp('^$escaped(?:\\s*-\\s*|\\s+)'), '').trim();
  out = out.replaceFirst(RegExp('(?:\\s*-\\s*|\\s+)$escaped\$'), '').trim();
  if (out == number) return '';
  return out;
}
