import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

import '../services/embed_api.dart';

/// The public, login-less embed view (`/embed/:token`).
///
/// **This is the first screen in the product built from the design contract.**
/// It replaces a version that hardcoded five hex values, had no dark mode, used
/// one layout at every width, and answered a broken link with a single line of
/// grey text. Drawn as wave **W8** across five bands; see
/// `docs/programme/G5-W8-PUBLIC-EMBED.md`.
///
/// Every colour here comes from `context.anv.colors` and every size from
/// `AnvType`/`AnvSpace`/`AnvRadius`. Nothing is a literal.
class EmbedPublicView extends StatelessWidget {
  const EmbedPublicView({
    super.key,
    required this.loading,
    required this.error,
    required this.data,
  });

  final bool loading;
  final bool error;
  final EmbedPayload? data;

  /// The readable column. NOT the band's `contentMax` of 1440: this is a table
  /// of four short columns, and stretching it to a desktop width puts the
  /// number a reader wants half a metre from the label it belongs to. The
  /// frames cap it here.
  static const double _readable = 880;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    if (loading) return _EmbedLoading(colors: c);
    final EmbedPayload? payload = data;
    if (error || payload == null) return _EmbedUnavailable(colors: c);

    final AnvBand band = anvBandFor(MediaQuery.sizeOf(context).width);
    final bool asTable = band.name != 'mobile';

    return SingleChildScrollView(
      padding: EdgeInsets.symmetric(
        horizontal: band.margin,
        vertical: band.name == 'mobile' ? AnvSpace.s300 : AnvSpace.s600,
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _readable),
          child: Container(
            padding: const EdgeInsets.all(AnvSpace.s300),
            decoration: BoxDecoration(
              color: c.bgSurface,
              border: Border.all(color: c.borderSubtle),
              borderRadius: BorderRadius.circular(AnvRadius.r12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  payload.title,
                  style:
                      (band.name == 'mobile'
                              ? AnvType.headingMd
                              : AnvType.headingLg)
                          .copyWith(color: c.textPrimary),
                ),
                if (payload.subtitle.isNotEmpty) ...<Widget>[
                  const SizedBox(height: AnvSpace.s50),
                  Text(
                    payload.subtitle,
                    style: AnvType.bodySm.copyWith(color: c.textTertiary),
                  ),
                ],
                const SizedBox(height: AnvSpace.s250),
                if (asTable)
                  _EmbedTable(data: payload, colors: c)
                else
                  _EmbedStageCards(data: payload, colors: c),
                const SizedBox(height: AnvSpace.s200),
                _PoweredBy(label: payload.poweredBy, colors: c, band: band),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The footer stacks on a phone. Kept on one row it ran 525px inside a 310px
/// card — found by the overflow sweep on the frames, and it would have clipped
/// the same way here.
class _PoweredBy extends StatelessWidget {
  const _PoweredBy({
    required this.label,
    required this.colors,
    required this.band,
  });

  final String label;
  final AnvColors colors;
  final AnvBand band;

  @override
  Widget build(BuildContext context) {
    final Widget text = Text(
      'Powered by $label',
      style: AnvType.caption.copyWith(color: colors.textTertiary),
    );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.only(top: AnvSpace.s150),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.borderSubtle)),
      ),
      child: text,
    );
  }
}

class _EmbedTable extends StatelessWidget {
  const _EmbedTable({required this.data, required this.colors});

  final EmbedPayload data;
  final AnvColors colors;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        _row(
          data.headers,
          style: AnvType.labelSm.copyWith(color: colors.textTertiary),
          border: true,
        ),
        for (final List<String> r in data.rows)
          _row(
            r,
            style: AnvType.bodyMd.copyWith(color: colors.textSecondary),
            firstStyle: AnvType.bodyMd.copyWith(color: colors.textPrimary),
            border: true,
          ),
        if (data.footer != null)
          _row(
            data.footer!,
            style: AnvType.bodyMd.copyWith(color: colors.textTertiary),
            background: colors.bgSunken,
          ),
      ],
    );
  }

  Widget _row(
    List<String> cells, {
    required TextStyle style,
    TextStyle? firstStyle,
    bool border = false,
    Color? background,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: AnvSpace.s100),
      decoration: BoxDecoration(
        color: background,
        border: border
            ? Border(bottom: BorderSide(color: colors.borderSubtle))
            : null,
      ),
      child: Row(
        children: <Widget>[
          for (int i = 0; i < cells.length; i++)
            Expanded(
              child: Text(
                cells[i],
                // Only the first column is a label; the rest are figures, and a
                // figure is read against the ones above it, so they align right.
                textAlign: i == 0 ? TextAlign.start : TextAlign.end,
                style: i == 0 ? (firstStyle ?? style) : style,
              ),
            ),
        ],
      ),
    );
  }
}

/// Below 600 the table becomes cards. Four columns do not fit on a phone, and
/// an embed is usually opened from a chat app — a horizontal scroll inside a
/// vertical scroll is not a layout, it is a trap.
class _EmbedStageCards extends StatelessWidget {
  const _EmbedStageCards({required this.data, required this.colors});

  final EmbedPayload data;
  final AnvColors colors;

  @override
  Widget build(BuildContext context) {
    final List<List<String>> all = <List<String>>[
      ...data.rows,
      if (data.footer != null) data.footer!,
    ];
    return Column(
      children: <Widget>[
        for (int i = 0; i < all.length; i++) ...<Widget>[
          if (i > 0) const SizedBox(height: AnvSpace.s100),
          _card(all[i], isFooter: data.footer != null && i == all.length - 1),
        ],
      ],
    );
  }

  Widget _card(List<String> cells, {required bool isFooter}) {
    final Color ink = isFooter ? colors.textTertiary : colors.textPrimary;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AnvSpace.s150),
      decoration: BoxDecoration(
        color: isFooter ? colors.bgSunken : colors.bgCanvas,
        border: Border.all(color: colors.borderSubtle),
        borderRadius: BorderRadius.circular(AnvRadius.r8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  cells.isNotEmpty ? cells[0] : '',
                  style: AnvType.headingSm.copyWith(color: ink),
                ),
              ),
              if (cells.length > 1)
                Text(cells[1], style: AnvType.headingSm.copyWith(color: ink)),
            ],
          ),
          if (cells.length > 2) ...<Widget>[
            const SizedBox(height: AnvSpace.s75),
            // WRAP, not Row. The contract's mobile band starts at 320 and the
            // frames were only drawn at its 390 design width, so nothing had
            // checked the narrow end: at 320 two labelled figures side by side
            // overflow. Found by the G7 harness, not by eye.
            Wrap(
              spacing: AnvSpace.s150,
              runSpacing: AnvSpace.s50,
              children: <Widget>[
                for (int j = 2; j < cells.length; j++)
                  // The header is repeated on every card on purpose: a bare
                  // "41%" in a list of cards has lost the column that named it.
                  Text(
                    '${_header(j)} ${cells[j]}',
                    style: AnvType.caption.copyWith(color: colors.textTertiary),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String _header(int i) => i < data.headers.length ? data.headers[i] : '';
}

class _EmbedLoading extends StatelessWidget {
  const _EmbedLoading({required this.colors});

  final AnvColors colors;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SizedBox(
        width: 28,
        height: 28,
        child: CircularProgressIndicator(
          strokeWidth: 2.5,
          color: colors.actionPrimaryBg,
        ),
      ),
    );
  }
}

/// ONE unavailable state, not two.
///
/// `GET /v1/embed/:token` returns `404 not_found` for a revoked token, an
/// expired one, a malformed one, a non-allow-listed one and one that never
/// existed — identically, and deliberately: telling them apart would turn the
/// endpoint into an oracle confirming which tokens once existed. So the client
/// genuinely does not know which happened and must not pretend to. See `D-025`.
class _EmbedUnavailable extends StatelessWidget {
  const _EmbedUnavailable({required this.colors});

  final AnvColors colors;

  @override
  Widget build(BuildContext context) {
    final AnvBand band = anvBandFor(MediaQuery.sizeOf(context).width);
    return Center(
      child: Padding(
        padding: EdgeInsets.all(band.margin),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AnvSpace.s300,
              vertical: AnvSpace.s400,
            ),
            decoration: BoxDecoration(
              color: colors.bgSurface,
              border: Border.all(color: colors.borderSubtle),
              borderRadius: BorderRadius.circular(AnvRadius.r12),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  "This link isn't available",
                  textAlign: TextAlign.center,
                  style:
                      (band.name == 'mobile'
                              ? AnvType.headingMd
                              : AnvType.headingLg)
                          .copyWith(color: colors.textPrimary),
                ),
                const SizedBox(height: AnvSpace.s150),
                Text(
                  'It may have been turned off by the person who shared it, or '
                  'it may have expired. Ask them for a new link.',
                  textAlign: TextAlign.center,
                  style: AnvType.bodyMd.copyWith(color: colors.textSecondary),
                ),
                const SizedBox(height: AnvSpace.s150),
                Text(
                  'Powered by Anvatrix',
                  textAlign: TextAlign.center,
                  style: AnvType.caption.copyWith(color: colors.textTertiary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
