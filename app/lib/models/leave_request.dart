/// A leave request (Day 63) — the GET /v1/leave/requests + GET /requests/:id row.
///
/// `total_days` is NUMERIC(5,2); node-pg serialises NUMERIC as a STRING ('0.50'), so it MUST be
/// parsed through [leaveNum] — an `int`-cast or `as num` would turn a 0.5 half-day into 0 and the
/// row would read "0 days".
double leaveNum(dynamic v) =>
    v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0.0;

class LeaveRequest {
  const LeaveRequest({
    required this.id,
    required this.userId,
    required this.leaveTypeId,
    required this.leaveTypeKey,
    required this.leaveTypeName,
    required this.status,
    required this.totalDays,
    required this.fromDate,
    required this.toDate,
    required this.isHalfDay,
    this.halfDaySession,
    this.reason,
    this.rejectedReason,
    this.approvedByUserId,
    this.approvedAt,
    this.createdAt,
    this.employeeName,
    this.employeeCode,
    this.branchName,
    this.departmentName,
    this.designationName,
  });

  final String id;
  final String userId;
  final String leaveTypeId;
  final String leaveTypeKey; // EL/CL/SL/ML/PtL
  final String leaveTypeName;
  final String status; // pending | approved | rejected | cancelled | withdrawn
  final double totalDays;
  final String fromDate; // YYYY-MM-DD
  final String toDate; // YYYY-MM-DD
  final bool isHalfDay;
  final String? halfDaySession; // AM | PM
  final String? reason;
  final String? rejectedReason;
  final String? approvedByUserId;
  final DateTime? approvedAt;
  final DateTime? createdAt;
  final String? employeeName;
  final String? employeeCode;
  final String? branchName;
  final String? departmentName;
  final String? designationName;

  bool get isPending => status == 'pending';
  bool get isApproved => status == 'approved';
  bool get isTerminal => status != 'pending';

  factory LeaveRequest.fromJson(Map<String, dynamic> j) => LeaveRequest(
    id: j['id'].toString(),
    userId: (j['user_id'] ?? '').toString(),
    leaveTypeId: (j['leave_type_id'] ?? '').toString(),
    leaveTypeKey: (j['leave_type_key'] ?? '').toString(),
    leaveTypeName: (j['leave_type_name'] ?? j['leave_type_key'] ?? 'Leave')
        .toString(),
    status: (j['status'] ?? 'pending').toString(),
    totalDays: leaveNum(j['total_days']),
    fromDate: (j['from_date'] ?? '').toString(),
    toDate: (j['to_date'] ?? '').toString(),
    isHalfDay: j['is_half_day'] == true,
    halfDaySession: j['half_day_session']?.toString(),
    reason: j['reason']?.toString(),
    rejectedReason: j['rejected_reason']?.toString(),
    approvedByUserId: j['approved_by_user_id']?.toString(),
    approvedAt: j['approved_at'] != null
        ? DateTime.tryParse(j['approved_at'].toString())
        : null,
    createdAt: j['created_at'] != null
        ? DateTime.tryParse(j['created_at'].toString())
        : null,
    employeeName: j['employee_name']?.toString(),
    employeeCode: j['employee_code']?.toString(),
    branchName: j['branch_name']?.toString(),
    departmentName: j['department_name']?.toString(),
    designationName: j['designation_name']?.toString(),
  );
}
