'use strict';

// One source of truth for the permissions/tasks installed by the two Meta
// onboarding flows. Facebook and Instagram intentionally use separate Login
// for Business configurations so connecting one channel never grants, claims,
// disconnects, or reports readiness for the other channel.
//
// ── Comment moderation withheld (21-Aug-2026) ────────────────────────────────
// Meta declined Advanced Access for `pages_read_user_content`,
// `pages_manage_engagement`, `instagram_manage_comments` and
// `instagram_business_manage_comments`. In Live mode a permission without
// Advanced Access is never requested from a person who has no role on the app,
// so a client could never grant them: they stayed permanently in
// `missing_permissions` and held every tenant's Connect page at "Action
// needed" even though Lead Ads, Messenger, Instagram DMs and WhatsApp were
// fully working.
//
// They are therefore withheld from both the requested scopes and the readiness
// gate until App Review approves them. Comment ingest is untouched — the
// per-thread reply/react gates in routes/social.js already test the granted
// scopes, so comment threads simply surface without a reply action instead of
// blocking the channel. To restore the feature after approval, move each name
// out of WITHHELD_* below, back into the set named beside it, then resubscribe
// the Login for Business configurations and the two `META_*_OAUTH_SCOPES`
// values to match.
const WITHHELD_FACEBOOK_COMMENT_SCOPES = Object.freeze([
  'pages_read_user_content', // → FACEBOOK_OAUTH_SCOPES + FACEBOOK_REQUIRED_PERMISSIONS
  'pages_manage_engagement', // → FACEBOOK_OAUTH_SCOPES + FACEBOOK_REQUIRED_PERMISSIONS
]);
const WITHHELD_INSTAGRAM_COMMENT_SCOPES = Object.freeze([
  'instagram_manage_comments', // → INSTAGRAM_OAUTH_SCOPES + INSTAGRAM_REQUIRED_PERMISSIONS
  'instagram_business_manage_comments', // → INSTAGRAM_BUSINESS_* pair
]);

// ── ads_management withheld (21-Aug-2026) ────────────────────────────────────
// Advanced Access for `ads_management` has not been requested from App Review
// yet, and the same Live-mode rule applies: a client with no role on the app
// would never even be asked for it, so it would sit permanently in
// `missing_permissions` and hold every client's Connect page at "Action
// needed". Core Lead Ads retrieval does not need it — the Page-token flow runs
// on `leads_retrieval` + `pages_manage_ads` (both approved with Advanced
// Access); only ad/campaign-level lead enrichment would use `ads_management`.
// To restore after App Review approves it, move the name back into
// FACEBOOK_OAUTH_SCOPES + FACEBOOK_REQUIRED_PERMISSIONS, then update the
// Facebook Login for Business configuration and `META_FACEBOOK_OAUTH_SCOPES`
// to match.
const WITHHELD_FACEBOOK_ADS_SCOPES = Object.freeze([
  'ads_management', // → FACEBOOK_OAUTH_SCOPES + FACEBOOK_REQUIRED_PERMISSIONS
]);

const FACEBOOK_OAUTH_SCOPES = Object.freeze([
  'pages_show_list',
  'pages_read_engagement',
  'pages_manage_metadata',
  'pages_messaging',
  'leads_retrieval',
  'pages_manage_ads',
]);

// Legacy/page-linked Instagram flow. This intentionally remains available for
// customers that also need the Facebook Page model (and for the existing
// rollout that predates Instagram's page-less Business Login API).
const INSTAGRAM_OAUTH_SCOPES = Object.freeze([
  'pages_show_list',
  'pages_manage_metadata',
  'pages_read_engagement',
  'instagram_basic',
  'instagram_manage_messages',
]);

// Instagram API with Instagram Login. These scopes are issued by the
// Instagram product app and are used only with api.instagram.com /
// graph.instagram.com. No Facebook Page permission belongs in this set.
const INSTAGRAM_BUSINESS_OAUTH_SCOPES = Object.freeze([
  'instagram_business_basic',
  'instagram_business_manage_messages',
]);

const FACEBOOK_REQUIRED_PERMISSIONS = Object.freeze([
  'pages_show_list',
  'pages_read_engagement',
  'pages_manage_metadata',
  'pages_messaging',
  'leads_retrieval',
  'pages_manage_ads',
]);

// MODERATE is the Page task Meta requires for comment moderation only. It is
// withheld with the comment scopes above so a Page role that can message and
// advertise is not rejected for a capability this build does not ship.
const FACEBOOK_REQUIRED_PAGE_TASKS = Object.freeze([
  'MESSAGING',
  'ADVERTISE',
]);

const INSTAGRAM_REQUIRED_PERMISSIONS = Object.freeze([
  'instagram_basic',
  'instagram_manage_messages',
]);

const INSTAGRAM_BUSINESS_REQUIRED_PERMISSIONS = Object.freeze([
  'instagram_business_basic',
  'instagram_business_manage_messages',
]);

const INSTAGRAM_REQUIRED_PAGE_PERMISSIONS = Object.freeze([
  'pages_show_list',
  'pages_manage_metadata',
  'pages_read_engagement',
]);

const INSTAGRAM_REQUIRED_PAGE_TASKS = Object.freeze(['MESSAGING']);

module.exports = {
  FACEBOOK_OAUTH_SCOPES,
  INSTAGRAM_OAUTH_SCOPES,
  INSTAGRAM_BUSINESS_OAUTH_SCOPES,
  FACEBOOK_REQUIRED_PERMISSIONS,
  FACEBOOK_REQUIRED_PAGE_TASKS,
  INSTAGRAM_REQUIRED_PERMISSIONS,
  INSTAGRAM_BUSINESS_REQUIRED_PERMISSIONS,
  INSTAGRAM_REQUIRED_PAGE_PERMISSIONS,
  INSTAGRAM_REQUIRED_PAGE_TASKS,
  WITHHELD_FACEBOOK_COMMENT_SCOPES,
  WITHHELD_INSTAGRAM_COMMENT_SCOPES,
  WITHHELD_FACEBOOK_ADS_SCOPES,
};
