// ============================================================================
// WhatsApp delivery failures, in words an owner can act on (23-Aug-2026).
//
// Meta answers a failed send with a numeric code and a sentence written for developers — often the
// SAME sentence three times ("This message was not delivered to maintain healthy ecosystem
// engagement."). Showing that raw is how a campaign screen ends up looking broken when nothing is
// broken at all: the message was accepted, then Meta chose not to deliver it.
//
// This maps the codes a campaign actually hits onto: what happened, and what to do next. Anything
// unmapped falls back to Meta's own text — never invent a reason we do not know.
// ============================================================================

class WhatsAppFailure {
  const WhatsAppFailure(this.title, {this.advice, this.recoverable = true});

  /// What happened, in one line.
  final String title;

  /// What the owner can do about it. Null when there is nothing useful to say.
  final String? advice;

  /// Whether sending to this person can work later (false = fix the template/account first).
  final bool recoverable;
}

/// Meta's code → a human explanation. `null` when we have no mapping (caller shows Meta's text).
WhatsAppFailure? whatsAppFailureFor(String? code) {
  final key = (code ?? '').trim();
  if (key.isEmpty) return null;
  return switch (key) {
    // ── Meta chose not to deliver (nothing is broken on our side) ──────────────────────────────
    '131049' => const WhatsAppFailure(
      'Meta held this marketing message back',
      advice:
          'Marketing templates are dropped when the person has not been messaging you. Ask them to '
          'write to you once, then send — or use a Utility template, which is not limited this way.',
    ),
    '130472' => const WhatsAppFailure(
      'Meta held this marketing message back',
      advice:
          'This number is in a Meta delivery experiment for marketing messages. Utility templates '
          'are not affected.',
    ),
    // ── The person / their number ──────────────────────────────────────────────────────────────
    '131026' => const WhatsAppFailure(
      'This number cannot receive the message',
      advice:
          'The number may not be on WhatsApp, or it has blocked your business. Check the number and '
          'remove it from the audience.',
    ),
    '131021' => const WhatsAppFailure(
      'You cannot message your own WhatsApp number',
      advice: 'Send the test to a different number.',
    ),
    '470' || '131047' => const WhatsAppFailure(
      'The 24-hour reply window has closed',
      advice:
          'Free-form messages only reach a person within 24 hours of their last message. Send an '
          'approved template instead.',
    ),
    // ── The template ───────────────────────────────────────────────────────────────────────────
    '132000' => const WhatsAppFailure(
      'The template needs a different number of values',
      advice: 'It was edited in Meta — open the template, check its variables and send again.',
      recoverable: false,
    ),
    '132001' => const WhatsAppFailure(
      'This template does not exist in that language',
      advice: 'Pick an approved template and language pair, then send again.',
      recoverable: false,
    ),
    '132005' => const WhatsAppFailure(
      'The filled-in template is too long for WhatsApp',
      advice: 'Shorten the values going into the template.',
      recoverable: false,
    ),
    '132007' => const WhatsAppFailure(
      'A value breaks WhatsApp formatting rules',
      advice: 'Remove line breaks, tabs and repeated symbols from the values.',
      recoverable: false,
    ),
    '132012' => const WhatsAppFailure(
      'A value does not match the format the template expects',
      advice: 'Check the variable formats (dates, amounts, links) and send again.',
      recoverable: false,
    ),
    '132015' => const WhatsAppFailure(
      'Meta paused this template for quality',
      advice:
          'Too many people reported or ignored it. Use another template while it recovers, and '
          'review the wording.',
      recoverable: false,
    ),
    '132016' => const WhatsAppFailure(
      'Meta disabled this template',
      advice: 'It cannot be used again — create a new template.',
      recoverable: false,
    ),
    // ── The WhatsApp account ───────────────────────────────────────────────────────────────────
    '131031' || '368' => const WhatsAppFailure(
      'Your WhatsApp account is restricted right now',
      advice:
          'Open Account Quality in WhatsApp Manager. Sending resumes once Meta lifts the '
          'restriction.',
      recoverable: false,
    ),
    '131042' => const WhatsAppFailure(
      'Billing is not set up for this WhatsApp account',
      advice: 'Add a payment method to the business account in WhatsApp Manager, then send again.',
      recoverable: false,
    ),
    '130429' || '131048' => const WhatsAppFailure(
      'You sent faster than Meta allows',
      advice: 'Nothing is wrong with the message — try the remaining recipients again shortly.',
    ),
    '131053' => const WhatsAppFailure(
      'Meta could not read the media in this template',
      advice: 'Re-upload the header image or document and send again.',
      recoverable: false,
    ),
    '133010' || '133004' || '133005' || '133009' => const WhatsAppFailure(
      'This WhatsApp number is not ready to send',
      advice: 'Finish number registration in Integrations → Connect WhatsApp, then send again.',
      recoverable: false,
    ),
    '100' || '131000' => const WhatsAppFailure(
      'Meta rejected the request',
      advice: 'Retry once; if it repeats, re-check the template and the connection.',
    ),
    _ => null,
  };
}

/// Meta repeats itself across title / message / details. Collapse near-identical sentences so the
/// same line is never shown three times. (The server does this too — this covers older rows.)
String? tidyMetaDetail(String? detail) {
  final raw = (detail ?? '').trim();
  if (raw.isEmpty) return null;
  final kept = <String>[];
  final seen = <String>[];
  for (final part in raw.split('·')) {
    final value = part.trim();
    if (value.isEmpty) continue;
    final key = value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    if (seen.any((s) => s == key || s.contains(key) || key.contains(s))) continue;
    seen.add(key);
    kept.add(value);
  }
  return kept.isEmpty ? null : kept.join(' · ');
}
