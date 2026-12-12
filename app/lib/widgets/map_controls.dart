import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../core/hrms_clay.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/location_service.dart';

/// Shared overlay controls for EVERY GoogleMap in the app (BranchMap, MovementTrailMap,
/// MovementLiveMap): a map-type switcher (Normal / Satellite / Hybrid / Terrain) and a "recenter on
/// me" button. Stateless — the host [State] owns the [MapType] + spinner flags via [MapControlsMixin].
/// Positioned top-right, themed with `context.colors`. No new package/key/permission: `mapType` is
/// built into `google_maps_flutter`, and location reuses the existing [LocationService].
class MapControls extends StatelessWidget {
  const MapControls({
    super.key,
    required this.mapType,
    required this.onMapTypeChanged,
    this.onMyLocation,
    this.locating = false,
    this.following,
    this.onFollowToggle,
    this.onShowAll,
  });

  final MapType mapType;
  final ValueChanged<MapType> onMapTypeChanged;

  /// null → hide the my-location button (a context where a viewer fix is meaningless).
  final Future<void> Function()? onMyLocation;
  final bool locating;
  final bool? following;
  final VoidCallback? onFollowToggle;
  final VoidCallback? onShowAll;

  static const List<(MapType, String, IconData)> _types = [
    (MapType.normal, 'Map', Icons.map_outlined),
    (MapType.satellite, 'Satellite', Icons.satellite_alt_outlined),
    (MapType.hybrid, 'Hybrid', Icons.layers_outlined),
    (MapType.terrain, 'Terrain', Icons.terrain_outlined),
  ];

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: AppSpacing.sm,
      right: AppSpacing.sm,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          PopupMenuButton<MapType>(
            tooltip: 'Map type',
            initialValue: mapType,
            onSelected: onMapTypeChanged,
            position: PopupMenuPosition.under,
            itemBuilder: (menuContext) {
              final menuColors = menuContext.colors;
              final selectedInk = menuContext.isHrmsClay
                  ? menuContext.hrmsClay.semanticInk(
                      AppColors.primary,
                      background: menuColors.surface,
                    )
                  : AppColors.primary;
              return [
                for (final (t, label, icon) in _types)
                  PopupMenuItem<MapType>(
                    value: t,
                    child: Row(
                      children: [
                        Icon(
                          icon,
                          size: 18,
                          color: t == mapType
                              ? selectedInk
                              : menuColors.textSecondary,
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Text(label),
                        if (t == mapType) ...[
                          const SizedBox(width: AppSpacing.md),
                          Icon(
                            Icons.check_rounded,
                            size: 16,
                            color: selectedInk,
                          ),
                        ],
                      ],
                    ),
                  ),
              ];
            },
            child: Semantics(
              button: true,
              label: 'Choose map type',
              child: _box(context, const Icon(Icons.layers_outlined, size: 20)),
            ),
          ),
          if (following != null && onFollowToggle != null) ...[
            const SizedBox(height: AppSpacing.sm),
            _action(
              context,
              label: following! ? 'Pause route follow' : 'Follow employee',
              icon: following!
                  ? Icons.gps_fixed_rounded
                  : Icons.gps_not_fixed_rounded,
              onTap: onFollowToggle!,
              toggled: following,
            ),
          ],
          if (onShowAll != null) ...[
            const SizedBox(height: AppSpacing.sm),
            _action(
              context,
              label: 'Show all employees',
              icon: Icons.zoom_out_map_rounded,
              onTap: onShowAll!,
            ),
          ],
          if (onMyLocation != null) ...[
            const SizedBox(height: AppSpacing.sm),
            _action(
              context,
              label: locating ? 'Locating…' : 'Recenter on my location',
              icon: Icons.my_location_rounded,
              onTap: locating ? null : onMyLocation!,
              loading: locating,
            ),
          ],
        ],
      ),
    );
  }

  Widget _action(
    BuildContext context, {
    required String label,
    required IconData icon,
    required VoidCallback? onTap,
    bool? toggled,
    bool loading = false,
  }) {
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        toggled: toggled,
        enabled: onTap != null,
        child: _Tappable(
          onTap: onTap,
          child: _box(
            context,
            loading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.primary,
                    ),
                  )
                : Icon(icon, size: 20),
            active: toggled == true,
          ),
        ),
      ),
    );
  }

  Widget _box(BuildContext context, Widget child, {bool active = false}) {
    final colors = context.colors;
    return Container(
      width: 48,
      height: 48,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: active
            ? Color.alphaBlend(
                AppColors.primary.withValues(alpha: 0.12),
                colors.surface,
              )
            : colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          color: active ? AppColors.primary : colors.softBorder,
        ),
        boxShadow: AppShadow.sm,
      ),
      child: IconTheme.merge(
        data: IconThemeData(color: colors.textPrimary),
        child: child,
      ),
    );
  }
}

class _Tappable extends StatelessWidget {
  const _Tappable({required this.child, this.onTap});
  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: onTap,
        child: child,
      ),
    );
  }
}

/// State-side helper for any map widget that hosts [MapControls]: owns the [mapType], the [locating]
/// spinner, and the [locationGranted] flag (for the blue dot). Reused by all three maps so the behaviour
/// can never drift between them.
mixin MapControlsMixin<T extends StatefulWidget> on State<T> {
  MapType mapType = MapType.normal;
  bool locating = false;
  bool locationGranted = false;

  /// One "precise location is off" nudge per app session (shared across every map) — the warning is
  /// about a device-level setting, so repeating it on each recenter tap is just noise.
  static bool _approximateNudged = false;

  /// One "this recenter is approximate" note per app session for READ-ONLY maps — same
  /// quiet-when-healthy reasoning as [_approximateNudged].
  static bool _coarseRecenterNudged = false;

  /// Each host map exposes its own controller here.
  GoogleMapController? get mapController;

  /// Call from `onMapCreated` (NOT initState — it must not run under `debugDisableMap` / a headless
  /// test, and must not probe permission merely from building the tree). Lights the blue dot if the
  /// permission is already granted (e.g. the attendance flow granted it earlier).
  Future<void> syncLocationPermission() async {
    final ok = await const LocationService().hasPermission();
    if (!mounted || ok == locationGranted) return;
    setState(() => locationGranted = ok);
  }

  void setMapType(MapType t) {
    if (t == mapType || !mounted) return;
    setState(() => mapType = t);
  }

  /// A fix rougher than this (metres) is a coarse Wi-Fi/IP blend — typical on a
  /// desktop browser with no GPS chip, routinely kilometres off. Good enough to
  /// glance at on the map, never good enough to PLACE a pin (a branch location
  /// set from one would silently corrupt the geofence for every employee).
  static const double pickAccuracyMaxM = 200;

  /// "Recenter on me": permission-aware fix → animate the camera to it. [alsoPick] lets the branch PICK
  /// map drop its pin at the current spot — only when the fix is precise enough; a coarse fix moves the
  /// CAMERA but keeps the pin and says so. Quiet + non-throwing — a null fix shows a soft info snack.
  Future<void> goToMyLocation({void Function(LatLng here)? alsoPick}) async {
    if (locating) return;
    setState(() => locating = true);
    const service = LocationService();
    final pos = await service.tryCurrentFix();
    if (!mounted) return;
    setState(() {
      locating = false;
      if (pos != null) locationGranted = true;
    });
    if (pos == null) {
      AppSnack.info(
        context,
        'Location unavailable — turn on location and try again.',
      );
      return;
    }
    final here = LatLng(pos.latitude, pos.longitude);
    await mapController?.animateCamera(CameraUpdate.newLatLngZoom(here, 16));
    // Fail CLOSED on the unknown-accuracy sentinels too (Android 0.0 seed fix,
    // iOS -1, NaN): a fix that cannot vouch for its own accuracy must never
    // place a pin either.
    final unreliable = !pos.accuracy.isFinite || pos.accuracy <= 0;
    final coarseFix = unreliable || pos.accuracy > pickAccuracyMaxM;
    if (coarseFix && alsoPick != null) {
      if (!mounted) return;
      // Android 12+ "Approximate only" is the one coarse case the USER can fix
      // (the OS blurs every fix to ~city scale) — give that remedy, not the
      // generic one. false on web/desktop and when precise is already on.
      final approximateOnly = await service.isApproximateOnly();
      if (!mounted) return;
      if (approximateOnly) {
        AppSnack.warning(
          context,
          'Only approximate location is on, so this fix can be off by a few '
          'km — the pin was not moved. Turn on "Use precise location" for '
          'this app in your phone settings, then try again.',
          title: 'Approximate location',
        );
      } else {
        final amount = unreliable
            ? null
            : (pos.accuracy >= 1000
                  ? '${(pos.accuracy / 1000).toStringAsFixed(1)} km'
                  : '${pos.accuracy.round()} m');
        AppSnack.warning(
          context,
          amount == null
              ? 'This device could not report how accurate its location is, '
                    'so the pin was not moved. Zoom in and tap the exact spot.'
              : 'This device only knows its location to about ±$amount, so '
                    'the pin was not moved. Zoom in and tap the exact spot, '
                    'or set it from a phone with GPS.',
          title: 'Approximate location',
        );
      }
      return;
    }
    if (coarseFix) {
      // Read-only recenter (no pin at stake): the camera moved to a rough
      // guess — say so once per session, quietly, instead of presenting a
      // wrong place with confidence.
      if (mounted && !_coarseRecenterNudged) {
        _coarseRecenterNudged = true;
        final amount = unreliable
            ? null
            : (pos.accuracy >= 1000
                  ? '${(pos.accuracy / 1000).toStringAsFixed(1)} km'
                  : '${pos.accuracy.round()} m');
        AppSnack.info(
          context,
          amount == null
              ? 'Your location is approximate on this device — it locates by '
                    'network, not GPS.'
              : 'Your location is approximate on this device (±$amount) — it '
                    'locates by network, not GPS.',
        );
      }
      return;
    }
    alsoPick?.call(here);
    // Android 12+: if only "Approximate" location was granted, the OS blurs the fix to ~city scale
    // (several km) regardless of what we request — the classic cause of a recenter landing far off.
    // We can't override it in code, so quietly guide the user to enable precise location. Fires only
    // when it is actually reduced (stays silent when precise), per the quiet-when-healthy rule.
    final approximate = await service.isApproximateOnly();
    if (approximate && mounted && !_approximateNudged) {
      _approximateNudged = true;
      AppSnack.warning(
        context,
        'Only approximate location is on, so this can be off by a few km. Turn on '
        '"Use precise location" for this app in your phone settings.',
      );
    }
  }
}
