# G5 frame audit — open defects

> Source of truth: `docs/programme/g5-frame-audit.json`. This file is the readable view of the SAME data.
> Figma file **00** — `bIRI07j8SI8A8AOzCxHGfg`. All frames named below live there.

**Method.** One read-only agent per page (11 pages), each walking every frame with three instruments — measurement, `screenshot()`, and the repository at `D:/Apps/Anvatrix AI CRM`. Then an adversarial verifier per distinct defect class, instructed to default to *refuted*.

| | |
|---|---:|
| Frames inspected | 550 |
| Raw findings | 288 |
| Distinct classes | 297 |
| Historical confirmed real | 210 |
| Historical refuted | 73 |
| Stored verdict payloads | 250 |
| **Open classes requiring fresh verdicts** | **0** |
| **Fixed so far** | **297** |
| **Still open** | **0** |
| — of those, blocking | 0 |

⚠️ The 283 / 210 REAL / 73 REFUTED figures are a historical aggregate ledger, not complete per-class payload coverage. The surviving records contain 250 explicit verdict objects, and another 36 fixed classes carry dated closure evidence instead. **Every one of the 297 classes now holds either a stored verdict or a closure: zero open classes remain without one.** Thirty-four corrupt cross-class payloads were removed, eight truncated payloads were replaced, and one hundred and ninety-two classes received fresh live verdicts in D-093/D-096/D-099/D-100/D-102/D-103/D-104/D-105/D-106/D-107/D-108/D-109/D-110/D-111/D-112/D-113/D-114/D-115/D-117/D-118/D-120/D-121/D-122/D-123/D-124/D-125/D-126/D-127 (two overlapping classes), D-128, D-129, D-130 (two overlapping classes), D-131, D-132, D-133, D-134, D-135, D-136, D-137, D-138, D-139, D-140, D-141 (two overlapping classes), D-142, D-143, D-144, D-145, D-146, D-147, D-148, D-149, D-150, D-151, D-152, D-153, D-154 (three overlapping classes), D-155 and D-156 (continued by D-157/D-158/D-159/D-160/D-161/D-162/D-163/D-164/D-165/D-166/D-167/D-168/D-169/D-170/D-171/D-181), plus the class-71 remeasurement recorded with D-113.

> **5 Sep 2026 - D-307 (W7, the last wave).** Four classes added and closed the same day: the legal
> template promising a **30-day** DSR answer the shipped policy never makes (12 nodes); hidden **90-day**
> retention residue on both /grievance frames, which is why D-304 "zero anywhere in the file" was true
> only of what renders; five landing layer names still reading **14-day free trial** after their content
> had been corrected; and a **Branch detail** twin pair no pairing rule could name, hiding a hyphen/em
> divergence and eight stray nodes. **Figma open stays 0.**
>
> One **code** defect is open and tracked separately as CF-001 in the JSON, so it is not counted above:
> app/lib/pages/landing/sections/hero_section.dart:213 advertises a 14-day free trial where the backend
> grants **7** (auth.js:1066, mail.js:259, dunning.js:109). The approved frames already say
> "7-day trial on Starter" - the first finding in this programme where **the design is the truthful
> side**. It is a one-line fix, held only by the freeze on UI-facing code.

---
