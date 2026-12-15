library;

import '../memory/database.dart';

/// What the User told onboarding (stored in `meta.user_profile`).
class UserProfile {
  const UserProfile({this.name, this.business, this.languageCode = 'hi-IN', this.businessTerms = const []});

  static const metaKey = 'user_profile';

  final String? name;
  final String? business;

  /// Sarvam language code, e.g. `hi-IN`.
  final String languageCode;

  /// Up to 20 terms the User spells their products with.
  final List<String> businessTerms;

  static UserProfile load(MemoryDatabase m) {
    final j = m.getMetaJson(metaKey);
    if (j == null) return const UserProfile();
    return UserProfile(
      name: j['name'] as String?,
      business: j['business'] as String?,
      languageCode: (j['language_code'] as String?) ?? 'hi-IN',
      businessTerms: [for (final t in (j['business_terms'] as List?) ?? const []) t as String],
    );
  }

  void save(MemoryDatabase m) => m.setMetaJson(metaKey, {
        'name': name,
        'business': business,
        'language_code': languageCode,
        'business_terms': businessTerms.take(20).toList(),
      });
}

/// Keyterms for Sarvam (at most 50, each at most 64 characters): the User's
/// business terms, the names of the 30 most-called Persons (Private people
/// are never in Memory), and OTP, UPI, KYC.
List<String> buildKeyterms(MemoryDatabase m, UserProfile profile) {
  final names = [
    for (final r in m.db.select(
        "SELECT display_name FROM person WHERE display_name IS NOT NULL AND display_name != '' AND is_sample = 0 "
        // Only names that are shown: a saved contact, the User's edit, or an
        // inferred name with evidence (an unproven guess is not taught to
        // the speech model).
        "AND (contact_lookup_key IS NOT NULL OR name_source != 'inferred' OR name_evidence IS NOT NULL) "
        'ORDER BY call_count DESC, id LIMIT 30'))
      r['display_name'] as String
  ];
  final out = <String>[];
  final seen = <String>{};
  // OTP, UPI and KYC first, so the 50-term cap never drops them.
  for (final t in ['OTP', 'UPI', 'KYC', ...profile.businessTerms, ...names]) {
    final v = t.trim();
    if (v.isEmpty || v.length > 64 || !seen.add(v.toLowerCase())) continue;
    out.add(v);
    if (out.length == 50) break;
  }
  return out;
}
