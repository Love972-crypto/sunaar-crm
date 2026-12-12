import 'package:flutter/material.dart';

import '../../models/branch.dart';
import '../../models/customer.dart';
import '../../models/department.dart';
import '../../models/designation.dart';
import '../../models/managed_user.dart';
import '../../models/shift.dart';
import '../../widgets/anv_side_sheet.dart';
import '../../widgets/app_side_sheet.dart';
import 'branch_detail_page.dart';
import 'branch_form_page.dart';
import 'customer_detail_page.dart';
import 'department_form_page.dart';
import 'designation_form_page.dart';
import 'shift_form_page.dart';
import 'import_history_page.dart';
import 'lead_form_page.dart';
import 'movement_detail_page.dart';
import 'user_detail_page.dart';
import 'user_form_page.dart';

/// Right side-sheet openers. The pages stay route-capable (deep links) AND
/// sheet-capable; these wrap them in [showAppSideSheet] for in-app navigation.
/// Each resolves true when something changed, so the caller can refresh.

/// Add-lead form as a side-sheet. Resolves true if a lead was saved. Optional
/// [seedPhone]/[seedName] prefill the form (e.g. "Add as lead" from a call log).
Future<bool?> openAddLeadSheet(
  BuildContext context, {
  String? seedPhone,
  String? seedName,
}) => showAppSideSheet<bool>(
  context,
  child: LeadFormPage(inSheet: true, seedPhone: seedPhone, seedName: seedName),
);

/// Edit-lead form as a side-sheet (pre-filled from [c]). True if saved.
/// Opened OVER the detail sheet → transparent scrim so the two don't stack into
/// a double-dim (the detail sheet's own scrim already dims the page behind).
Future<bool?> openEditLeadSheet(BuildContext context, Customer c) =>
    showAppSideSheet<bool>(
      context,
      barrierColor: Colors.transparent,
      child: LeadFormPage(initial: c, inSheet: true),
    );

/// Customer detail (360° profile) as a side-sheet. [onChanged] fires the instant
/// an in-sheet edit / task succeeds, so the opener can refresh immediately
/// (robust to closing via scrim / back / ESC, which drop the popped value).
Future<bool?> openCustomerSheet(
  BuildContext context,
  String id, {
  VoidCallback? onChanged,
}) => showAppSideSheet<bool>(
  context,
  child: CustomerDetailPage(id: id, inSheet: true, onChanged: onChanged),
);

/// Import history as a right side-sheet (like Add lead). The caller refreshes the
/// inbox on close — an Undo / "Delete + leads" inside it may have removed leads.
Future<void> openImportHistorySheet(BuildContext context) =>
    showAppSideSheet<void>(
      context,
      child: const ImportHistoryPage(inSheet: true),
    );

/// Add-branch form as a side-sheet. Resolves true if a branch was saved.
Future<bool?> openAddBranchSheet(BuildContext context) =>
    showAppSideSheet<bool>(context, child: const BranchFormPage(inSheet: true));

/// Edit-branch form as a side-sheet (pre-filled from [b]). Opened OVER the detail
/// sheet → transparent scrim so the two don't stack into a double-dim.
Future<bool?> openEditBranchSheet(BuildContext context, Branch b) =>
    showAppSideSheet<bool>(
      context,
      barrierColor: Colors.transparent,
      child: BranchFormPage(initial: b, inSheet: true),
    );

/// Branch detail as a side-sheet. [onChanged] fires the instant an in-sheet edit /
/// deactivate succeeds, so the branch list can refresh immediately (robust to
/// closing via scrim / back / ESC, which drop the popped value).
Future<bool?> openBranchSheet(
  BuildContext context,
  String id, {
  VoidCallback? onChanged,
}) => showAppSideSheet<bool>(
  context,
  child: BranchDetailPage(id: id, inSheet: true, onChanged: onChanged),
);

/// Movement detail (request + live trail + timeline) as a right side-sheet — a row tap on the reports /
/// live boards opens this instead of navigating. [onChanged] fires the instant an in-sheet action
/// (start / complete / force-stop / review) succeeds, so the board refreshes. The /:id route stays a
/// full page for deep links.
Future<bool?> openMovementSheet(
  BuildContext context,
  String id, {
  VoidCallback? onChanged,
}) => showAppSideSheet<bool>(
  context,
  child: MovementDetailPage(id: id, inSheet: true, onChanged: onChanged),
);

/// Invite-user form as a side-sheet. Resolves true if a user was invited.
Future<bool?> openInviteUserSheet(BuildContext context) =>
    showAppSideSheet<bool>(context, child: const UserFormPage(inSheet: true));

/// Edit-user form as a side-sheet (pre-filled from [u]). Opened OVER the detail
/// sheet → transparent scrim so the two don't stack into a double-dim.
Future<bool?> openEditUserSheet(BuildContext context, ManagedUser u) =>
    showAppSideSheet<bool>(
      context,
      barrierColor: Colors.transparent,
      child: UserFormPage(initial: u, inSheet: true),
    );

/// User detail as a side-sheet. [onChanged] fires the instant an in-sheet edit /
/// deactivate / resend succeeds, so the user list can refresh immediately (robust
/// to closing via scrim / back / ESC, which drop the popped value).
Future<bool?> openUserSheet(
  BuildContext context,
  String id, {
  VoidCallback? onChanged,
}) => showAppSideSheet<bool>(
  context,
  child: UserDetailPage(id: id, inSheet: true, onChanged: onChanged),
);

// ── Department & designation forms — the four ADOPTED openers (`D-371`) ──────
//
// These use [showAnvDialog], not `showAppFormDialog`, because that is what the
// ten approved frames draw: `Sheet - Add department` and `Sheet - Add
// designation` are **520 wide with radius 16 on four corners** at Desktop 1280
// AND Tablet 834 — a centred card — and full-height with a grab handle at
// Mobile 390. `showAnvDialog` is exactly that pair; `showAppFormDialog` stays a
// margined centred card at every width, so it was right above 600 and wrong
// below it. The family NAME says "Sheet" and the geometry says dialog; the
// geometry is what was measured (`D-370`).

/// Add-department form. Resolves true if a department was saved.
Future<bool?> openAddDepartmentSheet(BuildContext context) =>
    showAnvDialog<bool>(context, child: const DepartmentFormPage());

/// Edit-department form, pre-filled from [d]. True if saved.
Future<bool?> openEditDepartmentSheet(BuildContext context, Department d) =>
    showAnvDialog<bool>(context, child: DepartmentFormPage(initial: d));

/// Add-designation form. Resolves true if a designation was saved.
Future<bool?> openAddDesignationSheet(BuildContext context) =>
    showAnvDialog<bool>(context, child: const DesignationFormPage());

/// Edit-designation form, pre-filled from [g]. True if saved.
Future<bool?> openEditDesignationSheet(BuildContext context, Designation g) =>
    showAnvDialog<bool>(context, child: DesignationFormPage(initial: g));

/// Add-shift form as a side-sheet. Resolves true if a shift was saved.
Future<bool?> openAddShiftSheet(BuildContext context) =>
    showAppSideSheet<bool>(context, child: const ShiftFormPage(inSheet: true));

/// Edit-shift form as a side-sheet (pre-filled from [s]).
Future<bool?> openEditShiftSheet(BuildContext context, Shift s) =>
    showAppSideSheet<bool>(
      context,
      child: ShiftFormPage(initial: s, inSheet: true),
    );
