import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/user_api.dart';

void main() {
  test('deactivation response retains the non-blocking asset warning', () {
    final result = UserStatusUpdateResult.fromJson({
      'user': {
        'id': '11111111-1111-1111-1111-111111111111',
        'name': 'Asha Rao',
        'role': 'user',
        'is_active': false,
      },
      'warnings': {
        'outstanding_assets': {
          'code': 'outstanding_return_required_assets',
          'count': 2,
          'blocking': false,
          'check_completed': true,
        },
      },
    });

    expect(result.user.isActive, isFalse);
    expect(result.assetWarning?.code, 'outstanding_return_required_assets');
    expect(result.assetWarning?.count, 2);
    expect(result.assetWarning?.blocking, isFalse);
    expect(result.assetWarning?.checkCompleted, isTrue);
  });

  test('ordinary status response has no synthetic asset warning', () {
    final result = UserStatusUpdateResult.fromJson({
      'user': {
        'id': '11111111-1111-1111-1111-111111111111',
        'name': 'Asha Rao',
        'role': 'user',
        'is_active': true,
      },
    });

    expect(result.user.isActive, isTrue);
    expect(result.assetWarning, isNull);
  });
}
