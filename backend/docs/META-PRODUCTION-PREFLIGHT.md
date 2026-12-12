# Meta production preflight

These commands are read-only. They do not apply migrations, change Meta, deploy
the API, or alter signing identities. Run them from `backend` against the target
production environment.

## 0. Owner-controlled release source

Only the repository owner commits and pushes a release. Before either backend
or web deployment, use an owner-approved upstream commit in a dedicated clean
checkout and require `git status --porcelain` to be empty. Record
`git rev-parse HEAD`; the backend and Flutter web build must deploy that same
commit. Never run `deploy.sh` expecting uncommitted local work to arrive through
`git pull`, and never build production web from the broad development worktree.
Agents do not commit, push, migrate, or deploy.

### Current observed blockers — 13-Jul-2026

The latest read-only production smoke passed **7/16** checks. All five separate
Instagram API boundaries returned `404` instead of protected `401`, the live
Flutter bundle lacked the `Connect Instagram` marker, and all three native
association endpoints returned Flutter `text/html` instead of association JSON.
The database selected by the audit environment passed **141/142** checks; its only
failure was membership edges to/from the isolated runtime roles. These results
prove that the local Meta repair is not yet live. The owner must remediate the
roles and release source, deploy backend and web from the same clean commit,
publish the association JSON, and rerun every command below against the actual
VPS production target. Do not enable public traffic or onboard a client yet.
The newer direct Instagram Business Login route/credentials were not part of
that dated production deployment; their presence in the local worktree does not
change the observed result.

## 1. Environment gate

```powershell
npm run preflight:meta:env
```

The report never prints environment values. It requires HTTPS app/API bases,
the shared `META_APP_ID` / `META_APP_SECRET`, the separate
`META_INSTAGRAM_APP_ID` / `META_INSTAGRAM_APP_SECRET` pair, the shared
`META_VERIFY_TOKEN`, and a 64-hex `DB_ENCRYPTION_KEY`.
The two app IDs and two app secrets must be different; this both enforces the
two-app App Review shape and prevents one webhook signature from ambiguously
matching both runtime auth domains.

For the existing Page flows,
`META_FACEBOOK_LOGIN_CONFIG_ID` and `META_INSTAGRAM_LOGIN_CONFIG_ID` must both
be numeric and different. Their exact scope sets remain
`META_FACEBOOK_OAUTH_SCOPES` and `META_INSTAGRAM_OAUTH_SCOPES`.

For Instagram API with Instagram Login, the gate separately requires
`META_INSTAGRAM_BUSINESS_OAUTH_SCOPES` to be exactly:

- `instagram_business_basic`
- `instagram_business_manage_messages`

`instagram_business_manage_comments` is withheld pending App Review (see
`docs/social-media/facebook.md`, "Comment moderation withheld"); it must not
appear in that value until Meta approves it.
No Facebook Page permission belongs in that set. The optional
`META_INSTAGRAM_GRAPH_API_VERSION` overrides the direct Graph version and
defaults to `v26.0`. The explicit-scope fallback for the legacy Facebook
configuration is development-only compatibility.

The gate also requires all four delivery/repair workers explicitly enabled and
both public-traffic approvals. Keep `META_PUBLIC_TRAFFIC_APPROVED=false` until
the shared Facebook/Page review and smoke pass. Independently keep
`META_INSTAGRAM_PUBLIC_TRAFFIC_APPROVED=false` until direct Instagram Advanced
Access, Live mode, token refresh/subscription proof and a no-Page external
account smoke pass. A preflight failure on either flag before its final cutover
is expected; never flip a flag merely to make the report green.

`META_INSTAGRAM_APP_SECRET` is an OAuth/token-exchange secret and an allowed
HMAC candidate only for `object=instagram` webhook payloads. Facebook/Page
payloads must still validate with `META_APP_SECRET`. Both products use the
shared verify token only for the GET webhook handshake.

## 2. Owner-run migration gate

The repository owner, never an agent, applies only the registered normal
migration chain and then runs the strict Meta check:

```powershell
cd backend && npm run migrate:all
cd backend && npm run check:meta:migrations
```

Do not run migration files individually or add extra migration steps.

This Meta-only strict check validates the runtime tables, required columns,
constraints and indexes. For every tenant Meta table it also requires both
`ENABLE` and `FORCE ROW LEVEL SECURITY`, exactly the canonical tenant/platform
policies, and exact non-grantable CRUD for both isolated runtime roles. Both roles
must be `NOSUPERUSER`, `NOBYPASSRLS`, `NOINHERIT`, with no membership edges;
unexpected grantees and column ACLs fail. The mixed-tenant encrypted webhook spool
is checked separately: RLS/policies off, platform CRUD only, and no tenant-app,
PUBLIC, unexpected-role, grant-option, or column-level access.

## 3. Meta Dashboard and Image-5 App Review gate

The owner configures both OAuth callbacks without replacing either one:

- Direct Instagram Login:
  `https://crmapi.anvatrix.org/v1/social/instagram/oauth/callback`
- Existing Page-linked Login:
  `https://crmapi.anvatrix.org/v1/social/facebook/oauth/callback`

Both use webhook callback
`https://crmapi.anvatrix.org/v1/webhooks/meta` and
`META_VERIFY_TOKEN`. Configure the applicable Business Login settings with:

- deauthorize callback
  `https://crmapi.anvatrix.org/v1/webhooks/meta/deauthorize`
- data-deletion request
  `https://crmapi.anvatrix.org/v1/webhooks/meta/data-deletion`

The direct flow must show no Page selection and must use
`www.instagram.com/oauth/authorize`, `api.instagram.com/oauth/access_token`,
and `graph.instagram.com`. Enable the direct Instagram fields consumed by the
connector and prove the per-account `comments,messages` subscription.

For the Image-5 permission cards, submit Advanced Access for
`instagram_business_basic`, `instagram_business_manage_messages` and
`instagram_business_manage_comments` only after the externally reachable app
can demonstrate all of the following:

1. The complete visible direct Instagram Login and permission grant.
2. A successful `/v26.0/me` profile lookup without a Facebook Page.
3. A real inbound DM delivered to Social Inbox and a successful reply through
   `/<IG_ID>/messages`.
4. A real inbound comment delivered to Social Inbox and a successful reply
   through `/<IG_COMMENT_ID>/replies`.
5. Reviewer credentials/instructions and a screen recording for each requested
   permission, including at least one successful API call where the review card
   requires it.

Do not request `instagram_business_content_publish`, Page, insights, ads or
catalog permissions for the current direct connector because those features
are not implemented in this submission.

Meta's current App Review page says one app can use Facebook Login or Instagram
Login, not both. Anvatrix therefore keeps the existing Facebook-Login app
unchanged and submits the direct flow from a separate Instagram-Login Business
app through `META_INSTAGRAM_APP_ID` / `META_INSTAGRAM_APP_SECRET`. The presence
of both dashboard panels is not production approval. Consolidation is allowed
only after explicit migration-specific approval from Meta; the Page-linked flow
must otherwise remain on its existing reviewed app.

See the [Instagram owner activation and evidence checklist](../../docs/social-media/instagram.md#image-5-app-review-evidence),
[Meta's Instagram App Review guide](https://developers.facebook.com/docs/instagram-platform/app-review),
and the [permissions reference](https://developers.facebook.com/docs/permissions/reference).

## 4. App/Universal Link association gate

The release owner supplies the identities; the validator never guesses them:

```powershell
$env:META_ANDROID_SHA256_FINGERPRINTS='AA:BB:...:FF'
$env:META_IOS_APP_ID='SIGNEDPREFIX.com.anvatrix.anvatrixCrm'
npm run preflight:meta:associations
```

For Play-distributed Android builds, use the Play App Signing certificate SHA-256,
not the upload or debug certificate. Multiple accepted fingerprints can be
comma-separated. For iOS, read the exact prefix from the signed app's
`application-identifier` entitlement.

The validator requires HTTP 200 plus `Content-Type: application/json`, parses the
body as JSON, requires the exact Android package/fingerprint and iOS app ID, and
checks that both Apple association endpoints allow the Meta OAuth return path.
An HTML Flutter fallback, redirect, placeholder, or merely well-formed but wrong
signing identity fails closed.

## 5. Public boundary smoke

```powershell
npm run smoke:meta:public
```

The default smoke sends only a random wrong verification token. To run the
positive handshake once, first deploy the supplied nginx rule that disables
access logging for the exact Meta webhook path, then set the separate
`META_SMOKE_VERIFY_TOKEN` environment variable for that command only. The Node
access logger and Sentry scrub `hub.verify_token`; remove the one-shot variable
after the check.

The smoke also fails closed unless the deployed API protects every independent
Instagram status, legacy OAuth-start, direct
`/v1/social/instagram/business-login/oauth/start`, OAuth-complete, retry and
disconnect route. The Flutter bundle must expose both Instagram choices while
omitting the old combined `Facebook & Instagram` screen title. This prevents an
older Page-only or combined build from passing merely because shared Facebook
endpoints still exist.

Finally complete all real external client-account smokes documented in
[Facebook owner activation](../../docs/social-media/facebook.md#owner-activation)
and [Instagram owner activation](../../docs/social-media/instagram.md#owner-activation).
Instagram needs one Page-linked smoke and one direct no-Page smoke, using
separate test tenants/accounts unless the owner deliberately tests an explicit
mode reconnect. Each must prove that the tenant's Facebook connection is
unchanged and that enabling direct Login did not mutate unrelated Page-linked
tenants. Local and public preflight checks cannot prove Meta Advanced Access,
Live mode, provider delivery, long-lived-token refresh or production signing.

After every individual gate is understood and the applicable public flags are
enabled, `npm run preflight:meta` runs the four automated read-only gates.
Section 3 remains a manual owner/Meta decision and cannot be proven by that
command.
