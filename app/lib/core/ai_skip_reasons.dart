// ============================================================================
// Why the agent stayed quiet, in words an owner can act on (23-Aug-2026).
//
// The queue records a machine reason on every message the agent did not answer — `human_active`,
// `budget:monthly_cost`, `awaiting_human`. Until now none of it reached the screen, so a silent
// agent looked like a broken product ("chat bot AI agent kaam nahi kar raha"). These lines are what
// the Activity feed shows instead.
// ============================================================================

class AiSkipExplanation {
  const AiSkipExplanation(this.title, {this.advice, this.needsOwner = false});

  /// What happened, one line.
  final String title;

  /// What to do about it, when there is something to do.
  final String? advice;

  /// True when only the owner/admin can clear it (a switch, a limit, a key).
  final bool needsOwner;
}

/// Reasons whose FULL key says something more useful than its family would.
const Map<String, AiSkipExplanation> _exact = {
  'empty_reply:truncated': AiSkipExplanation(
    'The model ran out of room before writing a reply',
    advice:
        'It spent its whole output budget thinking. Raise “Max reply tokens” on the agent, or pick a '
        'model that does not think out loud.',
    needsOwner: true,
  ),
  'blocked:connection_not_ready': AiSkipExplanation(
    'The channel is not connected right now',
    advice: 'Reconnect WhatsApp / Facebook / Instagram in Integrations. The agent retries on its own once it is back.',
    needsOwner: true,
  ),
  'blocked:stop_after_inbound': AiSkipExplanation(
    'The customer asked to stop while the reply was being written',
    advice: 'Held back deliberately — nothing was sent.',
  ),
  'blocked:recheck_failed': AiSkipExplanation(
    'The consent check could not be completed, so nothing was sent',
    advice: 'Deliberately cautious. If it repeats, it is a database problem worth reporting.',
    needsOwner: true,
  ),
  'blocked:messaging_window_closed': AiSkipExplanation(
    'The 24-hour reply window had closed',
    advice: 'Meta only allows a free reply within 24 hours of the customer’s message. After that it takes an approved template.',
  ),
};

/// `reason` is `ai_reply_jobs.skip_reason` (or the leading part of `last_error`).
AiSkipExplanation aiSkipExplanation(String? reason) {
  final key = (reason ?? '').trim();
  if (key.isEmpty) return const AiSkipExplanation('The agent did not answer this message');
  final exact = _exact[key];
  if (exact != null) return exact;

  // Reasons that carry a suffix: budget:monthly_cost, send:network: …, expired_waiting:cooldown.
  final head = key.contains(':') ? key.split(':').first.trim() : key;

  return switch (head) {
    'superseded' => const AiSkipExplanation(
      'Answered together with the customer’s next message',
      advice:
          'They wrote again before the agent could reply, so it answered the whole thread in one go '
          'instead of sending several replies.',
    ),
    'expired_waiting' => const AiSkipExplanation(
      'Waited for the block to lift, and it never did',
      advice:
          'The agent held this message until the 24-hour reply window ran out. It needs a person now.',
      needsOwner: true,
    ),
    'provider_refusal' => const AiSkipExplanation(
      'The AI provider refused to answer this one',
      advice:
          'Their safety filter blocked it — nothing is wrong with your setup, and the next message is '
          'answered normally.',
    ),
    'stop_keyword_unclear' => const AiSkipExplanation(
      'Sounded like they want messages to stop',
      advice:
          'Not clear enough to opt them out for good, so the agent stepped back and an admin was '
          'notified to decide.',
      needsOwner: true,
    ),
    'no_customer' => const AiSkipExplanation(
      'This number is not saved as a lead',
      advice:
          'Either your plan’s lead limit is full or the number could not be read. The agent only '
          'answers people who have a customer record.',
      needsOwner: true,
    ),
    'no_thread' || 'thread_missing' => const AiSkipExplanation(
      'The chat could not be found',
      advice: 'The conversation was removed or merged before the agent got to it.',
    ),
    'paused_before_send' => const AiSkipExplanation(
      'Someone took the chat over just before the reply went out',
      advice: 'The reply was written but never sent — the person in the chat has it.',
    ),
    'human_replied' || 'human_replied_guess' => const AiSkipExplanation(
      'A person was replying in this chat',
      advice:
          'The agent steps back after someone from the business answers. It comes back on its own — '
          'the wait is set per agent under Advanced → “Minutes the agent stays quiet”.',
    ),
    'human_active' => const AiSkipExplanation(
      'This chat is with a person right now',
      advice: 'Open the chat and press Resume AI to hand it back to the agent immediately.',
    ),
    'awaiting_human' => const AiSkipExplanation(
      'The agent handed this over and is waiting for a person',
      advice:
          'It asked a human to take over (the customer asked for one, or it could not help). It '
          'will not answer again until somebody replies or you press Resume AI.',
      needsOwner: true,
    ),
    'paused_by_admin' => const AiSkipExplanation(
      'The agent is paused for this chat',
      advice: 'Press Resume AI in the conversation to switch it back on.',
      needsOwner: true,
    ),
    'customer_stop' || 'stop_keyword' => const AiSkipExplanation(
      'The customer asked not to be messaged',
      advice: 'Honoured deliberately — the agent will not write to them again.',
    ),
    'cooldown' => const AiSkipExplanation(
      'Too soon after the last reply',
      advice: 'The gap is set per agent under Advanced → “Seconds between replies”.',
    ),
    'daily_reply_cap' => const AiSkipExplanation(
      'This customer hit the daily reply limit',
      advice: 'Raise “Max replies per customer per day” on the agent if this is too tight.',
      needsOwner: true,
    ),
    'budget' => const AiSkipExplanation(
      'The spending limit is used up',
      advice: 'Raise the monthly ₹ cap (or the token caps) on the agent to let it answer again.',
      needsOwner: true,
    ),
    'empty_reply' => const AiSkipExplanation(
      'The model returned nothing',
      advice: 'Usually a one-off. If it repeats, check the instructions and the model in the agent.',
    ),
    'agent_disabled' || 'agent_paused' => const AiSkipExplanation(
      'The agent is switched off',
      advice: 'Turn the “Replying” switch back on for this agent.',
      needsOwner: true,
    ),
    'no_agent' || 'channel_runtime_unavailable' || 'not_bound' => const AiSkipExplanation(
      'No agent is answering this channel',
      advice: 'Open the agent and add this channel under Channels.',
      needsOwner: true,
    ),
    'encryption_unavailable' || 'extra_headers_unreadable' => const AiSkipExplanation(
      'The saved API key could not be read',
      advice: 'Paste the provider key into the agent again.',
      needsOwner: true,
    ),
    'send' => const AiSkipExplanation(
      'The reply was written but could not be sent',
      advice: 'A WhatsApp/Meta send error — check the connection in Integrations.',
      needsOwner: true,
    ),
    'blocked' || 'opted_out' || 'do_not_contact' => const AiSkipExplanation(
      'Messaging rules blocked this reply',
      advice: 'Consent, do-not-contact or the 24-hour window stopped it — the same rules a person follows.',
    ),
    _ => AiSkipExplanation('The agent did not answer — $key'),
  };
}
