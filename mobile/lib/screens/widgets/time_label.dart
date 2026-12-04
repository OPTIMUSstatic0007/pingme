/// "14:05" for today, "Mon" within a week, otherwise "3/12".
String shortTime(DateTime time, {DateTime? now}) {
  final current = now ?? DateTime.now();
  final today = DateTime(current.year, current.month, current.day);
  final day = DateTime(time.year, time.month, time.day);
  final hhmm = '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
  if (day == today) return hhmm;
  final age = today.difference(day).inDays;
  if (age < 7) return const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][time.weekday - 1];
  return '${time.day}/${time.month}';
}

String clockTime(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

/// "last seen today at 21:42", "last seen yesterday at 08:10",
/// "last seen Mon at 14:05", or "last seen 3 Dec".
String lastSeenLabel(DateTime time, {DateTime? now}) {
  final current = now ?? DateTime.now();
  final today = DateTime(current.year, current.month, current.day);
  final day = DateTime(time.year, time.month, time.day);
  final age = today.difference(day).inDays;
  final at = clockTime(time);
  if (age <= 0) return 'last seen today at $at';
  if (age == 1) return 'last seen yesterday at $at';
  if (age < 7) {
    return 'last seen ${const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][time.weekday - 1]} at $at';
  }
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final year = time.year == current.year ? '' : ' ${time.year}';
  return 'last seen ${time.day} ${months[time.month - 1]}$year';
}
