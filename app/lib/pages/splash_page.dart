import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../core/home_route.dart';
import '../state/app_state.dart';
import '../widgets/brand_loader.dart';

/// Animated launch splash (Vipin: "1st time app open hoti h to logo aata h, usme
/// same animation jo loader ka hai"). Shows the branded colour-wipe mark — the
/// SAME animation as the app-wide loader — for one wipe cycle on cold start, then
/// routes on.
///
/// `AppState.init()` already ran in `main()` BEFORE `runApp`, so auth is known
/// here; the splash is purely the brand moment (nothing to await). White
/// background matches the native launch background so there's no colour jump from
/// the OS splash → this screen.
class SplashPage extends StatefulWidget {
  const SplashPage({super.key});

  @override
  State<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends State<SplashPage> {
  // ~one colour-wipe cycle (1200ms) plus a small beat so it doesn't cut mid-sweep.
  static const _hold = Duration(milliseconds: 1400);
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(_hold, _go);
  }

  void _go() {
    if (!mounted) return;
    final appState = context.read<AppState>();
    // Web shows the marketing landing for signed-out visitors; the installed
    // mobile app goes straight to login (no marketing page on mobile). A signed-in
    // user lands on their home (Dashboard for CRM/owner, attendance for HR-only).
    final dest = appState.isAuthenticated
        ? homeRouteFor(
            isCrmUser: appState.currentUser?.isCrmUser ?? false,
            role: appState.currentUser?.role ?? '',
            hrHidden: appState.ownerHrHidden,
          )
        : (kIsWeb ? '/' : '/login');
    context.go(dest);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // ONLY the branded "A" colour-wipe loader — the SAME widget (and so the exact same
    // 1200ms speed + flow) as the in-app loader. No wordmark, no text, nothing else. A lone
    // BrandLoader is a SizedBox (no Flex) so it can never overflow, even on a tiny viewport.
    return const Scaffold(
      backgroundColor: Colors.white,
      body: Center(child: BrandLoader(size: 116)),
    );
  }
}
