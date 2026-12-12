import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/models/customer.dart';

/// Guards the "hide the AI-score chip for unscored leads" polish (the "✦ 0" that
/// showed on every fresh lead): the score chip/stat keys off `hasScore`, which is
/// true ONLY for a meaningful score (>0). A fresh lead defaults to 0 (AI scoring
/// ships later), so 0/null must read as "no score".
void main() {
  Customer withScore(int? score) => Customer(id: 'x', name: 'n', score: score);

  group('Customer.hasScore', () {
    test('null score → false', () => expect(withScore(null).hasScore, isFalse));
    test(
      'zero score → false (fresh / unscored lead)',
      () => expect(withScore(0).hasScore, isFalse),
    );
    test('positive score → true', () {
      expect(withScore(1).hasScore, isTrue);
      expect(withScore(87).hasScore, isTrue);
    });
  });
}
