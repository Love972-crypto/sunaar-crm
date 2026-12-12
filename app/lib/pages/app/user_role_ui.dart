import 'package:flutter/material.dart';

import '../../widgets/app_chip.dart';

/// Shared role → colour/label, a readable "pending" amber, and an initials helper —
/// so the user list, form, and detail render role chips + avatars identically
/// (uniform components).

/// Roles an admin can ASSIGN. super_admin is the tenant owner (seeded, never handed
/// out); 'admin' is additionally super_admin-only (the form gates it by caller role).
const List<String> kAssignableRoles = ['admin', 'manager', 'user'];

/// Darker amber for the "Pending" badge — AppColors.warning (#F9CF58) is a pale
/// accent that's illegible as text, so badges use this readable tone instead.
const Color kPendingColor = Color(0xFFB7791F);

String roleLabelOf(String role) {
  switch (role) {
    case 'super_admin':
      return 'Super admin';
    case 'admin':
      return 'Admin';
    case 'manager':
      return 'Manager';
    case 'user':
      return 'User';
    default:
      return role
          .split('_')
          .map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1))
          .join(' ');
  }
}

/// Two-letter initials from a name ('Ravi Kumar' → 'RK'), for avatars.
String initialsOf(String name) {
  final parts = name
      .trim()
      .split(RegExp(r'\s+'))
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty) return 'U';
  if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
  return (parts.first.substring(0, 1) + parts.last.substring(0, 1))
      .toUpperCase();
}

/// A colour-coded role pill (e.g. 'Admin', 'Manager').
class RoleChip extends StatelessWidget {
  const RoleChip({super.key, required this.role});
  final String role;

  @override
  Widget build(BuildContext context) {
    final (variant, icon) = switch (role) {
      'super_admin' => (AppChipVariant.info, Icons.workspace_premium_outlined),
      'admin' => (AppChipVariant.info, Icons.admin_panel_settings_outlined),
      'manager' => (AppChipVariant.info, Icons.supervisor_account_outlined),
      _ => (AppChipVariant.neutral, Icons.person_outline_rounded),
    };
    return AppChip(label: roleLabelOf(role), variant: variant, icon: icon);
  }
}
