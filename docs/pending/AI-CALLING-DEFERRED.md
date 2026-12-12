# ⏸️ PENDING — AI Calling features (transcription / summary / sentiment / follow-up)

> **Status:** DEFERRED / parked — **2026-06-28, Vipin's decision.**
> **Reason:** per-call API/GPU cost. Cannot be absorbed at flat per-seat pricing right now (no budget).
> Rebuild later as a **paid Enterprise add-on / when a customer pays for it.**

---

## Kya park hua (what's deferred — removed from active apptask)

The AI features that process **CALL RECORDINGS** (all carry per-call API/GPU cost):

- **D161** — Whisper/ASR call transcription (English + Hindi + Hinglish)
- **D162** — Speaker diarization (agent vs customer)
- **D163** — Claude 5-bullet call summary
- **D164** — Action-item extraction → suggested tasks
- **D165** — Sprint 33 review
- **D168** — Sentiment on call recordings → flag negative for manager
- **D169** — AI follow-up suggestions (Claude)

## Kya ACTIVE rehta hai (still being built — NOT parked)

- **D166 / D167 — Lead scoring** (pure SQL, **ZERO API/server cost**). Stays in `apptask.md`.

---

## Why parked — cost reality (simple)

- Transcription/AI cost is **per-minute** and scales with call **volume**, NOT per-seat.
- At flat pricing (Growth ₹999, up to 50 users), a busy tenant's AI bill can be **9×–45× the
  subscription** → margin-negative. Modelled: 50-agent tenant ≈ ₹44,000/mo of transcription vs ₹999.
- Anvatrix has **no budget to absorb this now.**

---

## When to revisit + how to build it CHEAPLY (the plan for later)

Build **only** when a paying customer wants it, as an **opt-in paid add-on.** Cost-safe rules (from the
26-agent review):

1. **OFF by default + per-tenant opt-in.** No audio leaves the server until the tenant turns it ON.
2. **Only `is_important`-flagged calls** transcribe → ~**95% volume cut** (₹44,000 → ~₹2,300).
3. **Customer pays** — included minute quota per tier + overage billed in ₹ on the Anvatrix invoice.
   **Reuse the existing WhatsApp cost spine** (`messagingCosts.js` → `recordCost`/`computeOverage`/
   `runOverage`/`monthEndOverageSweeper.js`/`wa-margin-report.js`, `limits.wa_msgs_per_mo`).
4. **ASR provider — start with Sarvam API** (₹0.50/min = same price as OpenAI Whisper but **India-hosted
   + better Hindi**; **₹1,000 free credits** to build/test at ₹0). Self-host (Whisper large-v3 /
   Qwen3-ASR + GPU + `faster-whisper`) **only when** monthly audio > ~**500 hrs** (break-even vs a
   ~₹15k/mo GPU box). Self-host needs a **separate GPU server** — never run it on the CRM box.
5. **DPDP:** bump `DPA_VERSION` + add the AI provider as a sub-processor + re-sign gate **before** any
   audio is sent — OR use India-hosted Sarvam to avoid the cross-border problem entirely.
6. **Prompt-injection hardening** (transcript = untrusted data) + a **confidence gate** (skip/banner
   low-quality Hinglish audio) + **suggested-not-auto** tasks. UI: honest empty states ("call not
   recorded"), "AI-generated · verify" stamp, "galat hai" feedback control.
7. **Build the Day-0 prerequisites first** (job queue + RLS-registered AI tables + erasure cascade +
   cost cap + config `!isTest` gate). Real effort ≈ **14–16 eng days**, not 10.

---

## Full technical detail

The complete **26-agent locked review** — per-day go/no-go, 7 cross-cutting blockers (A–G), all
"decisions to lock", recommended ~14–16-day sequencing, top risks, and the recovered Human/cost/
data-integrity lenses — lives in:

➡️ **`../DAY161-170-AI-ARC-REVIEW.md`** (kept in `docs/` because its D166/D167 lead-scoring sections
are still active reference).

---

## Original apptask text (preserved verbatim, so nothing is lost)

```
### Day 161-165 (Sprint 33 = W33): Call transcription + summarization
- D161: Whisper API integration for call transcription (English + Hindi + Hinglish)
- D162: Speaker diarization: identify agent vs customer
- D163: Summarization with Claude API: 5-bullet summary per call
- D164: Action items extraction: tasks suggested from call content
- D165: Sprint 33 review

### Day 166-170 (Sprint 34 = W34): Lead scoring + sentiment
- D166: Smart lead scoring V1 (rule-based: source quality, engagement, demographics)   [→ ACTIVE]
- D167: V2 behavioral scoring (response time, conversation length, intent signals)     [→ ACTIVE]
- D168: Sentiment analysis on call recordings → flag negative sentiment for manager
- D169: AI follow-up suggestions: based on stage + last interaction + customer profile
- D170: Sprint 34 review
```
