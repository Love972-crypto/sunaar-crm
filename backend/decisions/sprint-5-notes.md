# Sprint 5 retro — CSV/Excel Import + Dashboard (Day 21–25)

## Delivered
- **Import wizard (Day 21–23)** — end-to-end, working on web + Android:
  Upload → Encoding detect → Column map (auto-alias) → Date-format confirm → Validate → Import → result.
  - Storage: **Cloudflare R2** presigned PUT (client uploads directly; bytes never touch the API server).
  - Parse: `csv-parse` + `iconv-lite` (CP1252/UTF-16) + `exceljs` (.xlsx); **magic-byte file-type sniff**.
  - Mapping: header-alias library (Naam→name, Mobile No→phone…), saved to `import_runs.mapping_config`.
  - Dates: §7.10 algorithm (day>12→DMY; 2nd>12→MDY; ISO unambiguous; all ≤12 → ASK).
  - Insert: per-row, **Tier-1 dedup** = `INSERT … ON CONFLICT (tenant_id, phone_e164) DO UPDATE` (merge, never clobber non-null with null). SYNCHRONOUS (≤5k rows inline per §7.10; no Redis/BullMQ → no async worker).
- **Undo + report (Day 24A)** — `import_run_id` tags inserted rows → `/undo` (≤24h) soft-deletes ONLY those; `/errors.csv` re-validates + returns failing rows (injection-guarded, UTF-8 BOM); errors shown inline in the result.
- **Dashboard (Day 24B)** — `/v1/dashboard`: stage counts, new-leads (today/7d/30d), tasks due today, recent leads, 30-day source ROI. DashboardPage with KPI cards + pipeline chips + lists.
- **Edge-case hardening (Day 25 T3)** — 8 new tests: weird/scientific/.0 phones, Hindi UTF-8, missing-name, lakh numbers, gmail dedup, ambiguous-date confirmation. **No bugs found (T4 empty).**

## Test coverage
- **Backend: 145 tests / 145 pass** (incl. `importParse`, `importApply`, `importEdgeCases`).
- **Flutter: 77 tests / 77 pass** + golden render verification of the wizard (mobile + desktop) and dashboard.
- `flutter analyze` 0 · `flutter build web` ✓ · real `flutter build apk --debug` ✓.

## T1/T2 — left as MANUAL acceptance (need real R2 + large files; not safe/practical as automated tests against live Neon)
- **T1 (E2E 5k + undo):** prepare a ~5,000-row CSV (mix of new + ~200 duplicate phones) → import → expect ~4,800 new + ~200 merged → Undo → the 4,800 new are gone, the 200 pre-existing remain. Verify in Leads + Neon `SELECT count(*) … WHERE import_run_id = '<run>'`.
- **T2 (perf 50k):** import a 50k-row CSV; sync insert is per-row, so 50k may exceed a comfortable request time — if it's slow, that's the trigger to build the **async in-process worker + progress polling** (the deferred optimization), NOT BullMQ.

## Hard-won lessons (also in UI-UX-STANDARDS / project memory)
1. **file_picker broke the build on AGP 9** (skips KGP → its Kotlin doesn't compile) → switched to Flutter-team **file_selector**. Prefer Flutter-team plugins on bleeding-edge AGP; verify a plugin add with a real `flutter build apk`.
2. **Dio Stream body uploads 0 bytes on WEB** (XHR can't stream) → use `package:http` (`body: bytes`) for raw binary cross-platform.
3. **Detect upload file types by MAGIC BYTES**, never the web picker's filename/MIME (it lied → xlsx parsed as CSV → "no headers").
4. **aws-sdk v3 ≥3.729 poisons presigned PUTs with a CRC32 checksum** → set `requestChecksumCalculation:'WHEN_REQUIRED'` on the S3Client.
5. **R2 bucket CORS** is needed for WEB uploads only (PUT/GET/HEAD); native Android needs none.
6. node-pg returns BIGINT as a STRING → tolerant int parsing on the client.

## Pending (Vipin's hand)
- `npm run migrate` (the `import_run_id` column) + RESTART backend (loads /undo, /errors.csv, /v1/dashboard).
- R2 `.env` creds + bucket CORS (already set during testing).
- Optional later: async import worker + live progress for >5k-row files; error-CSV download button (web file-save); Tier-2 fuzzy dedup flagging.
