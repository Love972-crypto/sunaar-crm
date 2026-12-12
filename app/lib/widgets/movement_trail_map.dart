import 'dart:math' as math;

import 'package:flutter/foundation.dart' show Factory, kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../core/theme.dart';
import '../models/movement_request.dart';
import '../models/movement_route_geometry.dart';
import 'map_controls.dart';

/// A Google Map of a field trip's breadcrumb trail (GPStacking Phase 2), built on the official
/// `google_maps_flutter` widget. Shows the anchor branch, the START point, a POLYLINE through the
/// recorded fixes, and the latest/current position. The camera fits the whole trail. Inspectable
/// (pan/zoom own their gestures via EagerGestureRecognizer). Degrades to a hint pill (never a blank
/// box) when there's nothing to draw yet.
///
/// This is the app's first `Polyline` map — kept a SEPARATE widget from [BranchMap] (single point +
/// geofence). Mirrors BranchMap's [debugDisableMap] test seam so render tests don't need a platform view.
class MovementTrailMap extends StatefulWidget {
  const MovementTrailMap({
    super.key,
    required this.branchLat,
    required this.branchLng,
    required this.points,
    this.routePoints = const [],
    this.routeSegments = const [],
    this.stops = const [],
    this.isActive = false,
    this.expectedIntervalS = 5,
    this.height = 320,
    this.interactive = false,
  });

  final double? branchLat;
  final double? branchLng;
  final List<MovementTrailPoint> points;

  /// Road-snapped path (Google Roads API) drawn in preference to the raw straight-line trail. Empty
  /// for an active / not-yet-snapped trip → falls back to connecting the raw [points].
  final List<({double lat, double lng})> routePoints;
  final List<List<({double lat, double lng})>> routeSegments;

  /// Stop markers (from the derived timeline) — amber (short) / orange (long), so the map shows WHERE
  /// the employee halted, distinct from start (green), current (azure), end (rose) and branch (violet).
  final List<({double lat, double lng, bool isLong})> stops;
  final bool
  isActive; // an active trip → the last fix is "Current" (azure), else "End" (rose)
  final int expectedIntervalS;
  final double height;
  final bool interactive;

  /// Test seam: a real [GoogleMap] needs a platform view `flutter test` can't provide.
  static bool debugDisableMap = false;

  @override
  State<MovementTrailMap> createState() => _MovementTrailMapState();
}

class _MovementTrailMapState extends State<MovementTrailMap>
    with MapControlsMixin<MovementTrailMap> {
  @override
  GoogleMapController? get mapController => _controller;
  GoogleMapController? _controller;
  static const LatLng _india = LatLng(20.5937, 78.9629);

  LatLng? get _branch => (widget.branchLat != null && widget.branchLng != null)
      ? LatLng(widget.branchLat!, widget.branchLng!)
      : null;
  MovementRouteGeometry get _geometry => MovementRouteSegmenter.build(
    widget.points,
    expectedIntervalS: widget.expectedIntervalS,
  );

  List<LatLng> get _routeCoordinates => _geometry.routePoints
      .map((point) => LatLng(point.lat, point.lng))
      .toList();

  @override
  void didUpdateWidget(covariant MovementTrailMap old) {
    super.didUpdateWidget(old);
    if (_controller != null && old.points.length != widget.points.length) {
      _fit();
    }
  }

  void _fit() {
    final c = _controller;
    if (c == null) return;
    final pts = [..._routeCoordinates, ?_branch];
    if (pts.isEmpty) {
      c.animateCamera(CameraUpdate.newLatLngZoom(_india, 4));
      return;
    }
    if (pts.length == 1) {
      c.animateCamera(CameraUpdate.newLatLngZoom(pts.first, 15));
      return;
    }
    c.animateCamera(CameraUpdate.newLatLngBounds(_boundsOf(pts), 48));
  }

  LatLngBounds _boundsOf(List<LatLng> pts) {
    var minLat = pts.first.latitude, maxLat = pts.first.latitude;
    var minLng = pts.first.longitude, maxLng = pts.first.longitude;
    for (final p in pts) {
      minLat = math.min(minLat, p.latitude);
      maxLat = math.max(maxLat, p.latitude);
      minLng = math.min(minLng, p.longitude);
      maxLng = math.max(maxLng, p.longitude);
    }
    return LatLngBounds(
      southwest: LatLng(minLat, minLng),
      northeast: LatLng(maxLat, maxLng),
    );
  }

  @override
  void dispose() {
    final controller = _controller;
    _controller = null;
    if (!kIsWeb) {
      controller?.dispose(); // web plugin can assert on hot-restart dispose
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final geometry = _geometry;
    final solidPaths = geometry.segments
        .map(
          (segment) =>
              segment.map((point) => LatLng(point.lat, point.lng)).toList(),
        )
        .toList();
    final path = solidPaths.expand((segment) => segment).toList();
    final branch = _branch;

    final markers = <Marker>{};
    if (branch != null) {
      markers.add(
        Marker(
          markerId: const MarkerId('branch'),
          position: branch,
          icon: BitmapDescriptor.defaultMarkerWithHue(
            BitmapDescriptor.hueViolet,
          ),
          infoWindow: const InfoWindow(title: 'Branch'),
        ),
      );
    }
    if (path.isNotEmpty) {
      markers.add(
        Marker(
          markerId: const MarkerId('start'),
          position: path.first,
          icon: BitmapDescriptor.defaultMarkerWithHue(
            BitmapDescriptor.hueGreen,
          ),
          infoWindow: const InfoWindow(title: 'Recorded route begins'),
        ),
      );
      if (path.length > 1) {
        markers.add(
          Marker(
            markerId: const MarkerId('latest'),
            position: path.last,
            icon: BitmapDescriptor.defaultMarkerWithHue(
              widget.isActive
                  ? BitmapDescriptor.hueAzure
                  : BitmapDescriptor.hueRose,
            ),
            infoWindow: InfoWindow(title: widget.isActive ? 'Current' : 'End'),
          ),
        );
      }
    }
    for (var i = 0; i < widget.stops.length; i++) {
      final s = widget.stops[i];
      markers.add(
        Marker(
          markerId: MarkerId('stop-$i'),
          position: LatLng(s.lat, s.lng),
          icon: BitmapDescriptor.defaultMarkerWithHue(
            s.isLong ? BitmapDescriptor.hueOrange : BitmapDescriptor.hueYellow,
          ),
          infoWindow: InfoWindow(title: s.isLong ? 'Long stop' : 'Stop'),
        ),
      );
    }
    for (var i = 0; i < geometry.gaps.length; i++) {
      final gap = geometry.gaps[i];
      markers.add(
        Marker(
          markerId: MarkerId('route-gap-$i'),
          position: LatLng(gap.to.lat, gap.to.lng),
          icon: BitmapDescriptor.defaultMarkerWithHue(
            BitmapDescriptor.hueOrange,
          ),
          infoWindow: const InfoWindow(
            title: 'GPS coverage resumes',
            snippet: 'The path across the dashed gap is unknown.',
          ),
        ),
      );
    }
    // A flat road-snapped payload cannot represent a GPS discontinuity. Prefer
    // it only when the raw evidence proves the route is one continuous segment.
    final road = widget.routePoints.map((p) => LatLng(p.lat, p.lng)).toList();
    final snappedSegments = widget.routeSegments
        .map(
          (segment) =>
              segment.map((point) => LatLng(point.lat, point.lng)).toList(),
        )
        .where((segment) => segment.isNotEmpty)
        .toList();
    final drawableSolidPaths = snappedSegments.isNotEmpty
        ? snappedSegments
        : road.length > 1 &&
              solidPaths.length == 1 &&
              geometry.gaps.isEmpty &&
              geometry.excludedPoints.isEmpty
        ? <List<LatLng>>[road]
        : solidPaths;
    final polylines = <Polyline>{
      for (var i = 0; i < drawableSolidPaths.length; i++)
        if (drawableSolidPaths[i].length > 1)
          Polyline(
            polylineId: PolylineId('trail-$i'),
            points: drawableSolidPaths[i],
            color: AppColors.primary,
            width: 5,
            geodesic: true,
            // Rounded joints + caps → a smooth, continuous trail instead of sharp mitred corners.
            jointType: JointType.round,
            startCap: Cap.roundCap,
            endCap: Cap.roundCap,
          ),
      for (var i = 0; i < geometry.gaps.length; i++)
        Polyline(
          polylineId: PolylineId('trail-gap-$i'),
          points: [
            LatLng(geometry.gaps[i].from.lat, geometry.gaps[i].from.lng),
            LatLng(geometry.gaps[i].to.lat, geometry.gaps[i].to.lng),
          ],
          color: AppColors.warning.withValues(alpha: 0.78),
          width: 3,
          geodesic: true,
          patterns: [PatternItem.dash(12), PatternItem.gap(8)],
          startCap: Cap.roundCap,
          endCap: Cap.roundCap,
        ),
    };

    final center = path.isNotEmpty ? path.last : (branch ?? _india);
    final hasAnything = branch != null || path.isNotEmpty;

    return SizedBox(
      height: widget.height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Stack(
          children: [
            if (MovementTrailMap.debugDisableMap)
              ColoredBox(color: context.colors.canvas)
            else
              GoogleMap(
                initialCameraPosition: CameraPosition(
                  target: center,
                  zoom: hasAnything ? 14 : 4,
                ),
                mapType: mapType,
                myLocationEnabled: locationGranted,
                onMapCreated: (c) {
                  _controller = c;
                  syncLocationPermission();
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _fit();
                  });
                },
                markers: markers,
                polylines: polylines,
                myLocationButtonEnabled: false,
                mapToolbarEnabled: false,
                zoomControlsEnabled: false,
                compassEnabled: false,
                rotateGesturesEnabled: false,
                tiltGesturesEnabled: false,
                scrollGesturesEnabled: widget.interactive,
                zoomGesturesEnabled: widget.interactive,
                gestureRecognizers: widget.interactive
                    ? <Factory<OneSequenceGestureRecognizer>>{
                        Factory<OneSequenceGestureRecognizer>(
                          () => EagerGestureRecognizer(),
                        ),
                      }
                    : const <Factory<OneSequenceGestureRecognizer>>{},
              ),
            if (!hasAnything)
              Positioned.fill(
                child: IgnorePointer(child: Center(child: _hint())),
              ),
            MapControls(
              mapType: mapType,
              onMapTypeChanged: setMapType,
              onMyLocation: () => goToMyLocation(),
              locating: locating,
            ),
          ],
        ),
      ),
    );
  }

  Widget _hint() {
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
            Icons.location_off_outlined,
            size: 16,
            color: colors.textSecondary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Flexible(
            child: Text(
              'No route recorded yet',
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
