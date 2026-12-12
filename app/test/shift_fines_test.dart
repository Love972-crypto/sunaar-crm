import 'package:flutter_test/flutter_test.dart';
import 'package:anvatrix_crm/core/shift_fines.dart';

// Pure-logic verification of the tiered fine engine + the authoritative ladder validator —
// the Dart mirror of the backend (shifts.js validateLadder). No DB / no widgets. This is the
// canonical boundary matrix (the dead-ceiling regression guard) + every reject rule.

void main() {
  // The owner's 9:00 shift: grace 15, ₹29/₹59/₹100 tiers, half-day 91, absent 181.
  const ownerSlabs = [
    FineSlab(uptoMin: 30, fine: '29.00'),
    FineSlab(uptoMin: 45, fine: '59.00'),
    FineSlab(uptoMin: 90, fine: '100.00'),
  ];
  LateOutcome owner(int m) => classifyLate(
    lateMin: m,
    graceMin: 15,
    halfDayAfterLateMin: 91,
    absentAfterLateMin: 181,
    slabs: ownerSlabs,
  );

  group('classifyLate — owner boundary matrix (convention b)', () {
    void expectOutcome(int m, LateStatus s, String fine) {
      final o = owner(m);
      expect(o.status, s, reason: 'm=$m status');
      expect(o.fine, fine, reason: 'm=$m fine');
    }

    test('grace band 0..15 → present, no fine', () {
      expectOutcome(0, LateStatus.present, '0.00');
      expectOutcome(14, LateStatus.present, '0.00');
      expectOutcome(15, LateStatus.present, '0.00'); // last grace minute
    });
    test('tier 1 (16..30) → ₹29.00, boundary 30 stays in lower tier', () {
      expectOutcome(16, LateStatus.lateFined, '29.00'); // first fined minute
      expectOutcome(29, LateStatus.lateFined, '29.00');
      expectOutcome(30, LateStatus.lateFined, '29.00');
    });
    test('tier 2 (31..45) → ₹59.00', () {
      expectOutcome(31, LateStatus.lateFined, '59.00');
      expectOutcome(45, LateStatus.lateFined, '59.00');
    });
    test(
      'tier 3 (46..90) → ₹100.00 — minute 90 IS fined (dead-ceiling guard)',
      () {
        expectOutcome(46, LateStatus.lateFined, '100.00');
        expectOutcome(89, LateStatus.lateFined, '100.00');
        expectOutcome(90, LateStatus.lateFined, '100.00'); // hole #1 regression
      },
    );
    test('91 flips to half-day, 181 flips to absent', () {
      expectOutcome(91, LateStatus.halfDay, '0.00'); // hole #1 regression
      expectOutcome(180, LateStatus.halfDay, '0.00');
      expectOutcome(181, LateStatus.absent, '0.00');
      expectOutcome(500, LateStatus.absent, '0.00');
    });
  });

  group('classifyLate — single + no-fine modes', () {
    test(
      'single flat fine: ₹50 from 16..119, 120 half-day (hole #2 round-trip)',
      () {
        const slabs = [FineSlab(uptoMin: 119, fine: '50.00')];
        LateOutcome c(int m) => classifyLate(
          lateMin: m,
          graceMin: 15,
          halfDayAfterLateMin: 120,
          absentAfterLateMin: 240,
          slabs: slabs,
        );
        expect(c(15).status, LateStatus.present);
        expect(c(16).fine, '50.00');
        expect(c(119).fine, '50.00'); // last fined minute IS charged
        expect(c(120).status, LateStatus.halfDay);
        expect(c(240).status, LateStatus.absent);
      },
    );
    test(
      'no-fine policy (empty slabs): past grace is tracked as late, never fined',
      () {
        LateOutcome c(int m) => classifyLate(
          lateMin: m,
          graceMin: 10,
          halfDayAfterLateMin: 60,
          absentAfterLateMin: 180,
          slabs: const [],
        );
        expect(c(5).status, LateStatus.present);
        expect(c(11).status, LateStatus.late); // past grace, unfined
        expect(c(11).fine, '0.00');
        expect(c(60).status, LateStatus.halfDay);
        expect(c(180).status, LateStatus.absent);
      },
    );
  });

  group('validateLadder — accept paths', () {
    test('owner multi-tier accepted', () {
      expect(
        validateLadder(grace: 15, half: 91, absent: 181, slabs: ownerSlabs),
        isNull,
      );
    });
    test('single flat fine accepted', () {
      expect(
        validateLadder(
          grace: 15,
          half: 120,
          absent: 240,
          slabs: const [FineSlab(uptoMin: 119, fine: '50.00')],
        ),
        isNull,
      );
    });
    test('empty (no-fine) accepted', () {
      expect(
        validateLadder(grace: 15, half: 60, absent: 240, slabs: const []),
        isNull,
      );
    });
    test('leading free (0.00) tier accepted', () {
      expect(
        validateLadder(
          grace: 15,
          half: 91,
          absent: 181,
          slabs: const [
            FineSlab(uptoMin: 30, fine: '0.00'),
            FineSlab(uptoMin: 90, fine: '100.00'),
          ],
        ),
        isNull,
      );
    });
  });

  group('validateLadder — reject rules', () {
    test('R15 absent <= half', () {
      expect(
        validateLadder(grace: 15, half: 91, absent: 91, slabs: ownerSlabs),
        isNotNull,
      );
    });
    test('R15 half <= grace', () {
      expect(
        validateLadder(grace: 100, half: 91, absent: 181, slabs: const []),
        isNotNull,
      );
    });
    test('R16 dead-fine window (half - grace < 2)', () {
      expect(
        validateLadder(
          grace: 119,
          half: 120,
          absent: 240,
          slabs: const [FineSlab(uptoMin: 119, fine: '50.00')],
        ),
        isNotNull,
      );
    });
    test('R9 first tier at/below grace', () {
      expect(
        validateLadder(
          grace: 30,
          half: 91,
          absent: 181,
          slabs: const [
            FineSlab(uptoMin: 30, fine: '29.00'),
            FineSlab(uptoMin: 90, fine: '100.00'),
          ],
        ),
        isNotNull,
      );
    });
    test('R8 duplicate / descending ceilings', () {
      expect(
        validateLadder(
          grace: 15,
          half: 91,
          absent: 181,
          slabs: const [
            FineSlab(uptoMin: 90, fine: '29.00'),
            FineSlab(uptoMin: 90, fine: '59.00'),
          ],
        ),
        isNotNull,
      );
      expect(
        validateLadder(
          grace: 15,
          half: 91,
          absent: 181,
          slabs: const [
            FineSlab(uptoMin: 90, fine: '59.00'),
            FineSlab(uptoMin: 45, fine: '29.00'),
          ],
        ),
        isNotNull,
      );
    });
    test('R10 last tier != half - 1', () {
      expect(
        validateLadder(
          grace: 15,
          half: 91,
          absent: 181,
          slabs: const [FineSlab(uptoMin: 80, fine: '50.00')],
        ),
        isNotNull,
      );
    });
    test('R3 more than 8 tiers (parity with backend zod + DB CHECK)', () {
      final many = [
        for (var i = 1; i <= 9; i++) FineSlab(uptoMin: i, fine: '10.00'),
      ];
      expect(
        validateLadder(grace: 0, half: 10, absent: 200, slabs: many),
        isNotNull,
      );
    });
    test('R11 tier at/past half-day', () {
      expect(
        validateLadder(
          grace: 15,
          half: 91,
          absent: 181,
          slabs: const [FineSlab(uptoMin: 91, fine: '50.00')],
        ),
        isNotNull,
      );
    });
    test('R12 mid-ladder free tier', () {
      expect(
        validateLadder(
          grace: 15,
          half: 91,
          absent: 181,
          slabs: const [
            FineSlab(uptoMin: 30, fine: '29.00'),
            FineSlab(uptoMin: 45, fine: '0.00'),
            FineSlab(uptoMin: 90, fine: '100.00'),
          ],
        ),
        isNotNull,
      );
    });
    test('R6 non-canonical money is rejected', () {
      expect(
        validateLadder(
          grace: 15,
          half: 91,
          absent: 181,
          slabs: const [FineSlab(uptoMin: 90, fine: '29')],
        ),
        isNotNull,
      );
    });
    test('R7 fine over cap', () {
      expect(
        validateLadder(
          grace: 15,
          half: 91,
          absent: 181,
          slabs: const [FineSlab(uptoMin: 90, fine: '100001.00')],
        ),
        isNotNull,
      );
    });
  });

  group('canonicalMoney', () {
    test('canonicalizes / trims', () {
      expect(canonicalMoney('29'), '29.00');
      expect(canonicalMoney('29.5'), '29.50');
      expect(canonicalMoney('29.'), '29.00');
      expect(canonicalMoney('0'), '0.00');
      expect(canonicalMoney(' 100.00 '), '100.00');
    });
    test('rejects junk', () {
      expect(canonicalMoney(''), isNull);
      expect(canonicalMoney('abc'), isNull);
      expect(canonicalMoney('-5'), isNull);
      expect(canonicalMoney('1.2.3'), isNull);
    });
    test('kMoneyRe matches only canonical forms', () {
      expect(kMoneyRe.hasMatch('0.00'), isTrue);
      expect(kMoneyRe.hasMatch('29.00'), isTrue);
      expect(kMoneyRe.hasMatch('99999999.99'), isTrue);
      expect(kMoneyRe.hasMatch('29'), isFalse);
      expect(kMoneyRe.hasMatch('029.00'), isFalse);
      expect(kMoneyRe.hasMatch('0'), isFalse);
      expect(kMoneyRe.hasMatch('29.005'), isFalse);
    });
  });
}
