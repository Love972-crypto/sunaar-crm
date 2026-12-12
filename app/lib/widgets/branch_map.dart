import 'dart:math' as math;

import 'package:flutter/foundation.dart' show Factory, kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../core/theme.dart';
import 'map_controls.dart';

/// A Google Map of a branch location + its geofence circle, built on the official
/// `google_maps_flutter` widget. Two modes:
///   • READ-ONLY (detail page): [onPick] = null → shows the marker + geofence.
///   • PICK (branch form): [onPick] != null → tapping the map sets the location;
///     the geofence circle live-updates with [radiusM].
///
/// Degrades cleanly: with no lat/lng it centers on India and shows a hint instead
/// of a blank box (no blank screens). Needs the Maps key wired
/// (web/index.html + android local.properties) to render real tiles.
class BranchMap extends StatefulWidget {
  const BranchMap({
    super.key,
    required this.latitude,
    required this.longitude,
    required this.radiusM,
    this.height = 220,
    this.onPick,
  });

  final double? latitude;
  final double? longitude;
  final int radiusM;
  final double height;
  final void Function(double lat, double lng)? onPick;

  /// Test seam: a real [GoogleMap] needs a platform view that `flutter test` can't
  /// provide. Render tests set this true → a lightweight placeholder renders instead,
  /// so the surrounding form/detail still render-verify without the map crashing.
  static bool debugDisableMap = false;

  @override
  State<BranchMap> createState() => _BranchMapState();
}

class _BranchMapState extends State<BranchMap>
    with MapControlsMixin<BranchMap> {
  @override
  GoogleMapController? get mapController => _controller;
  GoogleMapController? _controller;

  // Center of India — the fallback view before a location is chosen.
  static const LatLng _india = LatLng(20.5937, 78.9629);

  LatLng? get _point => (widget.latitude != null && widget.longitude != null)
      ? LatLng(widget.latitude!, widget.longitude!)
      : null;

  @override
  void didUpdateWidget(covariant BranchMap old) {
    super.didUpdateWidget(old);
    // Recenter when the point changes from OUTSIDE (manual lat/lng typing OR a
    // search pick). A map tap already lands in view, so this mainly serves those.
    final p = _point;
    final moved =
        old.latitude != widget.latitude || old.longitude != widget.longitude;
    if (_controller == null || !moved) return;
    if (p == null) {
      _controller!.animateCamera(
        CameraUpdate.newLatLngZoom(_india, 4),
      ); // cleared
    } else if (old.latitude == null || old.longitude == null) {
      // First point (search pick / prefill) → zoom to FIT the geofence circle.
      _controller!.animateCamera(
        CameraUpdate.newLatLngZoom(
          p,
          _zoomForRadius(widget.latitude, widget.radiusM),
        ),
      );
    } else {
      // Nudging an existing point (typed coords) → move only, keep the current zoom
      // (re-zooming on every keystroke reads as a twitchy map — no UI jitter).
      _controller!.animateCamera(CameraUpdate.newLatLng(p));
    }
  }

  @override
  void dispose() {
    final controller = _controller;
    _controller = null;
    // The web plugin can assert during hot-restart if dispose runs before its
    // platform view finishes buildView(); skipping web dispose avoids that dev crash.
    if (!kIsWeb) {
      controller?.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = _point;
    final pickable = widget.onPick != null;
    return SizedBox(
      height: widget.height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Stack(
          children: [
            if (BranchMap.debugDisableMap)
              // Test/headless placeholder (a real GoogleMap needs a platform view).
              ColoredBox(color: context.colors.canvas)
            else
              GoogleMap(
                initialCameraPosition: CameraPosition(
                  target: p ?? _india,
                  zoom: p != null
                      ? _zoomForRadius(widget.latitude, widget.radiusM)
                      : 4,
                ),
                mapType: mapType,
                myLocationEnabled: locationGranted,
                onMapCreated: (c) {
                  _controller = c;
                  syncLocationPermission();
                },
                onTap: pickable
                    ? (pos) => widget.onPick!(pos.latitude, pos.longitude)
                    : null,
                markers: p == null
                    ? const {}
                    : {
                        Marker(
                          markerId: const MarkerId('branch'),
                          position: p,
                          icon: BitmapDescriptor.defaultMarkerWithHue(
                            BitmapDescriptor.hueViolet,
                          ),
                          // PICK map: drag the pin to fine-tune (apptask "drag-pin");
                          // onDragEnd reuses the same onPick path as a map tap.
                          draggable: pickable,
                          onDragEnd: pickable
                              ? (pos) =>
                                    widget.onPick!(pos.latitude, pos.longitude)
                              : null,
                        ),
                      },
                circles: p == null
                    ? const {}
                    : {
                        Circle(
                          circleId: const CircleId('geofence'),
                          center: p,
                          radius: widget.radiusM.toDouble(),
                          fillColor: AppColors.primary.withValues(alpha: 0.15),
                          strokeColor: AppColors.primary,
                          strokeWidth: 2,
                        ),
                      },
                myLocationButtonEnabled: false,
                mapToolbarEnabled: false,
                zoomControlsEnabled: false,
                compassEnabled: false,
                rotateGesturesEnabled: false,
                tiltGesturesEnabled: false,
                // PICK map (form): full pan/zoom + an EagerGestureRecognizer so it owns
                // its drags for positioning the pin. READ-ONLY map (detail): NO map
                // gestures + no recognizer, so a vertical drag bubbles to the scrolling
                // page (no scroll / pull-to-refresh dead-zone over the map).
                scrollGesturesEnabled: pickable,
                zoomGesturesEnabled: pickable,
                gestureRecognizers: pickable
                    ? <Factory<OneSequenceGestureRecognizer>>{
                        Factory<OneSequenceGestureRecognizer>(
                          () => EagerGestureRecognizer(),
                        ),
                      }
                    : const <Factory<OneSequenceGestureRecognizer>>{},
              ),
            // Hint when no location is set — never a blank box.
            if (p == null)
              Positioned.fill(
                child: IgnorePointer(child: Center(child: _hintPill(pickable))),
              ),
            // Satellite/map-type switch + recenter-on-me (on the PICK map it also drops the pin here).
            MapControls(
              mapType: mapType,
              onMapTypeChanged: setMapType,
              onMyLocation: () => goToMyLocation(
                alsoPick: pickable
                    ? (here) => widget.onPick!(here.latitude, here.longitude)
                    : null,
              ),
              locating: locating,
            ),
          ],
        ),
      ),
    );
  }

  // A camera zoom that frames the geofence circle (~3× its radius) in the ~200px map,
  // so a large branch radius (up to the server's 5 km) isn't drawn off-screen. The
  // common 50–500 m case lands near zoom 14–16, as before.
  double _zoomForRadius(double? lat, int radiusM) {
    if (radiusM <= 0) return 15;
    final latRad = (lat ?? 20.6) * math.pi / 180.0;
    final mPerPx = (3 * radiusM) / 200.0;
    final z =
        math.log(156543.03392 * math.cos(latRad).abs() / mPerPx) / math.ln2;
    return z.clamp(3.0, 18.0);
  }

  Widget _hintPill(bool pickable) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            pickable ? Icons.touch_app_outlined : Icons.location_off_outlined,
            size: 16,
            color: colors.textSecondary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Flexible(
            child: Text(
              pickable ? 'Tap to set location' : 'No location set',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
