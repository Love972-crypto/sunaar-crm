import 'package:flutter/material.dart';

import '../core/date_format.dart';
import '../core/theme.dart';
import '../models/movement_request.dart';

/// A compact vertical timeline of a field trip's real movement events (GET /trail → activity[]) —
/// rendered below the map and stats. Each solid status node sits on a connector rail; each flat event
/// row shows duration, distance, speed, accuracy, and any low-GPS flag. A subtle one-shot entrance fade
/// remains test-safe. The events are honest — start / move-tier / stop / GPS lost-restored / end — with
/// no fabricated transport mode
/// or device-state entries (those are a deferred phase).
class MovementTimeline extends StatelessWidget {
  const MovementTimeline({super.key, required this.events});

  final List<MovementActivityEvent> events;

  @override
  Widget build(BuildContext context) {
    if (events.isEmpty) return const SizedBox.shrink();
    final colors = context.colors;
    final ordered = List<MovementActivityEvent>.of(events)
      ..sort((left, right) {
        final leftAt = left.at;
        final rightAt = right.at;
        if (leftAt == null) return rightAt == null ? 0 : 1;
        if (rightAt == null) return -1;
        final byTime = leftAt.compareTo(rightAt);
        if (byTime != 0) return byTime;
        return _eventRank(left.type).compareTo(_eventRank(right.type));
      });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < ordered.length; i++)
          _tile(context, colors, ordered[i], isLast: i == ordered.length - 1),
      ],
    );
  }

  Widget _tile(
    BuildContext context,
    AppPalette colors,
    MovementActivityEvent e, {
    required bool isLast,
  }) {
    final style = _styleFor(e);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, (1 - t) * 8),
          child: child,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Rail: one solid semantic node + a connector stub to the next event.
          SizedBox(
            width: 34,
            child: Column(
              children: [
                _node(style),
                if (!isLast)
                  Container(
                    width: 2,
                    height: 30,
                    margin: const EdgeInsets.only(top: 3, bottom: 3),
                    decoration: BoxDecoration(
                      color: colors.softBorder,
                      borderRadius: BorderRadius.circular(1),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 0 : AppSpacing.md),
              child: _card(context, colors, e),
            ),
          ),
        ],
      ),
    );
  }

  Widget _node(_TlStyle s) {
    return Container(
      width: 34,
      height: 34,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: s.color, shape: BoxShape.circle),
      child: Icon(
        s.icon,
        size: 17,
        color: ThemeData.estimateBrightnessForColor(s.color) == Brightness.dark
            ? Colors.white
            : Colors.black,
      ),
    );
  }

  Widget _card(
    BuildContext context,
    AppPalette colors,
    MovementActivityEvent e,
  ) {
    final meta = <String>[
      if (e.durationS != null && e.durationS! > 0) _dur(e.durationS!),
      if (e.distanceM != null && e.distanceM! > 0) _dist(e.distanceM!),
      if (e.avgSpeedKmh != null && e.avgSpeedKmh! > 0)
        '${_num(e.avgSpeedKmh!)} km/h',
      if (e.distanceFromBranchM != null)
        '${_dist(e.distanceFromBranchM!)} from branch',
      if (e.accuracyM != null && e.accuracyM! > 0) '±${e.accuracyM}m GPS',
    ].join('   ·   ');
    final warningInk = colors.isDark
        ? AppColors.warning
        : AppColors.inkOnLight(AppColors.warning);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.softBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _eventHeader(colors, e),
          if (_detail(e) case final detail?) ...[
            const SizedBox(height: 3),
            Text(
              detail,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w500,
                height: 1.3,
              ),
            ),
          ],
          if ((e.address ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: 5),
            Row(
              children: [
                Icon(
                  Icons.place_outlined,
                  size: 13,
                  color: colors.textSecondary,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    e.address!.trim(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (meta.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              meta,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                height: 1.35,
              ),
            ),
          ],
          if (e.lowAccuracy) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.warning_amber_rounded, size: 13, color: warningInk),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    'Low GPS accuracy',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: warningInk,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  _TlStyle _styleFor(MovementActivityEvent e) {
    switch (e.type) {
      case 'started':
        return const _TlStyle(Icons.trip_origin_rounded, AppColors.primary);
      case 'move':
        switch (e.activity) {
          case 'walk':
            return const _TlStyle(
              Icons.directions_walk_rounded,
              AppColors.secondary,
            );
          case 'fast':
            return const _TlStyle(Icons.speed_rounded, AppColors.tertiary);
          default:
            return const _TlStyle(Icons.navigation_rounded, AppColors.primary);
        }
      case 'stop':
        return e.isLong
            ? const _TlStyle(Icons.hourglass_bottom_rounded, AppColors.warning)
            : const _TlStyle(Icons.pause_rounded, AppColors.warning);
      case 'gps_lost':
      case 'gap':
        return const _TlStyle(Icons.location_off_rounded, AppColors.error);
      case 'gps_restored':
        return const _TlStyle(Icons.my_location_rounded, AppColors.success);
      case 'ended':
        return _TlStyle(
          Icons.flag_rounded,
          e.label.startsWith('Tracking completed')
              ? AppColors.success
              : AppColors.warning,
        );
      default:
        return const _TlStyle(Icons.circle_outlined, AppColors.primary);
    }
  }

  Widget _eventHeader(AppPalette colors, MovementActivityEvent event) {
    final label = Text(
      _label(event),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: colors.textPrimary,
        fontSize: 13.5,
        fontWeight: FontWeight.w800,
      ),
    );
    final time = _timeRange(event);
    if (time == null) return label;
    final timeText = Text(
      time,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.right,
      style: TextStyle(
        color: colors.textSecondary,
        fontSize: 12,
        fontWeight: FontWeight.w700,
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 280) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              label,
              const SizedBox(height: 3),
              Align(alignment: Alignment.centerLeft, child: timeText),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: label),
            const SizedBox(width: AppSpacing.sm),
            Flexible(child: timeText),
          ],
        );
      },
    );
  }

  static String _dur(int s) {
    if (s < 60) return '${s}s';
    if (s < 3600) return '${(s / 60).round()} min';
    final h = s ~/ 3600;
    final m = (s % 3600) ~/ 60;
    return m == 0 ? '${h}h' : '${h}h ${m}m';
  }

  static String _dist(int m) =>
      m >= 1000 ? '${(m / 1000).toStringAsFixed(1)} km' : '$m m';
  static String _num(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

  static String _label(MovementActivityEvent event) {
    switch (event.type) {
      case 'started':
        return 'Tracking started';
      case 'gps_lost':
      case 'gap':
        return 'No location updates';
      case 'gps_restored':
        return 'Location updates resumed';
      case 'move':
        return switch (event.activity) {
          'walk' || 'slow' => 'Slow movement',
          'fast' => 'Fast movement',
          _ => 'Moving',
        };
      default:
        return event.label;
    }
  }

  static String? _detail(MovementActivityEvent event) {
    switch (event.type) {
      case 'started':
        return 'The trip tracking session began.';
      case 'gps_lost':
        return 'The server detected that new location updates had stopped.';
      case 'gap':
        return 'No GPS fixes were recorded for this interval; the path is unknown.';
      case 'gps_restored':
        return 'New location updates reached the server again.';
      default:
        final detail = (event.detail ?? '').trim();
        return detail.isEmpty ? null : detail;
    }
  }

  static String? _timeRange(MovementActivityEvent event) {
    final start = event.at;
    if (start == null) return null;
    final end = event.endAt;
    if (end == null || !end.isAfter(start)) return formatTime(start);
    final localStart = start.toLocal();
    final localEnd = end.toLocal();
    final sameDay =
        localStart.year == localEnd.year &&
        localStart.month == localEnd.month &&
        localStart.day == localEnd.day;
    return sameDay
        ? '${formatTime(start)} – ${formatTime(end)}'
        : '${formatDateTime(start)} – ${formatDateTime(end)}';
  }

  static int _eventRank(String type) => switch (type) {
    'started' => 0,
    'gps_lost' => 1,
    'gap' => 2,
    'gps_restored' => 3,
    'move' || 'stop' => 4,
    'ended' => 5,
    _ => 4,
  };
}

class _TlStyle {
  const _TlStyle(this.icon, this.color);
  final IconData icon;
  final Color color;
}
