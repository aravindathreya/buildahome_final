import 'package:buildAhome/chat_v1/chat_v1_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const utcStamp = '2026-12-04T16:23:11Z';
  // 16:23 UTC is 9:53 PM in India.
  const istOffset = Duration(hours: 5, minutes: 30);

  test('clock converts a UTC Z timestamp to local time', () {
    final parsed = ChatV1Utils.parseDate(utcStamp);
    expect(parsed, isNotNull);
    expect(parsed!.isUtc, isTrue);
    expect(ChatV1Utils.clock(parsed), ChatV1Utils.clock(parsed.toLocal()));
    if (parsed.toLocal().timeZoneOffset == istOffset) {
      expect(ChatV1Utils.clock(parsed), '9:53 PM');
    }
  });

  test('parseDate treats naive server timestamps as UTC', () {
    final zoned = ChatV1Utils.parseDate(utcStamp);
    expect(ChatV1Utils.parseDate('2026-12-04T16:23:11'), zoned);
    expect(ChatV1Utils.parseDate('2026-12-04 16:23:11'), zoned);
    expect(ChatV1Utils.parseDate('2026-12-04T16:23:11.000000'), zoned);
  });

  test('parseDate keeps explicit offsets', () {
    expect(
      ChatV1Utils.parseDate('2026-12-04T21:53:11+05:30'),
      ChatV1Utils.parseDate(utcStamp),
    );
  });

  test('clock leaves an already-local DateTime unchanged', () {
    final local = DateTime(2026, 12, 4, 21, 53);
    expect(ChatV1Utils.clock(local), '9:53 PM');
  });

  test('dateTimeLabel and formatAbsolute use local clock time', () {
    final parsed = ChatV1Utils.parseDate(utcStamp)!;
    final clock = ChatV1Utils.clock(parsed);
    expect(ChatV1Utils.dateTimeLabel(parsed).endsWith(clock), isTrue);
    expect(ChatV1Utils.formatAbsolute(parsed).endsWith(clock), isTrue);
  });

  test('timeAgo uses the local calendar date for older messages', () {
    final utc = DateTime.utc(2026, 1, 15, 22, 0);
    final local = utc.toLocal();
    expect(ChatV1Utils.timeAgo(utc), '${local.day}/${local.month}');
  });
}
