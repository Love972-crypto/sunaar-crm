import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../core/home_route.dart';
import '../models/user.dart';
import '../services/sso_api.dart';
import '../state/app_state.dart';

/// Day 181 — SAML SSO landing (`/sso/callback?code=…`). No auth needed to REACH it (the visitor is
/// mid-login). It swaps the one-time code for tokens, seeds the session, and routes to the user's home.
class SsoCallbackPage extends StatefulWidget {
  const SsoCallbackPage({super.key, required this.code});

  final String code;

  @override
  State<SsoCallbackPage> createState() => _SsoCallbackPageState();
}

class _SsoCallbackPageState extends State<SsoCallbackPage> {
  bool _error = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _exchange());
  }

  Future<void> _exchange() async {
    final code = widget.code.trim().isNotEmpty
        ? widget.code.trim()
        : _codeFromBase();
    if (code.isEmpty) {
      if (mounted) setState(() => _error = true);
      return;
    }
    try {
      final data = await SsoApi.exchange(code);
      final user = AppUser.fromJson(
        (data['user'] as Map).cast<String, dynamic>(),
      );
      if (!mounted) return;
      final appState = context.read<AppState>();
      appState.setSession(
        user: user,
        accessToken: data['access_token'].toString(),
        refreshToken: data['refresh_token'].toString(),
      );
      if (!mounted) return;
      context.go(
        homeRouteFor(
          isCrmUser: user.isCrmUser,
          role: user.role,
          hrHidden: appState.ownerHrHidden,
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _error = true);
    }
  }

  // Belt-and-suspenders for hash routing: pull ?code= out of the fragment (or the top-level query) in
  // case go_router didn't surface it into the route's query params.
  String _codeFromBase() {
    try {
      final frag = Uri.base.fragment; // e.g. '/sso/callback?code=X'
      final q = frag.indexOf('?');
      if (q >= 0) {
        final code = Uri.splitQueryString(frag.substring(q + 1))['code'];
        if (code != null && code.isNotEmpty) return code;
      }
      final base = Uri.base.queryParameters['code'];
      if (base != null && base.isNotEmpty) return base;
    } catch (_) {}
    return '';
  }

  @override
  Widget build(BuildContext context) {
    // AnvTheme scopes the contract to this screen only.
    return AnvTheme(child: Builder(builder: _view));
  }

  Widget _view(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Scaffold(
      backgroundColor: c.bgCanvas,
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Container(
            margin: const EdgeInsets.all(AnvSpace.s300),
            padding: const EdgeInsets.all(AnvSpace.s400),
            decoration: BoxDecoration(
              color: c.bgSurface,
              border: Border.all(color: c.borderSubtle),
              borderRadius: BorderRadius.circular(AnvRadius.r16),
            ),
            child: _error ? _failed(c) : _completing(c),
          ),
        ),
      ),
    );
  }

  Widget _completing(AnvColors c) => Column(
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      SizedBox(
        width: 28,
        height: 28,
        child: CircularProgressIndicator(
          strokeWidth: 2.5,
          color: c.actionPrimaryBg,
        ),
      ),
      const SizedBox(height: AnvSpace.s200),
      Text(
        // NOT "confirming with your identity provider": by the time the
        // browser is here the IdP has already answered, and what is
        // happening is a code exchange with our own backend (D-029).
        'Completing your sign-in. This takes a moment.',
        textAlign: TextAlign.center,
        style: AnvType.bodyMd.copyWith(color: c.textSecondary),
      ),
    ],
  );

  Widget _failed(AnvColors c) => Semantics(
    liveRegion: true,
    container: true,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Icon(Icons.error_outline_rounded, size: 40, color: c.statusDangerFg),
        const SizedBox(height: AnvSpace.s150),
        Text(
          // Approved W1 copy (SSO callback · FAILED). It names the side that
          // did not finish — the company sign-in — rather than the passive
          // "could not be completed", which said nothing about where it broke.
          'Your company sign-in did not complete',
          textAlign: TextAlign.center,
          style: AnvType.headingSm.copyWith(color: c.textPrimary),
        ),
        const SizedBox(height: AnvSpace.s100),
        Text(
          // Every SSO failure that involves the IdP terminates server-side
          // at POST /auth/sso/:slug/acs. What can fail HERE is the exchange
          // of a single-use code, so the copy describes that hop and claims
          // only the guarantee the code supports (D-029).
          'We could not finish signing you in. The sign-in link is '
          'single-use and expires after two minutes. You are not signed in.',
          textAlign: TextAlign.center,
          style: AnvType.bodyMd.copyWith(color: c.textSecondary),
        ),
        const SizedBox(height: AnvSpace.s250),
        OutlinedButton(
          onPressed: () => context.go('/login'),
          child: const Text('Back to sign in'),
        ),
      ],
    ),
  );
}
