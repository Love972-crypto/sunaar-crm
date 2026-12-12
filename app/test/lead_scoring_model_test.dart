import 'package:flutter_test/flutter_test.dart';
import 'package:anvatrix_crm/models/customer.dart';

// D166 — verifies the app reads the NEW rule-based score (customers.score_computed) and
// surfaces its breakdown, NOT the legacy human-editable score_current column.
void main() {
  group('D166 lead scoring — Customer model', () {
    test(
      'reads the rule-based score from score_computed (ignores score_current)',
      () {
        final c = Customer.fromJson({
          'id': 'c1',
          'name': 'Asha',
          'score_current':
              0, // legacy / human column — must NOT drive the displayed score
          'score_computed': 72,
          'score_breakdown': {
            'version': 'v1',
            'total': 72,
            'components': {
              'source': {'value': 'referral', 'points': 25},
              'recency': {'days_since_contact': 2, 'points': 25},
              'calls': {'count': 1, 'points': 12},
              'stage': {'value': 'lead', 'points': 10},
            },
          },
        });
        expect(c.score, 72);
        expect(c.hasScore, isTrue);
      },
    );

    test(
      'scoreReasons lists components highest-points first with friendly labels',
      () {
        final c = Customer.fromJson({
          'id': 'c2',
          'name': 'B',
          'score_computed': 50,
          'score_breakdown': {
            'components': {
              'source': {'value': 'manual', 'points': 10},
              'recency': {'points': 25},
              'calls': {'points': 5},
              'stage': {'points': 10},
            },
          },
        });
        final reasons = c.scoreReasons;
        expect(reasons, isNotEmpty);
        expect(reasons.first.value, 25); // highest first
        expect(reasons.first.key, 'Recent contact');
      },
    );

    test(
      'hasScore is false and reasons empty when unscored (sweeper not run yet)',
      () {
        final c = Customer.fromJson({
          'id': 'c3',
          'name': 'C',
          'score_computed': 0,
        });
        expect(c.hasScore, isFalse);
        expect(c.scoreReasons, isEmpty);
      },
    );
  });
}
