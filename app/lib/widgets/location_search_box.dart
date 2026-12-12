import 'dart:async';

import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';
import '../services/geocoding.dart';
import 'app_text_field.dart';

/// A "search a place" box that forward-geocodes the typed query (debounced) and
/// shows tappable results; picking one reports its coordinates via [onPicked].
/// Defaults to free OSM/Nominatim search ([nominatimSearch]) — inject [search] in
/// tests or to swap in a keyed provider later. Premium, branded, and overflow-safe.
class LocationSearchBox extends StatefulWidget {
  const LocationSearchBox({
    super.key,
    required this.onPicked,
    this.search = nominatimSearch,
  });

  final void Function(double lat, double lon, String label) onPicked;
  final Future<List<GeoPlace>> Function(String query) search;

  @override
  State<LocationSearchBox> createState() => _LocationSearchBoxState();
}

class _LocationSearchBoxState extends State<LocationSearchBox> {
  final _controller = TextEditingController();
  Timer? _debounce;
  List<GeoPlace> _results = const [];
  bool _loading = false;
  bool _failed = false;
  bool _searched =
      false; // true once a query has actually run (for the empty copy)
  int _seq = 0;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String v) {
    _debounce?.cancel();
    final q = v.trim();
    if (q.length < 3) {
      _seq++; // invalidate any in-flight search so a late result can't repopulate a cleared/shortened box
      setState(() {
        _results = const [];
        _loading = false;
        _failed = false;
        _searched = false;
      });
      return;
    }
    setState(() => _loading = true);
    // 1s debounce caps outbound calls at ~1/sec for steady typing: stays within the
    // default Nominatim ≤1 req/sec policy AND bounds spend on the paid Google Places
    // proxy the branch form injects. Don't shorten it without weighing both.
    _debounce = Timer(const Duration(seconds: 1), () => _run(q));
  }

  Future<void> _run(String q) async {
    final id = ++_seq;
    try {
      final r = await widget.search(q);
      if (!mounted || id != _seq || _controller.text.trim() != q) return;
      setState(() {
        _results = r;
        _loading = false;
        _failed = false;
        _searched = true;
      });
    } catch (_) {
      if (!mounted || id != _seq || _controller.text.trim() != q) return;
      setState(() {
        _results = const [];
        _loading = false;
        _failed = true;
        _searched = true;
      });
    }
  }

  void _pick(GeoPlace p) {
    widget.onPicked(p.lat, p.lon, p.label);
    _controller.clear();
    _debounce?.cancel();
    _seq++; // cancel any in-flight result from applying after a pick
    setState(() {
      _results = const [];
      _loading = false;
      _failed = false;
      _searched = false;
    });
    FocusScope.of(context).unfocus();
  }

  void _clear() {
    _controller.clear();
    _onChanged('');
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(
          controller: _controller,
          label: 'Search a place',
          hint: 'e.g. MG Road, Bengaluru',
          icon: Icons.search,
          textInputAction: TextInputAction.search,
          onChanged: _onChanged,
          suffixIcon: _loading
              ? const Padding(
                  padding: EdgeInsets.all(14),
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  ),
                )
              : (_controller.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear',
                        icon: Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: context.colors.fieldIconIdle,
                        ),
                        onPressed: _clear,
                      )),
        ),
        AnimatedSize(
          duration: AppDuration.fieldFocus,
          curve: AppCurve.standard,
          alignment: Alignment.topCenter,
          child: _resultsArea(),
        ),
      ],
    );
  }

  Widget _resultsArea() {
    final colors = context.colors;
    if (_results.isEmpty && !_failed && !(_searched && !_loading)) {
      return const SizedBox(width: double.infinity);
    }
    Widget body;
    if (_failed) {
      body = _hint(
        Icons.cloud_off_rounded,
        'Couldn\'t search places right now — type the latitude / longitude below instead.',
      );
    } else if (_results.isEmpty) {
      body = _hint(
        Icons.search_off_rounded,
        'No places found for that search.',
      );
    } else {
      body = ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 232),
        child: ListView.separated(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          itemCount: _results.length,
          separatorBuilder: (_, _) => Divider(height: 1, color: colors.border),
          itemBuilder: (context, i) => _resultTile(_results[i]),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Container(
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: colors.border),
          boxShadow: colors.isDark ? null : AppShadow.sm,
        ),
        clipBehavior: Clip.antiAlias,
        child: body,
      ),
    );
  }

  Widget _resultTile(GeoPlace p) {
    final colors = context.colors;
    final resultInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: colors.surface,
          )
        : AppColors.primary;
    return InkWell(
      onTap: () => _pick(p),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.md,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.place_outlined, size: 18, color: resultInk),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                p.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontSize: 13.5,
                  height: 1.3,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _hint(IconData icon, String text) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Row(
        children: [
          Icon(icon, size: 16, color: colors.textSecondary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
