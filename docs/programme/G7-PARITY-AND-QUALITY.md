# G7 — Parity / quality

**Status:** **harness built; green on all five adopted surfaces** · **Date:** 28 August 2026

G7 asks whether a rebuilt screen is actually as good as, and no worse than, what it
replaced — functionally, and against WCAG 2.2 AA. It was "Not started" until adoption
began, because there was nothing adopted to check.

## 1. Why a harness and not a checklist

The programme is about to adopt **330 more screens**. A per-screen checklist is exactly the
thing that stops being followed under deadline, and a quality gate that depends on
remembering is not a gate. So the checks are code: `app/test/support/g7_harness.dart`.
Every adopted screen runs the same ones, and adding a screen to
`tools/design-adoption.json` without running them is visible in review.

## 2. What it checks

| Check | Success criterion | How |
|---|---|---|
| **Reflow** | SC 1.4.10 | Pumped at **11 widths** — 320, 375, 390, 599, 600, 834, 1023, 1024, 1280, 1440, 2560 — in both modes. `599/600` and `1023/1024` straddle the band boundaries, so a screen that reflows one pixel early is caught rather than assumed correct. A `RenderFlex` overflow surfaces as a thrown exception, which is the repo's existing idiom. |
| **Text scaling** | SC 1.4.4 | Every one of those widths again at **100%, 130% and 200%** text. |
| **Contrast** | SC 1.4.3 | Walks every **rendered** `RenderParagraph`, reads its *resolved* colour, finds the nearest ancestor that actually paints a background, composites any alpha, and applies 4.5:1 — or 3:1 where the text qualifies as large (≥24px, or ≥18.66px bold). |
| **Contract colours** | programme rule | Every text colour and every painted container fill or border must be one of the **47 semantic tokens**. A screen can pass contrast while hardcoding a hex that happens to be legible — and then it does not move when the palette moves. |
| **Security** | — | For a public surface: no sign-in affordance, no text input, and **nothing rendered that the payload did not send**. |
| **Functional parity** | — | The states the old screen had still exist, plus the edge cases the backend actually produces. |

### Why the contrast check is the valuable one

A token contract can be **entirely green** while a composed screen is unreadable. That is
not hypothetical: the `D-026` audit found `dialogTheme.titleTextStyle` painting a
light-mode constant on a dark surface at **1.30:1**, with all 100 contract pairs passing,
because the contract checks *token against token* and never *this string against the
surface actually behind it*. This check closes that gap for adopted screens.

## 3. What it does NOT cover

Stated so a pass is not read as more than it is:

- **Screen-reader announcement order, focus order and keyboard traversal.** A widget test
  can assert a semantic label exists; it cannot tell you the screen reads sensibly.
- **Motion and reduced-motion preferences.**
- **Real-device performance.** Frame timings in a widget test are not a device.
- **Anything on the 330 unadopted screens.** They are still legacy and G7 says nothing
  about them.

## 4. Result on `/embed/:token`

The only screen in the adoption ledger (`D-027`). **17 checks, all passing.**

| Group | Result |
|---|---|
| Reflow + text scaling | 4 tests — report and unavailable state, both modes, 11 widths × 3 text scales each |
| Contrast | 6 tests — 390 / 834 / 1280, both modes, report and unavailable state |
| Contract colours | 2 tests — both modes, across table, cards and unavailable |
| Security | 2 tests |
| Functional parity | 3 tests |

### It found a real defect on its first run

**The card layout overflowed at 320px.** The contract's mobile band *starts* at 320, but
the W8 frames were drawn at its 390 design width — so the narrow end of the band had never
been looked at, in Figma or in code. At 320 a record card put two labelled figures side by
side and ran out of room. The meta row now wraps.

This is worth recording precisely because the screen had already passed a 7-test suite, a
full `flutter analyze`, and a visual check of its frames. **Designing at a band's design
width does not check the band.**

### It also found two bugs in itself

Reported because a harness that is trusted without being tested is worse than none:

1. It read `border.top.color` on every `BoxDecoration`. A `Border(bottom: …)` leaves the
   other three sides as `BorderSide.none`, whose colour is an unpainted black — five
   phantom "not a contract token" violations. It now inspects only sides that are actually
   painted.
2. It called `pumpAndSettle` on a screen showing a `CircularProgressIndicator`, which
   never settles.

## 5. A programme-wide gap this exposed, and the decision taken

**Not one of the 331 screens is drawn at 320.** Every wave's band table reads
`Mobile 390`, which is the mobile band's *design* width — but the band itself is
**320–599**. So the lower edge of the narrowest band is undrawn across the entire
programme, and the overflow found here is the first evidence that it matters.

Two options: draw 331 more frames at 320, or guard the edge in code.

**Decision: guard it in code.** A second mobile frame per screen roughly doubles the
narrowest band's design cost for a width that differs from 390 by 70px and almost never
changes the *layout decision* — only whether the chosen layout still fits. "Does it still
fit" is exactly what a test answers better than a frame, and the harness now answers it at
320 for every adopted screen, in both modes, at three text scales.

What this does **not** cover: a screen whose 320 layout should genuinely *differ* — not
merely fit. If a wave meets one, that screen gets a 320 frame and the brief says so. The
default is code.

## 6. Second screen: `/login` (`D-030`)

**12 checks, passing.** The harness carried over unchanged — which is the point of it being a
harness — and covered reflow plus 200% text across all 11 widths in both modes, with and
without the error banner, and contrast on every rendered string at 390/834/1280.

**It found a defect that would have blocked every form in the programme.** Flutter asserts
that a style passed to a `TextField` with `inherit: false` supplies both `fontSize` and
`textBaseline`. Every generated `AnvType` style is `inherit: false` and carried **no
textBaseline**, so the contract's type styles were unusable in the commonest input widget in
the product. All twelve tests failed on it. Fixed in the generator for all twelve styles.

It did not surface on `/embed/:token` because a read-only report has no inputs. **The second
adopted screen was the first one that could have found it** — which is the argument for
adopting a second screen of a different shape rather than more of the same.

The screen-specific tests also pin the copy the reconciliation corrected: the password rule
is the one the backend enforces, the screen states no account lock and no attempt counter,
and the brand panel is present at 1024 and absent at 1023 — the contract band, not a legacy
threshold.

## 7. Remaining

- **G7 covers five surfaces** of the 340 designed. It grows only as adoption does, and
  `D-035` explains why the next ones are a component-library job.
- **The harness needs a semantics check** before the first screen with interactive
  controls is adopted: SC 2.5.8 target size (48dp), and that every control exposes a name.
  The embed page has no controls at all, so adding those checks now would mean writing
  assertions nothing exercises.
- **Golden images are not part of this.** They pin appearance, which is `G5`'s job via the
  frames; G7 pins *properties* that survive a redesign.
