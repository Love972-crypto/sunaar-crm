import 'package:flutter/material.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/call_log_bridge.dart';
import '../services/office_sim_pref.dart';
import '../services/settings_api.dart';
import 'app_side_sheet.dart';

/// Opens the shared office-SIM picker in the keyboard-safe Clay form host.
/// Returns the chosen [SimInfo], or null on scrim/back/ESC dismissal.
Future<SimInfo?> showOfficeSimPicker({
  required BuildContext context,
  required List<SimInfo> sims,
  required String? currentFingerprint,
}) => showAppFormDialog<SimInfo>(
  context,
  child: OfficeSimSheet(sims: sims, currentFingerprint: currentFingerprint),
);

/// Bounded radio-list content for [showOfficeSimPicker]. Shared by the Settings
/// "Office SIM" row and the Call-logs auto-prompt so copy and behavior stay identical.
class OfficeSimSheet extends StatelessWidget {
  const OfficeSimSheet({
    super.key,
    required this.sims,
    required this.currentFingerprint,
  });

  final List<SimInfo> sims;
  final String? currentFingerprint;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xl,
            AppSpacing.lg,
            AppSpacing.xl,
            AppSpacing.sm,
          ),
          child: Text(
            'Choose your office SIM',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xl,
            0,
            AppSpacing.xl,
            AppSpacing.md,
          ),
          child: Text(
            'Only this SIM’s calls and recordings are tracked. Personal-SIM calls stay on your phone.',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
        ),
        Flexible(
          fit: FlexFit.loose,
          child: sims.isEmpty
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.xl,
                    0,
                    AppSpacing.xl,
                    AppSpacing.lg,
                  ),
                  child: Text(
                    'No SIMs detected.',
                    style: TextStyle(color: colors.textSecondary, fontSize: 13),
                  ),
                )
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: sims.length,
                  itemBuilder: (context, index) {
                    final sim = sims[index];
                    return ListTile(
                      leading: Icon(
                        sim.fingerprint == currentFingerprint
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        color: sim.fingerprint == currentFingerprint
                            ? AppColors.primary
                            : colors.textSecondary,
                      ),
                      title: Text(
                        sim.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: Text(
                        'SIM slot ${sim.slotIndex + 1}',
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                      onTap: () => Navigator.of(context).pop(sim),
                    );
                  },
                ),
        ),
        const SizedBox(height: AppSpacing.md),
      ],
    );
  }
}

/// Shared "pick the office SIM" action used by BOTH the Settings row and the Call-logs prompt,
/// so the two can never diverge on copy or behaviour. Re-enumerates the active SIMs (one may
/// have been inserted/removed), shows [OfficeSimSheet], persists the pick, and mirrors it to the
/// backend (best-effort) for the admin Sync-Health view. Returns the saved [OfficeSimSelection],
/// or null if the agent dismissed the sheet, there are no SIMs, or the SIM list could not be read.
///
/// The caller owns its own post-save UI — a success snackbar plus a reload / setState — since
/// that part legitimately differs per page. Only the no-SIMs / read-error feedback (identical on
/// both pages) is shown here. [fallbackSims] is used when the fresh enumeration throws, so a
/// transient platform error doesn't wrongly report "no SIMs" when the list is already known.
Future<OfficeSimSelection?> pickAndSaveOfficeSim({
  required BuildContext context,
  required CallLogBridge bridge,
  required OfficeSimPref pref,
  required SettingsApi settingsApi,
  List<SimInfo> fallbackSims = const [],
}) async {
  List<SimInfo> sims;
  var readFailed = false;
  try {
    sims = await bridge.listSims();
  } catch (_) {
    sims = fallbackSims; // transient native error → reuse the last-known list
    readFailed = true;
  }
  if (!context.mounted) return null;
  if (sims.isEmpty) {
    AppSnack.info(
      context,
      readFailed
          ? 'Could not read the SIM list just now. Please try again.'
          : 'No SIMs detected. Grant phone permission, then try again.',
      title: 'Office SIM',
    );
    return null;
  }
  final current = await pref.load();
  if (!context.mounted) return null;
  final picked = await showOfficeSimPicker(
    context: context,
    sims: sims,
    currentFingerprint: current?.fingerprint,
  );
  if (picked == null) return null;
  final selection = OfficeSimSelection.fromSim(picked);
  await pref.save(selection);
  try {
    await settingsApi.updateOfficeSim(
      label: selection.label,
      status: OfficeSimState.selectedPresent.backendStatus,
    );
  } catch (_) {
    // best-effort — the scheduler re-pushes the status on its next run
  }
  return selection;
}
