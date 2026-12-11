import 'dart:convert';

/// Общие правила: какие уведомления мозга стоит показывать в шторке
/// и какой payload вешать, чтобы тап открыл нативный экран.
bool isYearInReviewNotification(Map<String, dynamic> n) {
  final meta = n['meta'];
  if (meta is Map && '${meta['route'] ?? ''}' == 'wrapped') return true;
  final link = '${n['link'] ?? ''}';
  return link.startsWith('/year');
}

bool shouldShowBrainNotification(Map<String, dynamic> n) =>
    '${n['kind'] ?? ''}' == 'discovery' || isYearInReviewNotification(n);

/// `{"route":"wrapped","year":2026}` или null, если это не итоги года.
int? yearInReviewYear(Map<String, dynamic> n) {
  if (!isYearInReviewNotification(n)) return null;

  int? year;
  final meta = n['meta'];
  if (meta is Map) {
    year = int.tryParse('${meta['year'] ?? ''}');
  }
  year ??= int.tryParse(
    RegExp(r'year=(\d{4})').firstMatch('${n['link'] ?? ''}')?.group(1) ?? '',
  );
  year ??= int.tryParse(
    RegExp(r'(20\d{2})').firstMatch('${n['title'] ?? ''}')?.group(1) ?? '',
  );
  return year;
}

String? yearInReviewPayload(Map<String, dynamic> n) {
  if (!isYearInReviewNotification(n)) return null;
  final year = yearInReviewYear(n);
  return jsonEncode({
    'route': 'wrapped',
    if (year != null) 'year': year,
  });
}
