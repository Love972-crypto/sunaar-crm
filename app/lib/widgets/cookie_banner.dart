import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../core/cookie_prefs_service.dart';
import '../core/theme.dart';
import '../pages/landing/landing_style.dart';

/// Web-only strictly-necessary cookie notice (Day 44 · T4). Mounted once in the
/// `MaterialApp.router` builder, above the route tree, so it renders for the app's
/// lifetime (not per-page). Native builds have no browser-cookie surface → it is a
/// no-op there (the `kIsWeb` guard is on the WIDGET body, not just the router).
///
/// It mounts ONE FRAME LATE on web (a post-frame flag). Reason: its "Got it" button is
/// the only focusable above the route during boot; on the first view-focus event the
/// framework's initial focus-traversal would sort it against the route's FocusScope and
/// read the Navigator overlay (`_RenderTheater`) BEFORE it's laid out → a
/// "RenderBox was not laid out: _RenderTheater" assertion (and a cascading RenderFlex
/// overflow) on web cold-start. Deferring one frame means the tree is laid out before
/// the banner's button exists, so the focus target is always safe.
///
/// V1 is necessary-only: a single "Got it" acknowledgement. No analytics toggle —
/// none would control anything (no analytics SDK is integrated).
class CookieBanner extends StatefulWidget {
  const CookieBanner({super.key});

  @override
  State<CookieBanner> createState() => _CookieBannerState();
}

class _CookieBannerState extends State<CookieBanner> {
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    if (kIsWeb) {
      // After the first frame the Navigator overlay is laid out → the button is a safe
      // focus target. (Native never mounts the banner, so no need to schedule there.)
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _ready = true);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb || !_ready) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: CookiePrefsService.instance,
      builder: (context, _) {
        if (CookiePrefsService.instance.decided) {
          return const SizedBox.shrink();
        }
        return Align(
          alignment: Alignment.bottomCenter,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Material(
                  color: LandingStyle.surface,
                  elevation: 8,
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    // Column (not Row) so it never overflows on a narrow viewport.
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'We use only strictly-necessary cookies to keep you '
                          'signed in and remember basic preferences. We don\'t '
                          'use tracking or advertising cookies.',
                          style: TextStyle(
                            color: LandingStyle.textSecondary,
                            fontSize: 13,
                            height: 1.5,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Align(
                          alignment: Alignment.centerRight,
                          child: FilledButton(
                            onPressed: () => CookiePrefsService.instance.accept(),
                            child: const Text('Got it'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
