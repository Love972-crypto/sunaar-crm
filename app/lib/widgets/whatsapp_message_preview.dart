import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../models/whatsapp_template.dart';

/// The single WhatsApp-style message preview used by the template composer, the send-time
/// fill sheet, and the template details sheet (22-Aug-2026). Renders the header (text / image /
/// video / document / location), the body with `{{variables}}` highlighted or substituted, the
/// footer, and the button block exactly as the customer sees them on WhatsApp. Its chat-wash and
/// bubble colours are intentionally WhatsApp's (the preview imitates the customer's phone, not
/// our theme) — identical in light and dark mode so the preview stays truthful.
class WhatsAppMessagePreview extends StatelessWidget {
  const WhatsAppMessagePreview({
    super.key,
    required this.body,
    this.headerType,
    this.headerText,
    this.headerMediaUrl,
    this.headerMediaName,
    this.footerText,
    this.buttons = const [],
    this.values = const {},
    this.headerValues,
    this.locationName,
    this.locationAddress,
    this.buttonValues = const {},
    this.placeholder = 'Your message will appear here as you type…',
    this.maxBubbleWidth = 290,
  });

  final String body;
  final String? headerType; // TEXT | IMAGE | VIDEO | DOCUMENT | LOCATION | null
  final String? headerText;
  final String? headerMediaUrl;
  final String? headerMediaName;
  final String? footerText;
  final List<WaTemplateButton> buttons;

  /// Variable values already known (send-time fill). Unfilled keys render highlighted.
  final Map<String, String> values;

  /// Values for the header's variable when they differ from the body's (a positional header
  /// `{{1}}` is a separate parameter from body `{{1}}`). Defaults to [values].
  final Map<String, String>? headerValues;

  final String? locationName;
  final String? locationAddress;

  /// Button index → filled value (dynamic link suffix / OTP code) for the button labels.
  final Map<int, String> buttonValues;
  final String placeholder;
  final double maxBubbleWidth;

  static const _ink = Color(0xFF111B21); // WhatsApp primary ink
  static const _muted = Color(0xFF667781);
  static const _action = Color(0xFF00A5F4); // WhatsApp action-link blue

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: const Color(0xFFE5DDD5), // classic WhatsApp chat wash
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxBubbleWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _bubble(),
              if (buttons.isNotEmpty) ...[
                const SizedBox(height: 3),
                _buttonsBlock(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _bubble() {
    const bodyStyle = TextStyle(color: _ink, fontSize: 14, height: 1.4);
    final header = (headerText ?? '').trim();
    final footer = (footerText ?? '').trim();
    final text = body.trim();
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(4),
          topRight: Radius.circular(10),
          bottomLeft: Radius.circular(10),
          bottomRight: Radius.circular(10),
        ),
        boxShadow: [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 3,
            offset: Offset(0, 1),
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (headerType == 'IMAGE' ||
              headerType == 'VIDEO' ||
              headerType == 'DOCUMENT')
            _mediaHeader(),
          if (headerType == 'LOCATION') _locationHeader(),
          if ((headerType == null || headerType == 'TEXT') && header.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text.rich(
                TextSpan(
                  style: const TextStyle(
                    color: _ink,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                  ),
                  children: _spans(
                    header,
                    const TextStyle(
                      color: _ink,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                    headerValues ?? values,
                  ),
                ),
              ),
            ),
          Text.rich(
            TextSpan(
              style: text.isEmpty
                  ? bodyStyle.copyWith(
                      color: AppColors.hintText,
                      fontStyle: FontStyle.italic,
                    )
                  : bodyStyle,
              children: text.isEmpty
                  ? [TextSpan(text: placeholder)]
                  : _spans(text, bodyStyle, values),
            ),
          ),
          if (footer.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                footer,
                style: const TextStyle(
                  color: _muted,
                  fontSize: 11.5,
                  height: 1.3,
                ),
              ),
            ),
          const Padding(
            padding: EdgeInsets.only(top: 3),
            child: Align(
              alignment: Alignment.centerRight,
              child: Text(
                '12:30',
                style: TextStyle(color: Color(0xFF94A3B0), fontSize: 10),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Variables render as filled values when known, otherwise as highlighted placeholders.
  List<InlineSpan> _spans(
    String text,
    TextStyle base,
    Map<String, String> map,
  ) {
    final spans = <InlineSpan>[];
    var last = 0;
    for (final m in waTemplateVariableRe.allMatches(text)) {
      if (m.start > last) {
        spans.add(TextSpan(text: text.substring(last, m.start)));
      }
      final key = m.group(1)!;
      final value = map[key];
      if (value != null && value.trim().isNotEmpty) {
        spans.add(
          TextSpan(
            text: value,
            style: base.copyWith(fontWeight: FontWeight.w700),
          ),
        );
      } else {
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 1),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppRadius.sm),
              ),
              child: Text(
                waIsPositionalKey(key) ? '{{$key}}' : key.replaceAll('_', ' '),
                style: base.copyWith(
                  color: AppColors.primary,
                  fontWeight: FontWeight.w700,
                  fontSize: (base.fontSize ?? 14) - 1,
                ),
              ),
            ),
          ),
        );
      }
      last = m.end;
    }
    if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
    return spans;
  }

  Widget _mediaHeader() {
    final url = headerMediaUrl;
    if (headerType == 'IMAGE') {
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Container(
            height: 130,
            width: double.infinity,
            color: const Color(0xFFE9EDF0),
            child: url != null
                ? Image.network(
                    url,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const Center(
                      child: Icon(
                        Icons.broken_image_outlined,
                        color: Color(0xFF94A3B0),
                      ),
                    ),
                  )
                : const Center(
                    child: Icon(
                      Icons.image_outlined,
                      size: 30,
                      color: Color(0xFF94A3B0),
                    ),
                  ),
          ),
        ),
      );
    }
    final isVideo = headerType == 'VIDEO';
    final label =
        headerMediaName ??
        (url != null
            ? Uri.tryParse(url)?.pathSegments.lastOrNull ??
                  (isVideo ? 'Video' : 'Document')
            : (isVideo ? 'Video' : 'Document.pdf'));
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFF0F2F5),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          children: [
            Icon(
              isVideo ? Icons.play_circle_outline : Icons.description_outlined,
              size: 18,
              color: const Color(0xFF54656F),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: _ink, fontSize: 13),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _locationHeader() {
    final name = (locationName ?? '').trim();
    final address = (locationAddress ?? '').trim();
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Container(
          color: const Color(0xFFE4EDE6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 92,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    CustomPaint(
                      size: const Size(double.infinity, 92),
                      painter: const _MapGridPainter(),
                    ),
                    const Icon(
                      Icons.location_on_rounded,
                      color: Color(0xFFE53935),
                      size: 34,
                    ),
                  ],
                ),
              ),
              Container(
                color: const Color(0xFFF0F2F5),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name.isEmpty ? 'Location' : name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: _ink,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      address.isEmpty ? 'Pin is set when you send' : address,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: _muted, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buttonsBlock() {
    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.all(Radius.circular(10)),
        boxShadow: [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 3,
            offset: Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        children: [
          for (int i = 0; i < buttons.length; i++) ...[
            if (i > 0)
              const Divider(height: 1, thickness: 1, color: Color(0xFFEDEDED)),
            _previewButton(i, buttons[i]),
          ],
        ],
      ),
    );
  }

  Widget _previewButton(int index, WaTemplateButton b) {
    final icon = switch (b.type) {
      WaButtonType.url => Icons.open_in_new,
      WaButtonType.phoneNumber => Icons.call,
      WaButtonType.copyCode => Icons.content_copy,
      WaButtonType.catalog => Icons.storefront_outlined,
      WaButtonType.quickReply || WaButtonType.unknown => Icons.reply,
    };
    final filled = buttonValues[index];
    final label = b.type == WaButtonType.copyCode && filled != null
        ? 'Copy code · $filled'
        : b.displayText;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 15, color: _action),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: _action,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A faint street grid behind the location pin — purely illustrative.
class _MapGridPainter extends CustomPainter {
  const _MapGridPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFFC8D8CC)
      ..strokeWidth = 1;
    for (double x = 12; x < size.width; x += 26) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (double y = 10; y < size.height; y += 22) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
    final road = Paint()
      ..color = const Color(0xFFFFFFFF)
      ..strokeWidth = 5;
    canvas.drawLine(
      Offset(0, size.height * 0.62),
      Offset(size.width, size.height * 0.38),
      road,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
