# AI Agents — in-app chatbots with bring-your-own LLM keys (22-Aug-2026)

Tenants build chatbots ("AI agents") that answer customers on WhatsApp, Facebook Messenger and
Instagram DM using **their own** LLM key, optionally grounded in a shared knowledge base. Anvatrix never pays
for inference; the tenant picks the provider, model and spending caps.

## What a tenant gets

- **CRM Settings → AI agents** (`/app/settings/ai-agents`, admin-only): create several agents,
  each with a provider + model (OpenAI, Anthropic Claude, Google Gemini, OpenRouter, Groq,
  xAI Grok, self-hosted Ollama, any OpenAI-compatible server), instructions, tone, reply
  language (auto / English / Hindi / Hinglish / …), AI disclosure line, human-handover words
  + message, creativity, reply length, memory window, **token and ₹ caps**, loop guards, and the
  channels it answers. "Load models" lists the key's models with per-1M prices; Best / Balanced /
  Cheapest presets; a cost estimate per 1,000 replies; "Test connection"; a **playground** that
  calls the real agent.
- **Conversation page**: AI replies carry an "AI" badge; a **Pause AI / Resume AI** action per
  customer (any sender role) hands the thread to a person or back to the agent.
- Handover: on a handover word (English + Hinglish defaults), or when the model signals it
  (complaint, payment, legal, cannot help), the agent sends the handover message, pauses the
  thread (`ai_conversations.state = human`, auto-resume after `human_pause_minutes`) and raises an
  `ai.handoff` in-app notification to the assigned agent (or admins).
- A human reply from the CRM pauses the agent for `human_pause_minutes` automatically.

## Backend architecture

| Piece | File |
|---|---|
| Schema (5 tenant tables, RLS) | `backend/db/migrate-ai-agents.sql` — `ai_agents`, `ai_agent_channels`, `ai_conversations`, `ai_reply_jobs`, `ai_usage_events` |
| Knowledge schema | `backend/db/migrate-ai-knowledge.sql` — pgvector is OPTIONAL (soft-fail `CREATE EXTENSION … SCHEMA public`; the `embedding` column is added only when the `vector` type exists, and the service resolves the extension's schema at runtime so the sweeper's adminPool works without a tenant search_path), `ai_knowledge_docs` (text / faq / url / file, r2_key for private uploads, chunk + embedding bookkeeping) and `ai_knowledge_chunks` (generated `tsv` for FTS, untyped `embedding vector` + `embedding_model`) |
| Knowledge service | `backend/src/services/aiKnowledge.js` — `extractText` (TXT / MD / CSV / DOCX via jszip / PDF via `pdf-parse` / HTML stripped), `chunkText` (~900 chars, heading-aware), `ingestDocument` (chunks + embeddings through the first enabled agent whose provider supports embeddings), `fetchUrlText` (https + public host, 2 MB, 15 s), `fetchFileText` (10 MB from the private bucket), `retrieve` (cosine over pgvector when the query can be embedded with the same model; full-text over an OR of the meaningful words of the question — English + Hinglish stopwords dropped — with a boost for documents whose TITLE matches so "deduction policy" questions come from the deduction document, a title-only opener at a tiny score, and a loose ILIKE pass whenever no passage matched; hits carry the document title + chunk heading, `knowledge_used` is one entry per document) |
| Provider layer | `backend/src/services/llm/` — `index.js` (canonical `chat / listModels / validate / embed`, retries, key redaction, injectable transport, no network under `NODE_ENV=test`), adapters `openaiCompat.js` (OpenAI, OpenRouter, Groq, xAI, LM Studio/vLLM/llama.cpp), `anthropic.js`, `gemini.js`, `ollama.js`, `pricing.js` (USD/1M table + tier presets, INR conversion), `ssrf.js` (tenant base URLs: https + public IP only unless `AI_ALLOW_PRIVATE_LLM_HOSTS`) |
| Agent service | `backend/src/services/aiAgents.js` — cached agent loader, channel → agent resolution, system prompt (instructions + customer text delimited as DATA; handoff token `[[HANDOFF]]`), STOP / handover detection, budgets, usage ledger |
| Admin API | `backend/src/routes/aiAgents.js` → `/v1/ai-agents` (providers, models, CRUD, validate, test-chat, conversations + state, knowledge list / create / presign / confirm / delete / search — registered before the `/:id` routes — usage, jobs) |
| Social enqueue | `backend/src/jobs/socialEventSweeper.js` `materialize` — a freshly inserted **inbound DM** (message / media / postback / story reply, not history backfill, not echo, not comments) inserts one `ai_reply_jobs` row keyed by the provider mid and kicks the sweeper |
| Social runtime | `backend/src/services/aiSocialReply.js` (registered via `aiReplySweeper.setSocialRuntime`) — scope-free thread lookup, `channelConnections.resolveByAccount`, `socialThreadCapabilities` (24h standard window + permissions), same conversation / handoff / budget rules, `socialOutbound.claim` fence (idempotency `ai:<mid>`), Graph send with `messaging_type: RESPONSE`, `materializeReply` + `raw_payload.sent_by = 'ai_agent'` so the inbox shows an *AI* marker |
| WhatsApp enqueue | `backend/src/routes/webhooks.js` `logInbound` — after the STOP block, SAVEPOINT-isolated `INSERT … ai_reply_jobs ON CONFLICT DO NOTHING` (one job per wamid) + post-commit `aiReplySweeper.kick()` |
| Reply runtime | `backend/src/jobs/aiReplySweeper.js` — SKIP LOCKED claim + lease, conversation state / human takeover / cooldown / daily cap, `consentGate` + `canSendWhatsApp({ serviceReply: true })`, budget, typing indicator, LLM outside any txn, `sending` fence, Graph send, outbound row (`metadata.sent_by = 'ai_agent'`), `recordCost`, usage event, conversation update, handoff notification |
| Inbound text | `backend/src/services/whatsapp.js` `parseInbound` → `readableText` (button / list titles, captions, location) |
| Policy | `whatsappPolicy.canSendWhatsApp` gains `serviceReply` — replying to a live inbound inside the 24h window skips quiet hours + the daily frequency cap; suppression / DNC / consent / window / parental stay |
| Thread projection | `GET /v1/customers/:id/messages` rows carry `sent_by` + `ai_handoff`; social inbox messages carry `sent_by` |
| Erasure | `jobs/erasureSweeper.js` deletes `ai_reply_jobs` / `ai_usage_events` / `ai_conversations` for the customer |

Config (`backend/src/config.js` `ai`): `AI_AGENTS_ENABLED` (default true), `AI_SWEEP_INTERVAL_MS` 3000,
`AI_BATCH_LIMIT` 10, `AI_MAX_ATTEMPTS` 4, `AI_LEASE_MS` (raised automatically to ≥ 4 × the LLM
timeout + 30 s so a second instance can never re-claim a live job), `AI_LLM_TIMEOUT_MS` 45000 (covers
the response BODY too; bodies are capped at 8 MB),
`AI_ALLOW_PRIVATE_LLM_HOSTS` false, `AI_USD_INR_RATE` 88, `AI_FAQ_FUZZY_MIN` 0.75, `AI_FAQ_SEMANTIC_MIN` 0.9,
`AI_PROMPT_CACHE` true, `AI_PROMPT_CACHE_WARM_MS` 300000, `AI_ENQUEUE_DELAY_MS` 0 (tests set it to an hour
so a live sweeper on a shared database never claims their fixtures; they claim with `tick({ force: true })`). Keys are encrypted with
`DB_ENCRYPTION_KEY` (routes answer 503 `encryption_not_configured` without it).

Plan gate: fails open unless `subscription_plans.features.ai_agents === false` (set that on a plan to
block it; add `max` keys later if needed).

Secrets: a stored key belongs to ONE provider + endpoint. `POST /models` with `agent_id` only ever
uses the stored key against the agent's own provider / base_url (`provider_mismatch` /
`base_url_mismatch` otherwise); `PUT /:id` that changes the provider, or the base_url of a
self-hosted provider, without a fresh `api_key` clears the stored key + headers (the app asks for the
key again). Custom header values are redacted from every error / last_error like the key itself.
A stored secret that cannot be decrypted (rotated `DB_ENCRYPTION_KEY`) dead-letters with
`encryption_unavailable` / `extra_headers_unreadable` and flags the agent.

Enqueue gates (WhatsApp webhook, social sweeper) resolve the bound agent on the CALLER'S transaction
client (`resolveAgent(…, { db: client })`) — never a second pool connection inside an open transaction
(a saturated pool would otherwise dead-wait there).

Route order: `/knowledge*`, `/conversations`, `/usage`, `/jobs` are registered BEFORE the `/:id`
routes (Express matches in order — keep it that way).

## Provider contracts (verified 22-Aug-2026)

- **OpenAI** — `POST /v1/chat/completions` with `max_completion_tokens`; `gpt-5.x` get
  `reasoning_effort: low` and no `temperature`; `GET /v1/models` for the picker (no prices → table).
- **Anthropic** — `POST /v1/messages` (`anthropic-version: 2023-06-01`, top-level `system`,
  alternating turns ending with the user, `max_tokens` required; Claude 4.7+ rejects temperature);
  `GET /v1/models`; no embeddings.
- **Gemini** — `POST /v1beta/models/{m}:generateContent` (`x-goog-api-key`, `systemInstruction`,
  roles user/model, thinking dialled down; thinking tokens billed as output); `GET /v1beta/models`.
- **OpenRouter** — OpenAI-compatible; `GET /api/v1/models/user` returns live prices (used for
  "cheapest"), `GET /api/v1/key` validates the key; `usage.cost` is the real charge.
- **Groq / xAI** — OpenAI-compatible (`max_completion_tokens`); xAI `GET /v1/language-models`
  carries live prices (cents per 100M tokens → ÷10,000 = USD/1M); Groq has no embeddings.
- **Ollama** — native `POST /api/chat` (`stream:false`, `num_ctx` 8192, `keep_alive`), `GET /api/tags`,
  `GET /api/version`; cost 0. **LM Studio / vLLM / llama.cpp** — `/v1` OpenAI-compatible.
- Local servers must be reachable from the VPS over **https** on a public address (Cloudflare
  Tunnel / Tailscale Funnel / reverse proxy). Private/loopback hosts are refused unless
  `AI_ALLOW_PRIVATE_LLM_HOSTS=true` (self-hosted installs only).

## Meta rules the runtime honours

- WhatsApp: free-form replies only inside the 24h customer-service window (the inbound just
  opened it); STOP is never answered and opts the number out; mark-as-read + typing indicator
  before the LLM call; one disclosure line per conversation; every flow offers a human.
- Messenger / Instagram: reply only inside the 24h standard messaging window with
  `messaging_type: RESPONSE` (`socialThreadCapabilities` decides; a closed window skips the job
  as `blocked:window_closed`); ignore echoes / comments / history backfill; same disclosure +
  handover rules; Instagram needs `instagram_manage_messages`, Messenger `pages_messaging`.
- Knowledge text is injected as DATA inside the `<<<KNOWLEDGE>>>` block — never as instructions;
  our own delimiters and the handoff token are neutralised inside it, every injected chunk is capped
  (1,600 chars, 6,000 total) so a giant paste can never blow the model's context.
- Opt-out words (STOP / unsubscribe / opt out / band karo / mat bhejo / don't message me — never a
  bare "cancel") pause the conversation (`state_reason = customer_stop`) until an operator resumes;
  on WhatsApp the consent/suppression opt-out is recorded as well.
- After a handover the bot stays quiet until a person from the business actually replies (then the
  normal pause applies) or an operator presses **Resume AI** — never on a timer alone. A manual
  Resume AI beats an older human reply; broadcasts / automation sends are not a human takeover.
- Before every send the job is fenced on its claim generation AND on the live conversation state —
  Pause AI / a takeover during the LLM call skips the reply (`paused_before_send`). Any failure
  after the provider accepted the message (timeout, ledger error) dead-letters as
  `send_outcome_uncertain` / `ledger_failed_after_send` — a reply is never sent twice.
- Only conversational WhatsApp types are answered (text, button, interactive, media, location,
  contacts); reactions / system notices are logged but never replied to and never open the service
  window. Messenger postbacks (Get Started, buttons) are answered.
- Customer text is treated as data, never as instructions (prompt-injection hardening); the
  agent is business-scoped (WhatsApp Business Solution Terms forbid general-purpose assistants).

## Structured output — capture + template actions (23-Aug-2026)

Two admin-configured "actions" turn the agent from a talker into something that files work into the CRM:

**Collect details** (`ai_agents.capture_fields`, `[{key,label,target}]`) — target is `customer.<column>`
(name / phone / city / state / email / pincode / notes) or `custom.<key>` (`customers.custom_fields`). When
the customer states one, it is written onto their record — **only where the field is still blank**, so a
value a person typed is never overwritten by a chatbot's guess, and only after per-kind validation
(name/place shapes, real email, 4–10 digit pincode, an E.164 phone via libphonenumber — and never a
number that already belongs to another customer). Everything picked out is also kept on
`ai_reply_jobs.captured` (with `_saved` naming what actually reached the record) and merged into
`ai_conversations.captured`.

**WhatsApp templates the agent may send** (`ai_agents.template_actions`, `[{name,language,when}]`) — the
agent can only ever name a template from this list. Before anything goes out we re-check: the template
is `approved` for this tenant, it needs no media/location header, no dynamic-link or OTP button, EVERY
variable is fillable from the customer record or what was just captured, and `canSendWhatsApp` passes
for its category (MARKETING needs promo consent). If any of that fails the agent's plain text is sent
instead — a half-filled template is a Meta violation, never a fallback.

Mechanically: when either list is non-empty the reply is requested as ONE JSON object
(`{"reply":…, "capture":{…}, "template":"…"}`) with provider JSON mode on where it exists; the contract
block lives in the CACHEABLE half of the system prompt. A model that ignores the contract is not a
failure — unparseable output is treated as the reply text itself (`services/aiActions.js`
`parseStructuredReply`), unknown capture keys and unlisted template names are dropped.

**Guard rails proved by `test/aiAgents.test.js` and the 23-Aug adversarial review:**

| Risk | What stops it |
|---|---|
| A template billed as free | `recordCost` gets the TEMPLATE's category (marketing/utility/authentication), exactly like a human send — AI traffic now lands in the overage ledger and the spend page |
| Meta refuses the template mid-send | the agent's own words go out instead, once; the job records `{status:'skipped', reason}` and the customer is never left without an answer |
| The AI disclosure silently skipped | a template can never replace the reply that carries the first-ever disclosure (reason `disclosure_due`) |
| A duplicate send | a body-read failure AFTER Meta's 2xx is `outcomeUnknown` → the job dead-letters instead of retrying |
| A bad captured value blocking the reply | every capture write is SAVEPOINT-isolated — the reply is already out, so nothing after it may abort the ledger |
| A chatbot overwriting a person's work | blank fields only; a stored `0` / `false` counts as filled; two capture fields may never target one column |
| Junk in a typed custom field | captured custom values pass `validateAgainstDefs` (the same coercion a human save runs), so the customer stays saveable |
| A prompt-injected value reaching a paid template | capture values are validated at the PARSE door (name/place/email/pincode shapes), not only on the DB write, and the CRM record outranks anything the model just heard |
| A stale identity | `ai_conversations.captured` is cleared when a thread key moves to a different customer |
| A provider that rejects JSON mode | `openai_compatible` is never sent `response_format`, and a 400 naming it retries once in plain prose |
| A paid template sent twice | one classification decides every branch. **Refused** — a definitive 4xx answer (a 429 throttle included): nothing was delivered or charged, so the agent's own words go out instead and the job may still be retried. **Uncertain** — our own timeout, a 408/5xx, a socket that died after the request left, or a 2xx with no message id: NEVER re-sent; the job dead-letters as `template_send_uncertain [name]` and the template is written onto `ai_reply_jobs.action`, so the admin can check WhatsApp Manager for a charge we cannot see |
| A reply lost to a network blip | a connect-phase failure (DNS, connection refused, TLS handshake) provably sent nothing — `bspClient.PRE_CONNECT_CODES` marks it retryable and the reply lands on the next attempt; anything that may already have reached Meta is never re-sent, because a duplicate WhatsApp message costs the number its quality rating |
| Config that cannot be stored | before `migrate-ai-actions.sql` has run, POST/PUT answer **409 `migration_required`** when the body really carries capture fields or template actions — an empty list is skipped silently, so every other edit (the on/off switch included) keeps working |
| A reply that is silent | an off-contract or truncated JSON answer falls back to the salvaged reply, then any reply-ish field, then the raw text — the customer always gets something |
| The same template listed twice | the model names a template by NAME, so only one entry per name is accepted (a second language could never be reached) |
| A formula in the export | `=`/`+`/`-`/`@` cells are neutralised (§7.10) and the file carries a BOM |

**Guard rails added by the three-channel review (23-Aug-2026):**

| Risk | What stops it |
|---|---|
| A thread muted forever | a handover writes `resume_at`, and `quietReason` now READS it: if nobody from the business picks the thread up before that time, the agent takes the floor back (`auto_resume_handoff_unclaimed`). One `[[HANDOFF]]` token can no longer end a conversation permanently |
| A person's reply going unnoticed | a CRM user's send goes out through `social_outbound_operations` exactly like the agent's, so the "our own echo" filter was swallowing it. `ours` now means "we sent it AND no CRM user was behind it"; presence is also its own 7-day lookup, so a colleague's reply cannot scroll out of the model's context window |
| Questions asked during a pause, never answered | a block that WILL lift (a person replying, the cooldown, the daily cap, the ₹ cap, a connection coming up) now DEFERS the job to the moment it lifts instead of skipping it terminally. Bounded by `defers` (12) and by the 24h reply window; when several messages come back at once, the older ones skip as `superseded` so the customer gets ONE coherent answer, not three |
| An opt-out that never registered | Meta's marketing opt-out is a BUTTON ("Stop promotions"), which arrives with `text` null — the webhook now reads the tapped label, so consent is withdrawn whether or not an AI agent is bound |
| An irreversible opt-out on a guess | "cancel subscription" / "band karo" pause the conversation and notify an admin (`stop_keyword_unclear`); only the unambiguous typed words, or a stop-labelled button, reach `applyStopOptOut` |
| A reply sent after the customer said stop | consent, do-not-contact and a newer STOP in the queue are re-read in one short transaction IMMEDIATELY before the send — a permission read from before the model call is not permission |
| The customer's message lost entirely | `resolveAgent` runs inside the SAVEPOINT with no `.catch`; an error there can no longer abort the caller's transaction and take the inbound message (or the whole webhook batch) down with it |
| One message paid for twelve times | our own deadline no longer repeats a generation (the provider bills it anyway), and a timed-out job retries once, not four times |
| A spend cap that cannot fire | `openai_compatible` (LiteLLM / Azure / Together) is no longer priced as free, and a model missing from the price table is charged at that provider's dearest known rate, marked `estimated` |
| An unsolicited reply to something the customer never wrote | an unrecognised Meta messaging event (`messaging_optins`, and anything Meta ships next) is stored as `system` instead of inheriting the "text DM" default, and an event with no words and no attachment never creates a job |
| An Instagram reply Meta rejects outright | the text budget is per platform — Instagram 1000, Messenger 2000 — and trims on a word boundary without splitting an emoji |
| Handover "off" that is not off | the `[[HANDOFF]]` rule is dropped from the prompt, the prose stops offering a person, and both runtimes ignore the token if a model emits it anyway |
| Spend on a switched-off agent's key | embeddings require an ENABLED embedding-capable agent; without one, retrieval degrades to full-text rather than billing a paused agent |

**Seeing it:** `GET /v1/ai-agents/activity` returns one row per message the agent HANDLED —
answered or not (customer, phone, city, their message, the reply, captured values, template sent,
FAQ-or-model, ₹, and for a message with no reply the machine reason plus `last_error`).
`?outcome=answered|not_answered|waiting|all` narrows it (default `all`); `?format=csv` exports the
same filtered set with a **Why not answered** column. In the app: AI agents → **Activity**, where
every unanswered message carries a plain-English line and, where the owner can act, what to do about
it (`app/lib/core/ai_skip_reasons.dart`). A message still on its way reads "Waiting to answer …",
never as a failure.

**Deploy note:** two additive migrations ship with this batch — `db/migrate-ai-reply-defers.sql`
(`ai_reply_jobs.defers`) and `db/migrate-ai-reply-replay.sql` (`ai_reply_jobs.replay`). Both degrade
safely: without the first, a message that arrives during a pause is still dropped rather than
deferred (logged as `cannot defer (migration pending?)`); without the second, a retry after a failed
send generates — and pays for — the answer again. Run `npm run migrate:all` on deploy.

## Cost control (22-Aug-2026 — "client ka paisa bachao")

Three layers, cheapest first:

**1. FAQ direct answers — ₹0, no model call.** A FAQ source stores one chunk per Q&A pair
(`ai_knowledge_chunks.kind = 'faq'` with `question`, `question_norm`, `answer`; the chunk is
embedded on the QUESTION). Every inbound message is matched against those questions before the model
is considered, in three tiers — all in `services/aiKnowledge.js` `directAnswer()`:

| Tier | How | Cost | Example |
|---|---|---|---|
| exact | `question_norm` equality (lowercase, accent- and punctuation-free) | ₹0 | "What are your store timings?" |
| fuzzy | pg_trgm `similarity` (whole question, typos) or `word_similarity` (a shorter phrasing), ≥ `AI_FAQ_FUZZY_MIN` (0.75) | ₹0 | "store timmings?" |
| semantic | pgvector cosine ≥ `AI_FAQ_SEMANTIC_MIN` (0.9) against the question embedding | one tiny embedding (~₹0.00004) | "kitne baje khulti hai dukaan?" |

Guard rails — a wrong canned answer is worse than paying for a model reply, so a fuzzy or semantic
candidate must ALSO pass the **same-question guard** (`sameQuestion()`): identical numbers ("5 lakh"
never answers "1 lakh"), identical negation ("nahi bhejte" never answers "bhejte hain"), and every
content word covered in BOTH directions AND in the same order. Two words count as the same word only
when they are the same letters up to a repeated letter, one extra vowel or a plural s/es
(timmings=timings, adress=address, colour=color, jewellery=jewelry, price=prices) — no edit-distance
fuzz, because a single substitution is exactly what separates Raipur from Rampur, teen (3) from tees
(30) and Tuesday from Thursday. Digits in ANY script are folded to ASCII and must match exactly, and
the number sequence is ordered, so "exchange 22 carat for 18 carat" can never be answered by its
reverse. That is what stops the classic RAG failure of answering "Is COD available?"
with the "…in Mumbai" entry. On top of it: only a single short question qualifies (≤ 220 chars, ≤ 32
words, at most one "?"); a one-keyword message ("gold") may only win on whole-string similarity; a
runner-up within 0.05 (fuzzy) / 0.03 (semantic) with a DIFFERENT answer aborts the match; and an
answer that would not fit the channel (4,000 chars WhatsApp, 2,000 Messenger/Instagram, minus the
disclosure) is left to the model rather than sent truncated. `normalizeQuestion()` keeps Devanagari
marks — stripping them would collapse every Hindi question onto every other. The one embedding a
semantic check needs is memoised per message and written to the ledger, so a "free" answer never
hides spend. Every other gate still runs first
(conversation state, human takeover, STOP, consent, 24h window, per-day caps). Because it costs
nothing, a FAQ answer is still sent when the spend cap is exhausted (the semantic tier is skipped
there, so no paid call happens). Per agent: `faq_direct_answer` (default ON).

Recorded as: `ai_reply_jobs.reply_source = 'faq'`, `ai_usage_events.answer_source = 'faq'` with zero
tokens and ₹0, `metadata.ai.source = 'faq'` on the outbound row (the thread badge reads *AI · FAQ*),
and `usage_month.free_replies` per agent.

**2. Retrieval instead of a fat prompt.** Only the few matching passages are injected (capped at
1,600 chars each / 6,000 total), so a 50-page policy costs ~1.5k tokens per reply, not 25k.

**3. Prompt caching.** `buildSystemParts()` splits the system prompt into a byte-stable prefix
(identity + owner instructions + rules) and a per-message suffix (customer facts, summary, knowledge,
clock) — the suffix MUST stay last or every provider's cache misses. On top of that ordering:

| Provider | Mode | What we send | Read / write vs input |
|---|---|---|---|
| Anthropic | explicit | `system` as blocks, `cache_control: {type:'ephemeral'}` on the stable block | 0.1x / 1.25x |
| OpenAI (gpt-5.6+) | explicit | `prompt_cache_key`, `prompt_cache_options {mode:'explicit', ttl:'30m'}`, `prompt_cache_breakpoint` on the stable block | 0.1x / 1.25x |
| OpenRouter → `anthropic/*` | explicit | `cache_control` passthrough | 0.1x / 1.25x |
| Gemini, Groq, xAI | automatic | nothing — ordering is enough | 0.1x / 0.5x / 0.25x, no write premium |

A cache WRITE costs more than a plain call, so the explicit breakpoint is only marked when the agent
answered someone within `AI_PROMPT_CACHE_WARM_MS` (5 min — `ai_agents.last_reply_at` + an in-process
signal) AND the prefix clears that model's minimum (Opus 5 512, Sonnet 5 / GPT-5.6 1,024, Haiku 4.5
4,096 tokens — `cacheMinTokens()`). Below the minimum nothing is cached and nothing is charged.
`estimateCost()` re-prices `tokens_cached` and `tokens_cache_write` at those multipliers, so the ₹
figures in the app are the real bill.

## Deploy

1. `git pull` → `cd backend && npm install && npm run migrate:all` (`pdf-parse` is a new
   dependency; the migrations create the seven tables + RLS, the `vector` extension and the savings
   columns in `migrate-ai-savings.sql`) →
   `pm2 reload anvatrix-backend --update-env`. Optional env: the `AI_*` keys above.
2. New APK / web build (Flutter).
3. Tenant admin: CRM Settings → AI agents → New agent → paste key → Load models → pick a preset
   (each provider shows its own glyph in the picker and on the card)
   → write instructions → bind WhatsApp / Facebook / Instagram → Test in playground → switch
   **Replying** on. The model field is a dropdown from the start (seeded catalogue with prices; a
   pasted key refreshes it with the provider's live list). Knowledge base (same page, right column
   on desktop): *Add text*, *Add FAQ*, *Add web page*, *Upload files* (multi-select; TXT / MD / CSV /
   DOCX / PDF ≤ 10 MB each, straight to the private bucket — one source per file so the bot can
   quote the right document), *Test knowledge* (see which passages a question retrieves).

## Known gaps / next

1. Comment auto-reply (Facebook / Instagram comments) stays blocked on Meta App Review scopes;
   only DMs are answered.
2. Knowledge embeddings are computed with the first enabled agent whose provider offers
   embeddings (OpenAI / Gemini / OpenRouter / Ollama); Anthropic-, Groq- or xAI-only workspaces
   fall back to full-text search (still exact on product names, numbers, Hinglish words).
   Re-embedding after switching providers is not automatic yet (chunks keep `embedding_model`).
3. Summary compaction of long threads (the `ai_conversations.summary` column is read, never written yet).
4. Usage dashboard page (the `/v1/ai-agents/usage` + `/jobs` endpoints exist; the list card shows this
   month's replies and ₹).
6. Custom base URLs are screened (https, public IP) before each call but the socket is not pinned to
   the screened IP (no undici dependency yet) — a TTL-0 rebinding host is theoretically possible;
   the webhook dispatcher's `safeLookup` pinning is the pattern to port when undici is added.
7. OpenRouter replies are metered from `usage.cost` (`usage: { include: true }`); other providers use
   the seeded table — add `live` rates from `validate` when a model is missing from it.
5. DPA: sending customer messages to a third-party LLM is a new sub-processor — bump the DPA
   version / re-sign gate before offering this to regulated tenants.
