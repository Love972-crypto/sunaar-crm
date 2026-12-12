import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show Factory, kIsWeb, visibleForTesting;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import '../core/theme.dart';
import '../models/movement_request.dart';
import '../models/movement_route_geometry.dart';
import 'map_controls.dart';

/// Live board plus one deliberately selected breadcrumb route.
///
/// Overview markers snap to their latest authoritative fixes and never steal
/// the camera on coordinate-only refreshes. Only the selected employee animates
/// and draws a line, keeping a busy team board readable and inexpensive.
class MovementLiveMap extends StatefulWidget {
  const MovementLiveMap({
    super.key,
    required this.trips,
    this.selectedTrip,
    this.selectedPoints = const [],
    this.selectedStatus,
    this.expectedIntervalS = 5,
    this.historyTruncated = false,
    this.following = false,
    this.onTripSelected,
    this.onFollowChanged,
    this.onShowAll,
    this.height = 320,
    this.borderRadius = AppRadius.md,
    this.interactive = false,
    this.now,
  });

  final List<MovementLiveTrip> trips;
  final MovementLiveTrip? selectedTrip;
  final List<MovementTrailPoint> selectedPoints;
  final String? selectedStatus;
  final int expectedIntervalS;
  final bool historyTruncated;
  final bool following;
  final ValueChanged<MovementLiveTrip>? onTripSelected;
  final ValueChanged<bool>? onFollowChanged;
  final VoidCallback? onShowAll;
  final double height;
  final double borderRadius;
  final bool interactive;
  final DateTime Function()? now;

  static bool debugDisableMap = false;

  @visibleForTesting
  static List<LatLng> debugRoutePoints(List<MovementTrailPoint> points) =>
      points
          .where(
            (point) =>
                MovementRouteSegmenter.isEligible(point) &&
                point.lat.isFinite &&
                point.lng.isFinite &&
                point.lat >= -90 &&
                point.lat <= 90 &&
                point.lng >= -180 &&
                point.lng <= 180,
          )
          .map((point) => LatLng(point.lat, point.lng))
          .toList();

  @visibleForTesting
  static LatLng debugInterpolatePosition(
    LatLng from,
    LatLng to,
    double progress,
  ) {
    final fraction = progress.clamp(0.0, 1.0);
    if (fraction == 0) return from;
    if (fraction == 1) return to;
    return LatLng(
      from.latitude + (to.latitude - from.latitude) * fraction,
      from.longitude + (to.longitude - from.longitude) * fraction,
    );
  }

  @visibleForTesting
  static LatLng? debugFollowTarget({LatLng? animationTo, LatLng? routeTip}) =>
      animationTo ?? routeTip;

  @visibleForTesting
  static String debugStartMarkerLabel(bool historyTruncated) =>
      historyTruncated ? 'Displayed route begins' : 'Recorded route begins';

  @override
  State<MovementLiveMap> createState() => _MovementLiveMapState();
}

class _MovementLiveMapState extends State<MovementLiveMap>
    with TickerProviderStateMixin, MapControlsMixin<MovementLiveMap> {
  @override
  GoogleMapController? get mapController => _controller;
  GoogleMapController? _controller;
  late final AnimationController _markerAnimation;
  LatLng? _animationFrom;
  LatLng? _animationTo;
  LatLng? _displayedSelected;
  bool _programmaticCamera = false;

  static const LatLng _india = LatLng(20.5937, 78.9629);

  DateTime get _now => (widget.now ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _markerAnimation =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 750),
        )..addListener(() {
          if (mounted) setState(() {});
        });
    _markerAnimation.addStatusListener((status) {
      if (status != AnimationStatus.completed) return;
      final target = _animationTo;
      if (target == null) return;
      _displayedSelected = target;
      _animationFrom = null;
      _animationTo = null;
      if (mounted) setState(() {});
    });
    _displayedSelected = _tipOf(widget)?.position;
  }

  @override
  void didUpdateWidget(covariant MovementLiveMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldTrip = oldWidget.selectedTrip;
    final selected = widget.selectedTrip;
    final selectionChanged =
        oldTrip?.requestId != selected?.requestId ||
        oldTrip?.sessionId != selected?.sessionId;
    final oldTip = _tipOf(oldWidget);
    final newTip = _tipOf(widget);

    if (selected == null) {
      _markerAnimation.stop();
      _animationFrom = null;
      _animationTo = null;
      _displayedSelected = null;
      if (oldTrip != null ||
          _membershipSignature(oldWidget.trips) !=
              _membershipSignature(widget.trips)) {
        _afterFrame(_fitOverview);
      }
      return;
    }

    if (selectionChanged) {
      _snapTo(newTip?.position);
      _afterFrame(_fitSelected);
      return;
    }

    if (newTip != null && oldTip?.position != newTip.position) {
      if (_shouldAnimate(oldTip, newTip)) {
        _animationFrom =
            _displayedPosition ?? oldTip?.position ?? newTip.position;
        _animationTo = newTip.position;
        final distance = _distanceMetres(_animationFrom!, _animationTo!);
        _markerAnimation.duration = Duration(
          milliseconds: (600 + distance.round()).clamp(600, 900),
        );
        _markerAnimation.forward(from: 0);
      } else {
        _snapTo(newTip.position);
      }
      if (widget.following) _afterFrame(_followTip);
    }

    if (oldWidget.selectedPoints.isEmpty && widget.selectedPoints.isNotEmpty) {
      // Initial selection first fits the available marker; once the snapshot
      // arrives, fit the complete route exactly once.
      _afterFrame(_fitSelected);
    }

    // Membership changes can add/remove overview markers, but a selected route
    // owns the camera. Coordinate-only updates never trigger overview fit.
  }

  void _afterFrame(VoidCallback callback) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) callback();
    });
  }

  void _snapTo(LatLng? position) {
    _markerAnimation.stop();
    _animationFrom = null;
    _animationTo = null;
    _displayedSelected = position;
    if (mounted) setState(() {});
  }

  LatLng? get _displayedPosition {
    final from = _animationFrom;
    final to = _animationTo;
    if (from == null || to == null || !_markerAnimation.isAnimating) {
      return _displayedSelected ?? to;
    }
    final curved = Curves.easeOutCubic.transform(_markerAnimation.value);
    return MovementLiveMap.debugInterpolatePosition(from, to, curved);
  }

  bool _shouldAnimate(_TimedPosition? from, _TimedPosition to) {
    if (from == null || from.recordedAt == null || to.recordedAt == null) {
      return false;
    }
    final media = MediaQuery.maybeOf(context);
    if (media?.disableAnimations == true ||
        media?.accessibleNavigation == true) {
      return false;
    }
    if (!to.recordedAt!.isAfter(from.recordedAt!)) return false;
    final fromPoint = from.point;
    final toPoint = to.point;
    if (fromPoint != null &&
        toPoint != null &&
        MovementRouteSegmenter.shouldBreakBetween(
          fromPoint,
          toPoint,
          expectedIntervalS: widget.expectedIntervalS,
        )) {
      return false;
    }
    final age = _now.difference(to.recordedAt!);
    final freshWindow = Duration(
      seconds: math.max(widget.expectedIntervalS * 3, 30),
    );
    if (age > freshWindow || age < const Duration(seconds: -10)) return false;
    final elapsed = to.recordedAt!.difference(from.recordedAt!);
    if (elapsed >
        MovementRouteSegmenter.gapThreshold(widget.expectedIntervalS)) {
      return false;
    }
    if ((to.accuracyM ?? 0) > 150) return false;
    final distance = _distanceMetres(from.position, to.position);
    if (distance > 2000) return false;
    final hours = elapsed.inMilliseconds / 3600000;
    return hours > 0 && (distance / 1000) / hours <= 120;
  }

  _TimedPosition? _tipOf(MovementLiveMap source) {
    _TimedPosition? pointTip;
    for (final point in source.selectedPoints) {
      if (!MovementRouteSegmenter.isEligible(point)) continue;
      final at = point.recordedAt;
      if (at == null) continue;
      if (pointTip == null || at.isAfter(pointTip.recordedAt!)) {
        pointTip = _TimedPosition(
          LatLng(point.lat, point.lng),
          at,
          accuracyM: point.accuracyM,
          point: point,
        );
      }
    }
    final trip = source.selectedTrip;
    if (trip?.lastLat != null && trip?.lastLng != null) {
      final at = trip!.lastRecordedAt ?? trip.lastPointAt;
      final boardTip = _TimedPosition(LatLng(trip.lastLat!, trip.lastLng!), at);
      if (pointTip == null ||
          (at != null &&
              (pointTip.recordedAt == null ||
                  at.isAfter(pointTip.recordedAt!)))) {
        return boardTip;
      }
    }
    return pointTip;
  }

  _SelectedMapGeometry _selectedGeometry() {
    final route = MovementRouteSegmenter.build(
      widget.selectedPoints,
      expectedIntervalS: widget.expectedIntervalS,
    );
    final segments = route.segments
        .map(
          (segment) =>
              segment.map((point) => LatLng(point.lat, point.lng)).toList(),
        )
        .toList();
    final gaps = route.gaps
        .map(
          (gap) => _MapGap(
            LatLng(gap.from.lat, gap.from.lng),
            LatLng(gap.to.lat, gap.to.lng),
          ),
        )
        .toList();
    final displayed = _displayedPosition;
    final tip = _tipOf(widget);
    if (displayed == null || tip == null) {
      return _SelectedMapGeometry(segments, gaps);
    }
    if (segments.isEmpty) {
      segments.add([displayed]);
      return _SelectedMapGeometry(segments, gaps);
    }

    final lastSegment = segments.last;
    if (lastSegment.isNotEmpty &&
        _samePosition(lastSegment.last, tip.position)) {
      lastSegment[lastSegment.length - 1] = displayed;
      return _SelectedMapGeometry(segments, gaps);
    }
    if (lastSegment.isEmpty || _samePosition(lastSegment.last, displayed)) {
      return _SelectedMapGeometry(segments, gaps);
    }

    // The bounded board can advance before the selected cursor page arrives.
    // Only connect that authoritative tip when its timestamp is continuous;
    // otherwise retain an explicit dashed gap instead of inventing travel.
    final lastPoint = route.segments.last.last;
    final syntheticTip = MovementTrailPoint(
      lat: tip.position.latitude,
      lng: tip.position.longitude,
      recordedAt: tip.recordedAt,
    );
    if (MovementRouteSegmenter.shouldBreakBetween(
      lastPoint,
      syntheticTip,
      expectedIntervalS: widget.expectedIntervalS,
    )) {
      gaps.add(_MapGap(lastSegment.last, displayed));
      segments.add([displayed]);
    } else {
      lastSegment.add(displayed);
    }
    return _SelectedMapGeometry(segments, gaps);
  }

  bool _samePosition(LatLng a, LatLng b) =>
      (a.latitude - b.latitude).abs() < 0.0000001 &&
      (a.longitude - b.longitude).abs() < 0.0000001;

  bool _needsIntegrityReview(MovementLiveTrip trip) =>
      trip.lastIsMock == true ||
      (trip.lastAccuracyM ?? 0) > 150 ||
      (trip.lastIntegrityStatus != null &&
          trip.lastIntegrityStatus != 'trusted' &&
          trip.lastIntegrityStatus != 'no_fix');

  List<LatLng> _overviewPoints() {
    final points = <LatLng>[];
    final branches = <String>{};
    for (final trip in widget.trips) {
      if (trip.lastLat != null && trip.lastLng != null) {
        points.add(LatLng(trip.lastLat!, trip.lastLng!));
      }
      if (trip.branchLat != null && trip.branchLng != null) {
        final key = '${trip.branchLat},${trip.branchLng}';
        if (branches.add(key)) {
          points.add(LatLng(trip.branchLat!, trip.branchLng!));
        }
      }
    }
    return points;
  }

  String _membershipSignature(List<MovementLiveTrip> trips) => trips
      .map(
        (trip) =>
            '${trip.requestId}:${trip.sessionId}:${trip.branchLat}:${trip.branchLng}',
      )
      .join('|');

  void _fitOverview() => _fitPoints(_overviewPoints(), singleZoom: 14);

  void _fitSelected() {
    final geometry = _selectedGeometry();
    final points = geometry.segments.expand((segment) => segment).toList();
    final trip = widget.selectedTrip;
    if (trip?.branchLat != null && trip?.branchLng != null) {
      points.add(LatLng(trip!.branchLat!, trip.branchLng!));
    }
    _fitPoints(points, singleZoom: 15);
  }

  void _fitPoints(List<LatLng> points, {required double singleZoom}) {
    final controller = _controller;
    if (controller == null) return;
    if (points.isEmpty) {
      _animateCamera(CameraUpdate.newLatLngZoom(_india, 4));
      return;
    }
    if (points.length == 1) {
      _animateCamera(CameraUpdate.newLatLngZoom(points.first, singleZoom));
      return;
    }
    var minLat = points.first.latitude;
    var maxLat = points.first.latitude;
    var minLng = points.first.longitude;
    var maxLng = points.first.longitude;
    for (final point in points.skip(1)) {
      minLat = math.min(minLat, point.latitude);
      maxLat = math.max(maxLat, point.latitude);
      minLng = math.min(minLng, point.longitude);
      maxLng = math.max(maxLng, point.longitude);
    }
    _animateCamera(
      CameraUpdate.newLatLngBounds(
        LatLngBounds(
          southwest: LatLng(minLat, minLng),
          northeast: LatLng(maxLat, maxLng),
        ),
        56,
      ),
    );
  }

  void _followTip() {
    final tip = MovementLiveMap.debugFollowTarget(
      animationTo: _animationTo,
      routeTip: _tipOf(widget)?.position,
    );
    if (tip != null) _animateCamera(CameraUpdate.newLatLng(tip));
  }

  void _animateCamera(CameraUpdate update) {
    final controller = _controller;
    if (controller == null) return;
    _programmaticCamera = true;
    controller.animateCamera(update).catchError((_) {
      _programmaticCamera = false;
    });
  }

  void _cameraMoveStarted() {
    if (!widget.interactive || _programmaticCamera) return;
    if (widget.selectedTrip != null && widget.following) {
      widget.onFollowChanged?.call(false);
    }
  }

  double _distanceMetres(LatLng a, LatLng b) {
    const radius = 6371000.0;
    final dLat = (b.latitude - a.latitude) * math.pi / 180;
    final dLng = (b.longitude - a.longitude) * math.pi / 180;
    final lat1 = a.latitude * math.pi / 180;
    final lat2 = b.latitude * math.pi / 180;
    final h =
        math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1) *
            math.cos(lat2) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return radius * 2 * math.atan2(math.sqrt(h), math.sqrt(1 - h));
  }

  @override
  void dispose() {
    _markerAnimation.dispose();
    final controller = _controller;
    _controller = null;
    if (!kIsWeb) controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.selectedTrip;
    final displayed = _displayedPosition;
    final markers = <Marker>{};
    final branches = <String>{};

    for (final trip in widget.trips) {
      final isSelected = selected?.requestId == trip.requestId;
      final needsReview = _needsIntegrityReview(trip);
      final position = isSelected && displayed != null
          ? displayed
          : (trip.lastLat != null && trip.lastLng != null
                ? LatLng(trip.lastLat!, trip.lastLng!)
                : null);
      if (position != null) {
        markers.add(
          Marker(
            markerId: MarkerId('emp-${trip.sessionId}'),
            position: position,
            icon: BitmapDescriptor.defaultMarkerWithHue(
              needsReview
                  ? BitmapDescriptor.hueOrange
                  : isSelected
                  ? BitmapDescriptor.hueGreen
                  : BitmapDescriptor.hueAzure,
            ),
            infoWindow: InfoWindow(
              title: trip.employeeName ?? 'Employee',
              snippet: trip.purpose,
            ),
            onTap: () => widget.onTripSelected?.call(trip),
          ),
        );
      }
      if (trip.branchLat != null && trip.branchLng != null) {
        final key = '${trip.branchLat},${trip.branchLng}';
        if (branches.add(key)) {
          markers.add(
            Marker(
              markerId: MarkerId('br-$key'),
              position: LatLng(trip.branchLat!, trip.branchLng!),
              icon: BitmapDescriptor.defaultMarkerWithHue(
                BitmapDescriptor.hueViolet,
              ),
              infoWindow: InfoWindow(title: trip.branchName ?? 'Branch'),
            ),
          );
        }
      }
    }

    final selectedGeometry = selected == null
        ? const _SelectedMapGeometry([], [])
        : _selectedGeometry();
    final path = selectedGeometry.segments
        .expand((segment) => segment)
        .toList();
    if (selected != null &&
        !widget.trips.any((trip) => trip.requestId == selected.requestId) &&
        displayed != null) {
      markers.add(
        Marker(
          markerId: MarkerId('emp-${selected.sessionId}'),
          position: displayed,
          icon: BitmapDescriptor.defaultMarkerWithHue(
            _needsIntegrityReview(selected)
                ? BitmapDescriptor.hueOrange
                : BitmapDescriptor.hueGreen,
          ),
          infoWindow: InfoWindow(
            title: selected.employeeName ?? 'Employee',
            snippet: widget.selectedStatus == 'active'
                ? selected.purpose
                : 'Trip ended',
          ),
          onTap: () => widget.onTripSelected?.call(selected),
        ),
      );
    }
    if (selected != null && path.length > 1) {
      markers.add(
        Marker(
          markerId: MarkerId('start-${selected.sessionId}'),
          position: path.first,
          icon: BitmapDescriptor.defaultMarkerWithHue(
            BitmapDescriptor.hueYellow,
          ),
          infoWindow: InfoWindow(
            title: MovementLiveMap.debugStartMarkerLabel(
              widget.historyTruncated,
            ),
          ),
        ),
      );
    }
    for (var i = 0; i < selectedGeometry.gaps.length; i++) {
      markers.add(
        Marker(
          markerId: MarkerId('selected-gap-${selected?.sessionId}-$i'),
          position: selectedGeometry.gaps[i].to,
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
    final polylines = selected == null
        ? const <Polyline>{}
        : <Polyline>{
            for (var i = 0; i < selectedGeometry.segments.length; i++)
              if (selectedGeometry.segments[i].length > 1)
                Polyline(
                  polylineId: PolylineId('selected-${selected.sessionId}-$i'),
                  points: selectedGeometry.segments[i],
                  color: AppColors.primary,
                  width: 5,
                  geodesic: true,
                  jointType: JointType.round,
                  startCap: Cap.roundCap,
                  endCap: Cap.roundCap,
                ),
            for (var i = 0; i < selectedGeometry.gaps.length; i++)
              Polyline(
                polylineId: PolylineId('selected-gap-${selected.sessionId}-$i'),
                points: [
                  selectedGeometry.gaps[i].from,
                  selectedGeometry.gaps[i].to,
                ],
                color: AppColors.warning.withValues(alpha: 0.78),
                width: 3,
                geodesic: true,
                patterns: [PatternItem.dash(12), PatternItem.gap(8)],
                startCap: Cap.roundCap,
                endCap: Cap.roundCap,
              ),
          };

    final overview = _overviewPoints();
    final center = displayed ?? (overview.isNotEmpty ? overview.first : _india);
    final hasPosition = overview.isNotEmpty || displayed != null;
    final semantics = selected == null
        ? 'Live tracking map with ${widget.trips.length} active employees.'
        : 'Selected route for ${selected.employeeName ?? 'employee'}. '
              '${path.length} displayed GPS points. '
              '${selectedGeometry.gaps.length} GPS coverage gaps.';

    return Semantics(
      container: true,
      label: semantics,
      child: SizedBox(
        height: widget.height,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(widget.borderRadius),
          child: Stack(
            children: [
              if (MovementLiveMap.debugDisableMap)
                ColoredBox(color: context.colors.canvas)
              else
                GoogleMap(
                  initialCameraPosition: CameraPosition(
                    target: center,
                    zoom: hasPosition ? 12 : 4,
                  ),
                  mapType: mapType,
                  myLocationEnabled: locationGranted,
                  onMapCreated: (controller) {
                    _controller = controller;
                    syncLocationPermission();
                    _afterFrame(selected == null ? _fitOverview : _fitSelected);
                  },
                  onCameraMoveStarted: _cameraMoveStarted,
                  onCameraIdle: () => _programmaticCamera = false,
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
              if (!hasPosition)
                Positioned.fill(
                  child: IgnorePointer(child: Center(child: _hint())),
                ),
              MapControls(
                mapType: mapType,
                onMapTypeChanged: setMapType,
                following: selected == null ? null : widget.following,
                onFollowToggle: selected == null
                    ? null
                    : () {
                        final next = !widget.following;
                        widget.onFollowChanged?.call(next);
                        if (next) _followTip();
                      },
                onShowAll: selected == null ? null : widget.onShowAll,
                onMyLocation: () async {
                  if (widget.following) widget.onFollowChanged?.call(false);
                  await goToMyLocation();
                },
                locating: locating,
              ),
            ],
          ),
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
            Icons.location_searching_rounded,
            size: 16,
            color: colors.textSecondary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Flexible(
            child: Text(
              'No live positions yet',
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

class _TimedPosition {
  const _TimedPosition(
    this.position,
    this.recordedAt, {
    this.accuracyM,
    this.point,
  });

  final LatLng position;
  final DateTime? recordedAt;
  final int? accuracyM;
  final MovementTrailPoint? point;
}

class _MapGap {
  const _MapGap(this.from, this.to);

  final LatLng from;
  final LatLng to;
}

class _SelectedMapGeometry {
  const _SelectedMapGeometry(this.segments, this.gaps);

  final List<List<LatLng>> segments;
  final List<_MapGap> gaps;
}
