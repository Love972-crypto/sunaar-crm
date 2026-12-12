/// A CRM user, mirroring the backend `publicUser` shape (src/routes/auth.js).
/// Only the fields the client actually needs are modelled; extras are ignored.
class AppUser {
  final String id;
  final String tenantId;
  final String? branchId;
  final String role;
  final String name;
  final String? email;
  final String? mobile;
  final String? avatarUrl; // profile photo (R2 public URL) or null
  final bool isCrmUser;
  // Office-SIM-only call tracking: a privacy-safe MIRROR of the agent's choice
  // (display label + current state). The device-side filter is authoritative;
  // these drive the "Tracking: …" indicator + the admin Sync-Health status.
  // Never a raw hardware id.
  final String? officeSimLabel;
  final String? officeSimStatus;

  const AppUser({
    required this.id,
    required this.tenantId,
    this.branchId,
    required this.role,
    required this.name,
    this.email,
    this.mobile,
    this.avatarUrl,
    this.isCrmUser = false,
    this.officeSimLabel,
    this.officeSimStatus,
  });

  factory AppUser.fromJson(Map<String, dynamic> json) {
    final avatar = (json['avatar_url'] as String?)?.trim();
    return AppUser(
      id: json['id'] as String,
      tenantId: json['tenant_id'] as String,
      branchId: json['branch_id'] as String?,
      role: (json['role'] ?? 'user').toString(),
      name: (json['name'] ?? '').toString(),
      email: json['email'] as String?,
      mobile: json['mobile'] as String?,
      avatarUrl: (avatar == null || avatar.isEmpty) ? null : avatar,
      isCrmUser: json['is_crm_user'] == true,
      officeSimLabel: (json['office_sim_label'] as String?)?.trim(),
      officeSimStatus: (json['office_sim_status'] as String?)?.trim(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'tenant_id': tenantId,
        'branch_id': branchId,
        'role': role,
        'name': name,
        'email': email,
        'mobile': mobile,
        'avatar_url': avatarUrl,
        'is_crm_user': isCrmUser,
        'office_sim_label': officeSimLabel,
        'office_sim_status': officeSimStatus,
      };
}
