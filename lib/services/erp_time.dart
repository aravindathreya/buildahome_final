import 'package:intl/intl.dart';

/// ERP `created_at` / `updated_at` values come from MySQL in UTC.
/// A value with no zone is UTC. These helpers show such a value in IST (+5:30).
///
/// Do not use them for values the app stored as IST clock time (for example
/// `due_date`); those are shown as they are.
DateTime? erpUtcToIstDateTime(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  DateTime parsed;
  try {
    parsed = DateTime.parse(text);
  } catch (_) {
    return null;
  }
  final hasZone =
      text.endsWith('Z') || RegExp(r'[+-]\d{2}:?\d{2}$').hasMatch(text);
  final utc = hasZone
      ? parsed.toUtc()
      : DateTime.utc(
          parsed.year,
          parsed.month,
          parsed.day,
          parsed.hour,
          parsed.minute,
          parsed.second,
          parsed.millisecond,
        );
  // The fields of the returned value are the IST clock time.
  return utc.add(const Duration(hours: 5, minutes: 30));
}

/// Formats [raw] (UTC when it has no zone) as IST. Returns [raw] unchanged when
/// it cannot be parsed.
String formatErpUtcAsIst(String raw, {String pattern = 'dd MMM yyyy, hh:mm a'}) {
  final ist = erpUtcToIstDateTime(raw);
  if (ist == null) return raw.trim();
  return DateFormat(pattern).format(ist);
}
