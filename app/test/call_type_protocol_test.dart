import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/models/call_log_entry.dart';

void main() {
  test('server call types parse exactly and future values stay unknown', () {
    const expected = {
      'incoming': CallType.incoming,
      'outgoing': CallType.outgoing,
      'missed': CallType.missed,
      'rejected': CallType.rejected,
      'blocked': CallType.blocked,
      'voicemail': CallType.voicemail,
      'unknown': CallType.unknown,
    };

    for (final entry in expected.entries) {
      expect(CallType.parse(entry.key), entry.value);
    }
    expect(CallType.parse('future-oem-type'), CallType.unknown);
    expect(CallType.parse(null), CallType.unknown);
  });

  test('customer call model keeps employee identity from the API', () {
    final call = CallLogEntry.fromJson({
      'id': '11111111-1111-4111-8111-111111111111',
      'call_type': 'rejected',
      'occurred_at': '2026-07-11T10:00:00Z',
      'duration_seconds': 0,
      'is_important': false,
      'note_count': 0,
      'agent_name': 'Rina Sharma',
      'agent_emp_code': 'EMP-0421',
      'agent_branch_name': 'Gurugram',
    });

    expect(call.callType, CallType.rejected);
    expect(call.agentName, 'Rina Sharma');
    expect(call.agentEmpCode, 'EMP-0421');
    expect(call.agentBranchName, 'Gurugram');
  });
}
