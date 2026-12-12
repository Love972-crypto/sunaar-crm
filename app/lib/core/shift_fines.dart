/// Tiered late-fine model + the SINGLE fine-calc, shared by the shift form's live preview
/// and (in future) the attendance engine — so what the owner SEES equals what is CHARGED.
///
/// BOUNDARY CONVENTION (stated once, every layer derives from it):
///   • a slab's [uptoMin] is the INCLUSIVE last minute-late it is charged;
///   • [halfDay]/[absent] thresholds are the FIRST minute of that outcome;
///   • therefore the last/only slab MUST end exactly one minute below half-day
///     (uptoMin == halfDay - [kHalfDayGap]). This maps the owner's "46–90 = ₹100,
///     after that half-day" literally (half-day = 91).
library;

import 'package:flutter/services.dart';

/// Canonical 2-decimal money string: "0.00" | "29.00" | … | "99999999.99".
final RegExp kMoneyRe = RegExp(r'^(0|[1-9]\d{0,7})\.\d{2}$');
const int kHalfDayGap = 1;
const int kMaxSlabs = 8;
const double kMaxFine = 100000;

/// One fine tier. [fine] is a canonical 2dp money STRING — never a double, to preserve
/// payroll precision end-to-end (the backend stores NUMERIC and node-pg returns it as String).
class FineSlab {
  const FineSlab({required this.uptoMin, required this.fine});
  final int uptoMin;
  final String fine;

  factory FineSlab.fromJson(Map<String, dynamic> j) => FineSlab(
    uptoMin: (j['upto_min'] as num?)?.toInt() ?? 0,
    fine: (j['fine'] ?? '0.00').toString(),
  );

  Map<String, dynamic> toJson() => {'upto_min': uptoMin, 'fine': fine};
}

/// Normalize a typed amount to canonical 2dp ("29" → "29.00", "29.5" → "29.50", "29." → "29.00").
/// Returns null when it cannot be read as a non-negative number (the silent-zero guard).
String? canonicalMoney(String raw) {
  var s = raw.trim();
  if (s.endsWith('.')) s = s.substring(0, s.length - 1);
  if (s.isEmpty) return null;
  final v = double.tryParse(s);
  if (v == null || v.isNaN || v.isInfinite || v < 0) return null;
  return v.toStringAsFixed(2);
}

/// Allows typing a positive money amount with at most 8 integer + 2 decimal digits and a
/// SINGLE dot. Blocks the old multi-dot "1.2.3 → silent 0" bug at the keystroke level; the
/// final value is still canonicalized + range-checked on submit.
class MoneyInputFormatter extends TextInputFormatter {
  static final RegExp _typing = RegExp(r'^\d{0,8}(\.\d{0,2})?$');
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final t = newValue.text;
    if (t.isEmpty || _typing.hasMatch(t)) return newValue;
    return oldValue;
  }
}

/// Outcome of a single attendance punch given the shift's rules.
enum LateStatus { present, late, lateFined, halfDay, absent }

class LateOutcome {
  const LateOutcome(this.status, this.fine);
  final LateStatus status;
  final String fine; // canonical 2dp
}

/// THE fine-calc. [lateMin] is a non-negative integer (computed upstream with floor()).
/// Terminal outcomes are checked FIRST so a stale/edited ladder can never shadow a
/// half-day/absent. Every integer minute resolves to EXACTLY one outcome.
LateOutcome classifyLate({
  required int lateMin,
  required int graceMin,
  required int halfDayAfterLateMin,
  required int absentAfterLateMin,
  required List<FineSlab> slabs,
}) {
  if (lateMin >= absentAfterLateMin)
    return const LateOutcome(LateStatus.absent, '0.00');
  if (lateMin >= halfDayAfterLateMin)
    return const LateOutcome(LateStatus.halfDay, '0.00');
  if (lateMin <= graceMin) return const LateOutcome(LateStatus.present, '0.00');
  for (final s in slabs) {
    if (lateMin <= s.uptoMin) return LateOutcome(LateStatus.lateFined, s.fine);
  }
  return const LateOutcome(
    LateStatus.late,
    '0.00',
  ); // past grace, unfined (empty ladder)
}

/// AUTHORITATIVE cross-field ladder check — a Dart mirror of the backend validateLadder
/// (R8–R12, R15, R16) PLUS per-slab type/range/money (R4–R7). Returns the first human
/// message or null. The form gates Save on this; the per-field inline validators are UX sugar.
String? validateLadder({
  required int grace,
  required int half,
  required int absent,
  required List<FineSlab> slabs,
}) {
  if (!(half > grace)) return 'Half-day must be after the grace period.';
  if (!(absent > half)) return 'Absent must be after the half-day threshold.';
  if (slabs.isEmpty) return null; // a no-fine policy is intentional
  if (slabs.length > kMaxSlabs)
    return 'Use at most $kMaxSlabs tiers.'; // parity w/ backend zod + DB CHECK
  if (half - grace < 2) {
    return 'No minute would be fined — widen the gap between grace and half-day.';
  }
  if (!(slabs.first.uptoMin > grace)) {
    return 'The first tier must end after the $grace-minute grace period.';
  }
  for (var i = 0; i < slabs.length; i++) {
    final s = slabs[i];
    if (s.uptoMin < 1 || s.uptoMin > 1440)
      return 'Tier ${i + 1}: minutes must be 1–1440.';
    if (!kMoneyRe.hasMatch(s.fine))
      return 'Tier ${i + 1}: enter a valid amount (e.g. 29.00).';
    if ((double.tryParse(s.fine) ?? -1) > kMaxFine)
      return 'Tier ${i + 1}: fine is too large.';
    if (i >= 1 && !(s.uptoMin > slabs[i - 1].uptoMin)) {
      return 'Tier ${i + 1} must end after tier $i.';
    }
    if (s.uptoMin >= half) {
      return 'Tier ${i + 1} is at or past the half-day threshold ($half).';
    }
    if (i >= 1 && (double.tryParse(s.fine) ?? -1) == 0) {
      return 'A free (0.00) tier may only be the first tier.';
    }
  }
  if (slabs.last.uptoMin != half - kHalfDayGap) {
    return 'The last tier must end at ${half - kHalfDayGap} (one minute below half-day).';
  }
  return null;
}
