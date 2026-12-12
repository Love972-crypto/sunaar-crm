# Claude design package: application fit and migration decisions

This is an engineering review of the supplied artifacts, not a replacement visual rulebook. Actual appearance/interaction approval belongs to versioned source artifacts and explicit amendments. Functional behavior remains in application code and tests.

## Agreed direction

- Final visual direction: the supplied Claude Design base plus update. No mandatory Figma mirroring for the new direction.
- Redesign includes UI, UX, grouping, navigation and interaction. Preserve business rules, permissions, APIs, tenant isolation and calculations except for separately reviewed defect fixes.
- Android and responsive Web. Native iOS release is outside scope; Web on an iOS browser still needs responsive verification.
- Light and Dark appearances. Remove AI appearance selection, retain existing AI product features.
- Application-owned UI copy in English; legal/policy prose also in Hindi where applicable. Tenant/user data retains its language.
- Module-wise live delivery with an explicit coexistence mechanism.

## Source precedence and completeness

Base: `C:/Users/samir/Desktop/Anvatrix design system/Anvatrix design system`.

Update: `D:/Anvatrix-design-system-update/Anvatrix-design-system-update`.

Archive immutable copies with SHA-256 manifests before implementation. Base token JSON/CSS provides foundation values. Updated component CSS/JavaScript/previews overrides matching base components. The two packaged update copies must have matching hashes or be resolved explicitly. Flutter sample helpers demonstrate an implementation; they are not automatically production-safe. An approved amendment overrides only its named behavior/value and retains a reason, owner and version.

The base contains 69 preview categories, not 69 ready-made production Flutter widgets. The component bundle has 65 exports. Foundations include 45 color roles and 15 typography styles. All 90 light/dark color values compared across JSON/CSS/Dart matched in the source review. However, component behavior, motion and some control sizes exist outside tokens.json; copying tokens.json alone is insufficient.

Normalize those missing values from effective CSS/HTML with source provenance. Examples include search text 14, narrow app bar title 18, punch text 40 and FAB 52. Preserve the difference between viewport shell breakpoints and component container breakpoints.

## Navigation and responsive translation

Source viewport bands: 360 / 600 / 905 / 1240 / 1600. Bottom navigation below 905; compact rail from 905 through 1239; full sidebar from 1240. Rail width 64, sidebar 248, wide-content maximum 1440 at the large band. Toolbar container transitions around 600/900 are a separate rule, not a replacement for the 905 shell transition.

Use the real role/CRM/platform-aware route model. Today is a navigation group, not an existing dashboard route. A single allowed destination opens directly; multiple allowed destinations open a destination chooser; empty groups disappear. Derive active state from the current route, including detail/query variants. Proposed mobile groups are Today / Work / Team / Insight / More, subject to visibility; never add disabled tabs for groups a role cannot access.

Do not automatically replace form controls with native browser dropdowns when their popup cannot receive the design. The supplied update expects a consistent custom select/list with native-equivalent keyboard behavior. Platform permission dialogs and third-party map internals remain provider-controlled; design the surrounding explanation and recovery path.

## Component contract required before porting

| Family | Scope |
|---|---|
| Foundations | Color roles, typography, Roboto Condensed, fallback scripts, spacing, radius, elevation, borders, opacity, motion, icons, z-order |
| Navigation | Full sidebar, rail, bottom navigation, destination picker, More, page header, contextual Back, breadcrumbs where real |
| Inputs | Text/email/password/phone/OTP/number, textarea, checkbox/radio/switch, select/combobox/multiselect, file upload, date/time/range |
| Data | Cards, lists, dense tables, cells, read-only chips, avatar, progress, timeline, activity, Kanban, summary values |
| Feedback | Skeleton, empty/no-results, permission/plan restriction, offline/pending/rejected, validation, toast, loading, progress, retry |
| Overlays | Dialog, destructive confirmation, drawer, bottom/filter sheet, anchored popover, menu, tooltip |
| Domain | Punch state, attendance calendar/register, leave/correction detail, trip/map states, lead/customer details, call recording, payroll result, asset custody |
| Visualization | Axes, labels, series identity, legends, tooltips, missing/negative values, long labels, accessible data alternative |
| Outputs | Server HTML, emails, PDF headers/tables, printable layouts, external form snippets, web icon/splash/manifest, Android splash/notification chrome |

Every production component needs all supported states, keyboard and semantics behavior, minimum/maximum content, overflow, Light/Dark, supported width and 2x text behavior. A screenshot of one happy state is insufficient.

## Exact interaction amendments needed

1. **Filters.** Desktop changes apply immediately. Phone filter-sheet edits are a draft until Apply commits all changes and resets paging. Dismiss cancels the draft. Nested picker Done closes that picker without applying the whole sheet. No duplicate quick-filter chip rows or global Clear filters button; each filter has its own All option. Multiselect's internal Clear remains a field operation.
2. **Pagination.** The visual preference is a consistent record footer/default 50. The API decides whether total records/pages are known. Cursor feeds, capped results and live timelines need honest adapted footers; never invent totals or fetch all records merely to satisfy a sample. Export scope must be stated independently from the visible page.
3. **Identifiers.** Select/multiselect values use stable IDs, not display labels; repeated employee names must not collide. Preserve selection during asynchronous lookup/search and show deleted/inaccessible selected values deliberately.
4. **Modal focus.** Add focus entry/trap/restore, Escape/Back behavior, screen-reader labeling and safe keyboard dismissal. The supplied generic modal/drawer examples do not establish these guarantees.
5. **Dates.** Presets obey min/max and domain date rules; required fields cannot clear; incomplete ranges cannot commit as a valid range; invalid times produce validation rather than silent clamping. Preserve timezone/date-only semantics, financial-year boundaries and overnight shifts.
6. **Numbers.** Fix the sample compact formatter before reuse: stripping trailing zeros from integer `10` makes 10,000 display as 1K. Test Indian grouping, 10K/10L boundaries, negative monetary values, null vs zero and percent ratio vs percent-unit inputs. Payroll rounding stays server-authoritative.
7. **Charts.** The example chart implementation repeats the sixth series beyond six, truncates donut data and treats missing values as zero. Specify explicit aggregation/Other rules without dropping totals, truthful null gaps, negative amounts and readable labels. Do not port helper limitations as business facts.
8. **Targets and fonts.** A fixed 300-wide calendar cannot contain seven non-overlapping 44-wide targets plus padding. Permit an accessible responsive amendment. Resolve undersized audio/preset/remove controls. Obtain licensed Roboto Condensed TTF/OTF for Flutter from the same font family; shipped WOFF2 alone is not the planned Flutter font delivery. Retain OFL. Add Devanagari fallback globally so Hindi names/content work outside legal pages.

For verification, target WCAG 2.2 AA and use larger practical touch targets where possible. WCAG AA target-size minimum is 24 CSS pixels with defined exceptions; it is not a universal 44-pixel mandate. Reflow has defined two-dimensional-content exceptions. These details come from [W3C target-size guidance](https://www.w3.org/WAI/WCAG22/Understanding/target-size-minimum.html) and [W3C reflow guidance](https://www.w3.org/WAI/WCAG22/Understanding/reflow.html). Validate Flutter semantics and platform accessibility using [Flutter accessibility guidance](https://docs.flutter.dev/ui/accessibility).

## Coexistence architecture

The current `AnvTokens` extension only owns colors/chart/brightness. Typography, spacing, radius and other scales are static generated symbols. Swapping the extension alone will leak new values into old screens or leave old values in new screens.

Use a complete parallel generated namespace, proposed `AnvNext*`, for the new contract. Freeze the old generated contract as a compatibility snapshot and give it separate generator inputs/outputs/manifests. Keep the new generator reproducible; no hand-edited generated files and no dependency from the standalone design-system package into the app. Retain the new namespace at completion rather than add a risky final rename.

A neutral module dispatcher selects separately implemented legacy/new bodies. Registry ownership includes routes, query variants, embedded sheets, shared widgets and transitive imports. A new component imported by an old shared file is still adoption; a file-count check alone is insufficient. Each temporary adapter records owner, expiry milestone and removal test.

Use an immutable **build-time release registry**, not a remote rollout service. Each entry requires `surfaceId`, `moduleId`, `kind`, route/query matcher or embedding origin, theme owner scope, platform/permission-contract references, source hash/version, implementation selector, dependency surface IDs, test evidence and status. A generated release manifest validates dependency closure, including contextual overlays and global chrome. Backend HTML/email/PDF/snippet outputs have separate deployment manifests linked to their consuming surfaces; a Flutter registry cannot switch a deployed server renderer. A capability may have surfaces in more than one wave; complete means every supported surface has passed, not merely its primary page.

Split global chrome, shell chrome and module content theme ownership. `AppShell._withAuthenticatedUi` currently applies `_authenticatedUiTheme` and `HrmsClayScope` to content. A new body must establish its scope inside/bypass that legacy wrapper and explicitly disable the old inherited appearance. Root loader, toast, session messages and cookie banner receive a global owner; contextual overlays capture the intended component/module scope. The current `AnvTheme` already restores actual platform text scaling; preserve that rather than adding a second width-based scaling scheme.

Examples of cross-wave dependencies:

- Account Settings embeds movement phone readiness and call-sync/disclosure widgets.
- Customer detail embeds CallsTab and recordings.
- Payroll/FnF depends on employee compensation, attendance/leave, assets/recovery and PDF generation.
- Report filters reuse people/branch/status lookups but do not all support the same data or paging model.
- Backend templates deploy globally and need compatibility with old Web tabs and Android versions.

Keep all features available throughout migration. A design-wave flag chooses presentation; it must not become a permission, entitlement or feature-availability flag. Never activate a new route body without its complete reachable overlay/dependency closure or an explicit tested adapter.

## Governance transition

The current programme is tied to older Figma inventory/variables. The user has chosen the Claude packages for the new direction. Record that authority transition before implementation and update source/coverage/parity checks so they validate the real approved artifacts. Do not fake Figma IDs, edit a literal export to make parity green, or reuse old visual approval as proof for a new design.

Retain existing functional work and approvals where still valid. G0–G4 for the new visual revision need relevant updated evidence before production screen implementation; do not pretend the earlier programme never happened. Existing gate output still reports four frozen prohibited-source entries despite workspace instructions describing a zero baseline. Reconcile this historical discrepancy explicitly; do not reseed/expand the baseline.
