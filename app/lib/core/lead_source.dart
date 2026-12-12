import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

// ============================================================================
// Canonical lead-source presentation (Day 119). ONE place that turns a raw `source` enum value into
// a human label / icon / brand colour, so the Source Performance report (and future source-aware
// surfaces) never re-derive labels with a naive replaceAll('_',' ') — which would render
// 'fb_lead_ads' as 'Fb lead ads' and contradict the rest of the app.
//
// NOTE Customer.sourceLabel (models/customer.dart) intentionally stays NULLABLE — the inbox chip
// hides for sources it doesn't brand. This report instead needs an EXHAUSTIVE, never-null label
// (every cohort lead lands in a row, including 'manual', CSV imports, and the LEFT-JOIN 'unknown'
// bucket), so [leadSourceLabel] always resolves to something readable.
// ============================================================================

/// Exhaustive, never-null label for a lead `source` value (null / '' / unmapped → 'Direct / Unknown').
String leadSourceLabel(String? source) => switch (source) {
  'fb_lead_ads' => 'Facebook',
  'facebook_message' => 'Facebook Messenger',
  'instagram_dm' => 'Instagram',
  'web_form' => 'Website',
  'whatsapp_inbound' => 'WhatsApp',
  'google_sheets' => 'Sheets',
  'webhook' => 'Webhook',
  'manual' || 'ui' => 'Manual',
  'excel_import' || 'bulk_import' => 'CSV import',
  'referral' => 'Referral',
  'phone_call' => 'Phone',
  'system' => 'System',
  _ => 'Direct / Unknown',
};

/// Brand icon for a source (no BuildContext needed). Mirrors the inbox chip, extended for the
/// report-only sources (imports / referral / phone / manual).
IconData leadSourceIcon(String? source) => switch (source) {
  'fb_lead_ads' => Icons.facebook,
  'facebook_message' => Icons.facebook,
  'instagram_dm' => FontAwesomeIcons.instagram.data,
  'web_form' => Icons.public_outlined,
  'whatsapp_inbound' => FontAwesomeIcons.whatsapp.data, // the brand glyph, never a generic bubble
  'google_sheets' => Icons.table_chart_outlined,
  'webhook' => Icons.webhook_outlined,
  'excel_import' || 'bulk_import' => Icons.upload_file_outlined,
  'referral' => Icons.group_outlined,
  'phone_call' => Icons.call_outlined,
  'manual' || 'ui' => Icons.edit_outlined,
  'system' =>
    Icons
        .settings_outlined, // distinct from the 'unknown' bucket below (label is 'System')
  _ => Icons.campaign_outlined, // 'unknown' / unmapped → "Direct / Unknown"
};

/// Brand colour for a source, or [fallback] (pass a theme neutral) for sources without one.
Color leadSourceColor(String? source, Color fallback) => switch (source) {
  'fb_lead_ads' => const Color(0xFF1877F2),
  'facebook_message' => const Color(0xFF1877F2),
  'instagram_dm' => const Color(0xFFE1306C),
  'whatsapp_inbound' => const Color(0xFF25D366),
  'google_sheets' => const Color(0xFF188038),
  'webhook' => const Color(0xFF6366F1),
  _ => fallback,
};
