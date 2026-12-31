/// Phone-number helpers for the platform layer (screening, phone_state,
/// call_log and contacts all hand us raw numbers).
library;

/// [number] as the dialer should get it. India's toll-free and shared-cost
/// numbers (1800, 1860) are dialled as they are, not with +91 in front.
String dialForm(String number) => RegExp(r'^\+91(18[06]0\d{6,7})$').firstMatch(number)?.group(1) ?? number;

/// Normalises an Indian (or already international) number to E.164, the same
/// rules as the core's `normaliseE164`: "098765 43210", "+91 98765-43210",
/// "0091 9876543210", "919876543210" and "9876543210" all become
/// "+919876543210". Returns null for short codes and sender ids.
String? toE164(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  if (RegExp(r'[A-Za-z]').hasMatch(trimmed)) return null;
  final hasPlus = trimmed.startsWith('+');
  final digits = trimmed.replaceAll(RegExp(r'\D'), '');
  if (digits.isEmpty) return null;
  if (hasPlus) return digits.length >= 8 && digits.length <= 15 ? '+$digits' : null;
  if (digits.startsWith('00') && digits.length > 10) {
    final rest = digits.substring(2);
    return rest.length >= 8 && rest.length <= 15 ? '+$rest' : null;
  }
  if (digits.length == 12 && digits.startsWith('91')) return '+$digits';
  if (digits.length == 11 && digits.startsWith('0')) return '+91${digits.substring(1)}';
  if (digits.length == 10) return '+91$digits';
  return null;
}
