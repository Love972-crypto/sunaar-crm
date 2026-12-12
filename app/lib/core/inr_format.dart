// Indian-grouped rupee formatting, shared by the salary pages (Day 153).

/// Format [value] with Indian digit grouping — e.g. 1234567 → "12,34,567",
/// 1234567.5 → "12,34,567.50". Shows up to 2 decimals only when there is a
/// fractional part; whole rupees render without a decimal.
String inr(num value) {
  final neg = value < 0;
  final v = value.abs();
  final whole = v.truncate();
  final frac = v - whole;
  var out = _groupIndian(whole);
  if (frac > 0.0001) {
    final cents = (frac * 100).round();
    if (cents >= 100) {
      out = _groupIndian(
        whole + 1,
      ); // FP edge (e.g. .9999) — carry the cent overflow into the rupee
    } else {
      out = '$out.${cents.toString().padLeft(2, '0')}';
    }
  }
  return neg ? '-$out' : out;
}

/// Compact rupee formatting for tight slots (desktop table cells, chips, donut
/// centres) — `₹` + Indian K/L/Cr. Examples:
/// `₹0`, `₹950`, `₹4.2K`, `₹1.5L`, `₹3.20Cr`.
///
/// Use this ONLY where space is constrained. Detail rows, tooltips, the Preview
/// pane, the payslip PDF and any CSV/export must keep the exact grouped value
/// from [inr] — never a compacted one.
String formatCompactMoney(num value) {
  final neg = value < 0;
  final v = value.abs();
  String body;
  if (v < 1000) {
    // Sub-1K: exact grouped rupees (handles ₹0 / ₹950 and any paise).
    return '₹${inr(value)}'.replaceFirst('₹-', '-₹');
  } else if (v < 100000) {
    body = '${_trim1(v / 1000)}K'; // thousands → ₹4.2K, ₹45K
  } else if (v < 10000000) {
    body = '${_trim1(v / 100000)}L'; // lakh → ₹1.5L
  } else {
    // Crore keeps a fixed 2 decimals (no trimming), so ₹3.20Cr never reads as ₹3.2Cr.
    body = '${(v / 10000000).toStringAsFixed(2)}Cr';
  }
  return neg ? '-₹$body' : '₹$body';
}

/// One-decimal compaction with the trailing `.0` trimmed: 4.25 → "4.2",
/// 45.0 → "45". Used by the K and L branches (₹4.2K, ₹45K, ₹1.5L); the Cr
/// branch keeps 2 fixed decimals.
String _trim1(double n) {
  var s = n.toStringAsFixed(1);
  if (s.endsWith('.0')) s = s.substring(0, s.length - 2);
  return s;
}

String _groupIndian(int n) {
  final s = n.toString();
  if (s.length <= 3) return s;
  final last3 = s.substring(s.length - 3);
  var rest = s.substring(0, s.length - 3);
  final parts = <String>[];
  while (rest.length > 2) {
    parts.insert(0, rest.substring(rest.length - 2));
    rest = rest.substring(0, rest.length - 2);
  }
  if (rest.isNotEmpty) parts.insert(0, rest);
  return '${parts.join(',')},$last3';
}
