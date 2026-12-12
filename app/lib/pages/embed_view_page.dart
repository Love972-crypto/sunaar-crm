import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

import '../services/embed_api.dart';
import '../widgets/embed_public_view.dart';

/// Public embed page (`/embed/:token`). No shell, no nav, no auth.
class EmbedViewPage extends StatefulWidget {
  const EmbedViewPage({super.key, required this.token});

  final String token;

  @override
  State<EmbedViewPage> createState() => _EmbedViewPageState();
}

class _EmbedViewPageState extends State<EmbedViewPage> {
  EmbedPayload? _data;
  bool _loading = true;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final data = await EmbedApi.fetchPublic(widget.token);
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = true;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // FIRST ADOPTED SCREEN (D-027). `AnvTheme` scopes the contract to this
    // subtree only, so nothing outside `/embed/:token` changes.
    //
    // The background used to be a hardcoded `Colors.white`, which meant the one
    // public page in the product had no dark mode at all while every frame of
    // it was drawn in both. It follows the canvas token now.
    return AnvTheme(
      child: Builder(
        builder: (BuildContext context) => Scaffold(
          backgroundColor: context.anv.colors.bgCanvas,
          body: SafeArea(
            child: EmbedPublicView(
              loading: _loading,
              error: _error,
              data: _data,
            ),
          ),
        ),
      ),
    );
  }
}
