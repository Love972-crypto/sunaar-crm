# G5 · Wave 8 — Public embed

> **APPROVED FOR IMPLEMENTATION — owner sign-off 8 September 2026 (`D-362`).** All eight G5 waves
> are signed off: W1 37 · W2 102 · W3 24 · W4 83 · W5 114 · W6 85 · W7 17 · W8 10 = **472
> screens**. This wave is **10 screens** of that total. Everything below this banner is the
> audit record of how the wave reached approval — it is history, not a gate. Implementation still
> takes its visuals from the Figma frames named in this brief and nowhere else
> (`PROHIBITED-UI-SOURCES.md`); the repository stays the functional authority.

**Status:** **complete — 10 screens** across five bands · **Date:** 28 August 2026 · Figma file
`bIRI07j8SI8A8AOzCxHGfg`, page **W8 — Public embed (G5 wave)**

Follows the mandatory vertical-slice brief in the approved baseline, Appendix A.
This wave closes `Q-003`, the last open question in the programme, and the last two
uncovered states in `ROUTE-ROLE-STATE-LEDGER` §5.

## 1. Identity

| Field | Value |
|---|---|
| Wave | W8 — Public embed |
| Zones | none — `/embed/:token` sits deliberately outside `/app/` so the auth guard never bounces an external visitor to login |
| Capabilities | Shared aggregate report (public, login-less) |
| Routes | 1 ledger row: `/embed/:token` |
| Why this wave matters | It is the only route in the product that serves data to someone with **no account and no session**. It was also the only capability of 55 with no frames, in a G5 otherwise declared design-complete. |

## 2. Screens

| Band | Count |
|---|---:|
| Desktop 1280 | 2 |
| Desktop 1280 · dark | 2 |
| Tablet 834 | 2 |
| Mobile 390 | 2 |
| Mobile 390 · dark | 2 |

Two templates: **the shared report** and **link unavailable**.

## 3. Functional contract

Read from `backend/src/routes/embed.js` and `backend/src/services/reportData.js`.
`Q-003` was held open for a *security* decision. The security contract turned out to be
**already settled in code**, and it is a careful one:

- **`GET /v1/embed/:token` takes no auth and returns no PII.** The route's own comment says
  so, and the payload is an aggregate table.
- **The token is opaque and unguessable**: 24 random bytes, 192 bits, base64url.
- **It is scoped to exactly one `(tenant, report_key)` pair**, and `report_key` is checked
  against an allow-list of one — `['funnel']` — on *every* read, described in the source as
  defence-in-depth "even if a row drifted".
- **It is revocable and expirable**, capped at 50 active tokens per tenant, rate-limited,
  and cached 5 minutes per token with single-flight so an abused public URL cannot hammer
  the database. A revoke clears the cache entry immediately.
- **The payload is exactly**: `report_key`, `title`, `subtitle`, `headers[]`, `rows[][]`,
  `footer|null`, `powered_by: 'Anvatrix'`.
- **The funnel table is**: headers `Stage · Reached · % of entry · Step conversion`, a row
  per stage over a 90-day window, and a `Lost (leakage)` footer row **only when `lost > 0`**.

So the remaining question was never "is this safe to show" — it was "what does it look
like". That part is a design decision and is taken here.

## 4. Design decisions worth recording

**One unavailable state, not two.** The ledger declares `token-invalid` **and**
`token-expired`. The API cannot tell them apart: it returns `404 not_found` for a revoked
token, an expired one, a malformed one, a non-allow-listed one and one that never existed —
all five, identically. That is deliberate. Distinguishing them would turn the endpoint into
an oracle that confirms which tokens once existed. So the design ships **one** screen, and
the state ledger records that the second state resolves to it *because the product must not
make the distinction*. Designing two screens here would have specified a security
regression and called it coverage.

**No login link, no app chrome, no tenant switcher.** The visitor has no account. A
"Sign in" button on a link someone forwarded is a phishing-shaped affordance on a page whose
whole premise is that you did not authenticate. The only branding is the `powered_by` string
the payload already carries.

**The unavailable copy blames neither the visitor nor the sender.** "It may have been turned
off by the person who shared it, or it may have expired. Ask them for a new link." — it
names the one action that actually works, without claiming which of the two happened, which
the client genuinely does not know.

**Mobile drops to cards at 390.** Four columns do not fit; the rest of the programme
switches to the card treatment below 1024 and this follows it rather than inventing a
horizontal scroll on a page that is often opened from a chat app.

**A contract gap this surfaced, deliberately left visible.** The payload carries **no
timestamp**, but the response is cached for up to five minutes. A shared aggregate with no
freshness indicator reads as live when it may be five minutes stale — and this is the one
screen whose reader cannot refresh anything or ask the app. The frames carry an annotation
naming the gap instead of drawing an invented "as of" value the API cannot supply. **Adding
`generated_at` to the payload is a backend change and is not made here.**

## 5. States

`ROUTE-ROLE-STATE-LEDGER` §5 declares ten states for **Public embed** — the eight universal
ones plus `token-invalid` and `token-expired`. The eight universal states are served by the
**Async state block**; the two token states are served by **Embed — link unavailable**, one
screen for both, for the reason in §4.

With this wave `tools/state-homes.json` reaches **30 of 30 declared states with a home**, and
`check-design-system` reports **zero deviations** for the first time.

## 6. Verification

| Check | Result |
|---|---|
| Frames | **10** across five bands |
| Raw fills | **0** — every fill and stroke is bound to a Semantic variable |
| Overflow sweep | **0**, after one fix: the mobile footer kept the "Powered by" line and the freshness annotation on one row, which ran 525px inside a 310px card. It stacks on mobile |
| Instances | none. The library's `Data table row` is a fixed 900px built for the authenticated shell; this table is a different context and is composed from tokens rather than forced into that component |
| Security contract | Read from source, not assumed — see §3 |

## 7. What implementation found that the frames did not

`/embed/:token` became the first adopted screen the same day (`D-027`), and the `G7`
harness (`D-028`) then found a defect these frames could not have shown: **the card layout
overflows at 320px.** The frames are drawn at the mobile band's 390 design width, but the
band *starts* at 320 — and at 320 a record card could not fit two labelled figures on one
row. Fixed in code by wrapping that row.

This is not a fault in the frames so much as a limit of them, and it applies to all 331
screens: **no wave draws at 320.** The decision taken is to guard that edge in code rather
than draw a second mobile frame per screen — see `G7-PARITY-AND-QUALITY.md` §5.

## 8. Remaining

- **`generated_at` is not in the payload.** Until the backend adds it, the embed cannot
  honestly state its own freshness. Recorded above and in `D-025`.
- The owner may still want to confirm the *business* question — whether a funnel report
  should be publicly shareable at all. It already ships; nothing here widens it.
