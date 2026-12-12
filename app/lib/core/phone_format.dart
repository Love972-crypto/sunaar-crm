/// PREVIEW-ONLY phone helper that mirrors the backend's IN-default
/// normalization (src/services/normalize.js) closely enough to show the user
/// what their number will be saved as. The backend (libphonenumber) stays the
/// source of truth — this only renders a *confident* hint.
///
/// Returns a grouped preview like `+91 93584 02382` ONLY when the input is
/// plausibly a complete, valid number the backend would accept; otherwise
/// returns `null` so the UI shows no (misleading) "Will be saved as" line.
///
/// Conservative by design: it would rather show nothing than greenlight a
/// number the server will 400. Cases it deliberately suppresses (returns null):
///   • Indian numbers not starting 6–9 (incl. toll-free 1800/1860/8xx, landline 0xx)
///   • bare 10-digit starting with 0 (a national number can't lead with 0)
///   • too-short / implausible-length input
String? phonePreview(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;

  var hasPlus = trimmed.startsWith('+');
  var digits = trimmed.replaceAll(RegExp(r'\D'), '');

  // International "00" prefix → "+".
  if (digits.startsWith('00')) {
    hasPlus = true;
    digits = digits.substring(2);
  }
  if (digits.isEmpty) return null;

  if (hasPlus) {
    // Explicit country code. Only confident once it's a plausible E.164 length.
    if (digits.length < 8 || digits.length > 15) return null;
    // Indian +91: must be a valid 10-digit mobile (leading 6–9).
    if (digits.startsWith('91')) {
      final national = digits.substring(2);
      if (national.length != 10) return null;
      if (!RegExp(r'^[6-9]').hasMatch(national)) return null;
      return '+91 ${national.substring(0, 5)} ${national.substring(5)}';
    }
    return '+$digits';
  }

  // No "+": apply the Indian defaults the backend uses.
  // Indian STD leading 0 (0XXXXXXXXXX, 11 digits) → strip the 0.
  if (digits.length == 11 && digits.startsWith('0')) {
    digits = digits.substring(1);
  }
  // A bare-10 national number that still starts with 0 can never be valid.
  if (digits.length == 10 && digits.startsWith('0')) return null;

  if (digits.length == 10) {
    // Bare 10-digit → assume India (+91); must be a valid mobile (leading 6–9).
    if (!RegExp(r'^[6-9]').hasMatch(digits)) return null;
    return '+91 ${digits.substring(0, 5)} ${digits.substring(5)}';
  }

  // Anything else (partial typing, odd length) → not confident yet.
  return null;
}
