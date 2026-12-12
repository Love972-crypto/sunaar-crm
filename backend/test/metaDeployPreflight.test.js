'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { describe, it } = require('node:test');

const {
  REQUIRED_FACEBOOK_SCOPES,
  REQUIRED_INSTAGRAM_SCOPES,
  REQUIRED_INSTAGRAM_BUSINESS_SCOPES,
  checkMetaEnvironment,
  exactScopeSet,
  formatChecks: formatEnvironmentChecks,
  validHttpsBase,
} = require('../scripts/check-meta-env');
const {
  runAssociationChecks,
  validateAppleAssociation,
  validateAssetLinks,
} = require('../scripts/check-meta-associations');
const {
  exactPolicySet,
  exactPrivileges,
  noUnexpectedPrivileges,
} = require('../db/check-meta-migrations');

const FINGERPRINT = Array(32).fill('AA').join(':');
const IOS_APP_ID = 'ABCDE12345.com.anvatrix.anvatrixCrm';

function readEnvAssignments(filePath) {
  const assignments = new Map();
  for (const line of fs.readFileSync(filePath, 'utf8').split(/\r?\n/)) {
    const match = /^([A-Z][A-Z0-9_]*)=(.*)$/.exec(line);
    if (!match) continue;
    assert.equal(assignments.has(match[1]), false, `duplicate env assignment ${match[1]}`);
    assignments.set(match[1], match[2]);
  }
  return assignments;
}

function validEnvironment() {
  return {
    APP_BASE_URL: 'https://crm.anvatrix.org',
    API_BASE_URL: 'https://crmapi.anvatrix.org',
    META_APP_ID: '123456789',
    META_APP_SECRET: 'do-not-print-this-app-secret',
    META_INSTAGRAM_APP_ID: '987654321',
    META_INSTAGRAM_APP_SECRET: 'do-not-print-this-instagram-secret',
    META_VERIFY_TOKEN: 'do-not-print-this-verify-token',
    META_FACEBOOK_LOGIN_CONFIG_ID: '99887766',
    META_INSTAGRAM_LOGIN_CONFIG_ID: '88776655',
    DB_ENCRYPTION_KEY: 'ab'.repeat(32),
    META_FACEBOOK_OAUTH_SCOPES: [...REQUIRED_FACEBOOK_SCOPES].reverse().join(','),
    META_INSTAGRAM_OAUTH_SCOPES: [...REQUIRED_INSTAGRAM_SCOPES].reverse().join(','),
    META_INSTAGRAM_BUSINESS_OAUTH_SCOPES:
      [...REQUIRED_INSTAGRAM_BUSINESS_SCOPES].reverse().join(','),
    META_PUBLIC_TRAFFIC_APPROVED: 'true',
    META_INSTAGRAM_PUBLIC_TRAFFIC_APPROVED: 'true',
    LEADGEN_SWEEPER_ENABLED: 'true',
    SOCIAL_INBOX_SWEEPER_ENABLED: 'true',
    META_WEBHOOK_SPOOL_SWEEPER_ENABLED: 'true',
    META_SUBSCRIPTION_REPAIR_SWEEPER_ENABLED: 'true',
  };
}

function assetLinks() {
  return [{
    relation: ['delegate_permission/common.handle_all_urls'],
    target: {
      namespace: 'android_app',
      package_name: 'com.anvatrix.aicrm',
      sha256_cert_fingerprints: [FINGERPRINT],
    },
  }];
}

function appleAssociation() {
  return {
    applinks: {
      details: [{
        appIDs: [IOS_APP_ID],
        components: [
          { '/': '/app/social/facebook-connect*' },
          { '/': '/app/social/instagram-connect*' },
        ],
      }],
    },
  };
}

describe('Meta environment preflight', () => {
  it('passes the exact production contract without exposing secret values', () => {
    const env = validEnvironment();
    const result = checkMetaEnvironment(env);
    assert.equal(result.ok, true);
    const output = formatEnvironmentChecks(result);
    assert.ok(!output.includes(env.META_APP_SECRET));
    assert.ok(!output.includes(env.META_INSTAGRAM_APP_SECRET));
    assert.ok(!output.includes(env.META_VERIFY_TOKEN));
    assert.ok(!output.includes(env.DB_ENCRYPTION_KEY));
  });

  it('rejects one Login for Business configuration reused by both channels', () => {
    const env = validEnvironment();
    env.META_INSTAGRAM_LOGIN_CONFIG_ID = ` ${env.META_FACEBOOK_LOGIN_CONFIG_ID} `;
    const result = checkMetaEnvironment(env);
    const distinct = result.checks.find(
      (check) => check.name === 'Facebook and Instagram Login configuration ids are distinct',
    );
    assert.equal(result.ok, false);
    assert.equal(distinct?.ok, false);
    assert.match(distinct?.failure || '', /must use different reviewed Login for Business configurations/);
    assert.ok(!formatEnvironmentChecks(result).includes(env.META_FACEBOOK_LOGIN_CONFIG_ID));
  });

  it('requires credential-isolated apps for simultaneous Facebook and Instagram login', () => {
    const env = validEnvironment();
    env.META_INSTAGRAM_APP_ID = env.META_APP_ID;
    env.META_INSTAGRAM_APP_SECRET = env.META_APP_SECRET;
    const result = checkMetaEnvironment(env);

    assert.equal(result.ok, false);
    assert.equal(result.checks.find(
      (check) => check.name === 'Facebook and direct Instagram app ids are distinct',
    )?.ok, false);
    assert.equal(result.checks.find(
      (check) => check.name === 'Facebook and direct Instagram app secrets are distinct',
    )?.ok, false);
    const output = formatEnvironmentChecks(result);
    assert.ok(!output.includes(env.META_APP_ID));
    assert.ok(!output.includes(env.META_APP_SECRET));
  });

  it('applies the distinct-ID check to the legacy Facebook alias without duplicating missing-ID failures', () => {
    const legacy = validEnvironment();
    delete legacy.META_FACEBOOK_LOGIN_CONFIG_ID;
    legacy.META_LOGIN_CONFIG_ID = legacy.META_INSTAGRAM_LOGIN_CONFIG_ID;
    const legacyResult = checkMetaEnvironment(legacy);
    assert.equal(legacyResult.checks.find(
      (check) => check.name === 'Facebook and Instagram Login configuration ids are distinct',
    )?.ok, false);

    const missing = validEnvironment();
    missing.META_FACEBOOK_LOGIN_CONFIG_ID = '';
    missing.META_INSTAGRAM_LOGIN_CONFIG_ID = '';
    const missingResult = checkMetaEnvironment(missing);
    assert.equal(missingResult.checks.find(
      (check) => check.name === 'META_FACEBOOK_LOGIN_CONFIG_ID is configured and numeric',
    )?.ok, false);
    assert.equal(missingResult.checks.find(
      (check) => check.name === 'META_INSTAGRAM_LOGIN_CONFIG_ID is configured and numeric',
    )?.ok, false);
    assert.equal(missingResult.checks.find(
      (check) => check.name === 'Facebook and Instagram Login configuration ids are distinct',
    )?.ok, true);
  });

  it('fails HTTP URLs, scope drift, the public flag, and every disabled worker', () => {
    const env = validEnvironment();
    env.API_BASE_URL = 'http://crmapi.anvatrix.org';
    env.META_FACEBOOK_OAUTH_SCOPES = `${REQUIRED_FACEBOOK_SCOPES.join(',')},instagram_manage_insights`;
    env.META_INSTAGRAM_OAUTH_SCOPES = REQUIRED_INSTAGRAM_SCOPES.slice(1).join(',');
    env.META_INSTAGRAM_BUSINESS_OAUTH_SCOPES =
      REQUIRED_INSTAGRAM_BUSINESS_SCOPES.slice(1).join(',');
    env.META_INSTAGRAM_APP_SECRET = '';
    env.META_FACEBOOK_LOGIN_CONFIG_ID = '';
    env.META_INSTAGRAM_LOGIN_CONFIG_ID = '';
    env.META_PUBLIC_TRAFFIC_APPROVED = 'false';
    env.META_INSTAGRAM_PUBLIC_TRAFFIC_APPROVED = 'false';
    env.LEADGEN_SWEEPER_ENABLED = 'false';
    env.SOCIAL_INBOX_SWEEPER_ENABLED = '';
    env.META_WEBHOOK_SPOOL_SWEEPER_ENABLED = '0';
    env.META_SUBSCRIPTION_REPAIR_SWEEPER_ENABLED = 'false';
    const result = checkMetaEnvironment(env);
    assert.equal(result.ok, false);
    for (const label of [
      'API_BASE_URL uses HTTPS',
      'META_FACEBOOK_OAUTH_SCOPES is the exact Facebook scope set',
      'META_INSTAGRAM_OAUTH_SCOPES is the exact Instagram scope set',
      'META_INSTAGRAM_BUSINESS_OAUTH_SCOPES is the exact page-less Instagram scope set',
      'META_INSTAGRAM_APP_SECRET is configured',
      'META_FACEBOOK_LOGIN_CONFIG_ID is configured and numeric',
      'META_INSTAGRAM_LOGIN_CONFIG_ID is configured and numeric',
      'META_PUBLIC_TRAFFIC_APPROVED is true',
      'META_INSTAGRAM_PUBLIC_TRAFFIC_APPROVED is true',
      'LEADGEN_SWEEPER_ENABLED is explicitly true',
      'SOCIAL_INBOX_SWEEPER_ENABLED is explicitly true',
      'META_WEBHOOK_SPOOL_SWEEPER_ENABLED is explicitly true',
      'META_SUBSCRIPTION_REPAIR_SWEEPER_ENABLED is explicitly true',
    ]) {
      assert.equal(result.checks.find((check) => check.name === label)?.ok, false, label);
    }
  });

  it('uses the runtime default scope set but rejects missing, extra, and duplicate scopes', () => {
    // Comment moderation and ads_management are withheld pending App Review;
    // see services/metaPermissions.js. Every requested scope below has Advanced
    // Access, so a client with no role on the app can actually grant them.
    assert.deepEqual(REQUIRED_FACEBOOK_SCOPES, [
      'pages_show_list',
      'pages_read_engagement',
      'pages_manage_metadata',
      'pages_messaging',
      'leads_retrieval',
      'pages_manage_ads',
    ]);
    assert.deepEqual(REQUIRED_INSTAGRAM_SCOPES, [
      'pages_show_list',
      'pages_manage_metadata',
      'pages_read_engagement',
      'instagram_basic',
      'instagram_manage_messages',
    ]);
    assert.deepEqual(REQUIRED_INSTAGRAM_BUSINESS_SCOPES, [
      'instagram_business_basic',
      'instagram_business_manage_messages',
    ]);
    for (const withheld of [
      'pages_read_user_content',
      'pages_manage_engagement',
      'instagram_manage_comments',
      'instagram_business_manage_comments',
      'ads_management',
    ]) {
      assert.equal(REQUIRED_FACEBOOK_SCOPES.includes(withheld), false, withheld);
      assert.equal(REQUIRED_INSTAGRAM_SCOPES.includes(withheld), false, withheld);
      assert.equal(REQUIRED_INSTAGRAM_BUSINESS_SCOPES.includes(withheld), false, withheld);
    }
    assert.equal(exactScopeSet(undefined, REQUIRED_FACEBOOK_SCOPES), true);
    assert.equal(exactScopeSet(
      REQUIRED_FACEBOOK_SCOPES.slice(1).join(','), REQUIRED_FACEBOOK_SCOPES,
    ), false);
    assert.equal(exactScopeSet(
      `${REQUIRED_FACEBOOK_SCOPES.join(',')},email`, REQUIRED_FACEBOOK_SCOPES,
    ), false);
    assert.equal(exactScopeSet(
      `${REQUIRED_INSTAGRAM_SCOPES.slice(0, -1).join(',')},business_management`,
      REQUIRED_INSTAGRAM_SCOPES,
    ), false);
  });

  it('rejects non-canonical base URLs that would corrupt callback paths', () => {
    const env = validEnvironment();
    env.APP_BASE_URL = 'https://crm.anvatrix.org/';
    env.API_BASE_URL = 'https://crmapi.anvatrix.org/v1';
    const result = checkMetaEnvironment(env);
    assert.equal(result.ok, false);
    assert.equal(result.checks.find((check) => check.name === 'APP_BASE_URL uses HTTPS')?.ok, false);
    assert.equal(result.checks.find((check) => check.name === 'API_BASE_URL uses HTTPS')?.ok, false);
    for (const invalid of [
      'https://crm.anvatrix.org/',
      'https://crm.anvatrix.org/nested',
      'https://localhost',
      'https://127.0.0.1',
    ]) {
      assert.equal(validHttpsBase(invalid), false, invalid);
    }
  });
});

describe('Meta production environment template', () => {
  it('keeps every canonical Meta assignment and the direct Instagram defaults', () => {
    const canonical = readEnvAssignments(path.resolve(__dirname, '..', '.env.example'));
    const production = readEnvAssignments(path.resolve(
      __dirname, '..', '..', 'deploy', 'hostinger', '.env.production.example',
    ));
    const canonicalMetaKeys = [...canonical.keys()].filter((name) => name.startsWith('META_'));

    assert.deepEqual(
      canonicalMetaKeys.filter((name) => !production.has(name)),
      [],
      'production template is missing canonical Meta variables',
    );
    assert.equal(
      production.get('META_INSTAGRAM_BUSINESS_OAUTH_SCOPES'),
      REQUIRED_INSTAGRAM_BUSINESS_SCOPES.join(','),
    );
    assert.equal(production.get('META_INSTAGRAM_GRAPH_API_VERSION'), 'v26.0');
    assert.equal(production.get('META_INSTAGRAM_PUBLIC_TRAFFIC_APPROVED'), 'false');
    for (const name of ['META_INSTAGRAM_APP_ID', 'META_INSTAGRAM_APP_SECRET']) {
      assert.match(
        production.get(name) || '',
        /^(?:|REPLACE(?:-.+)?)$/i,
        `${name} must remain a non-secret placeholder`,
      );
    }
  });
});

describe('Meta app-link association preflight', () => {
  it('requires the owner-supplied Android fingerprint and exact signed iOS app ID', () => {
    validateAssetLinks(assetLinks(), [FINGERPRINT]);
    validateAppleAssociation(appleAssociation(), IOS_APP_ID);
    assert.throws(() => validateAssetLinks(assetLinks(), [Array(32).fill('BB').join(':')]),
      /owner-supplied signing fingerprint/);
    assert.throws(() => validateAppleAssociation(appleAssociation(),
      'ZZZZZ99999.com.anvatrix.anvatrixCrm'), /owner-supplied signed app ID/);
    assert.throws(() => validateAppleAssociation({ applinks: { details: [{
      appIDs: [IOS_APP_ID], components: [
        { '/': '/app/social/facebook-connect*' },
        { '/': '/app/social/instagram-connect*', exclude: true },
      ],
    }] } }, IOS_APP_ID), /does not allow/);
    assert.throws(() => validateAppleAssociation({ applinks: { details: [{
      appIDs: [IOS_APP_ID], paths: [
        '/app/social/facebook-connect*',
        '/app/social/instagram-connect-evil',
      ],
    }] } }, IOS_APP_ID), /does not allow/);
  });

  it('requires all three endpoints to return HTTP 200 application/json', async () => {
    const requestedPaths = [];
    const fetchImpl = async (url) => {
      requestedPaths.push(String(url.pathname));
      return new Response(JSON.stringify(
        String(url.pathname).includes('assetlinks') ? assetLinks() : appleAssociation(),
      ), { status: 200, headers: { 'content-type': 'application/json; charset=utf-8' } });
    };
    const result = await runAssociationChecks({
      appBaseUrl: 'https://crm.anvatrix.org',
      androidFingerprints: FINGERPRINT,
      iosAppId: IOS_APP_ID,
      fetchImpl,
    });
    assert.equal(result.ok, true);
    assert.equal(result.checks.length, 3);
    assert.deepEqual(requestedPaths, [
      '/.well-known/assetlinks.json',
      '/.well-known/apple-app-site-association',
      '/apple-app-site-association',
    ]);
    await assert.rejects(() => runAssociationChecks({
      appBaseUrl: 'https://crm.anvatrix.org/nested',
      androidFingerprints: FINGERPRINT,
      iosAppId: IOS_APP_ID,
      fetchImpl,
    }), /without a path/);
  });

  it('fails a Flutter HTML fallback even when the body is syntactically harmless', async () => {
    const fetchImpl = async () => new Response('<html></html>', {
      status: 200,
      headers: { 'content-type': 'text/html' },
    });
    const result = await runAssociationChecks({
      appBaseUrl: 'https://crm.anvatrix.org',
      androidFingerprints: FINGERPRINT,
      iosAppId: IOS_APP_ID,
      fetchImpl,
    });
    assert.equal(result.ok, false);
    assert.ok(result.checks.every((check) => /Content-Type application\/json/.test(check.failure)));
  });
});

describe('Meta migration security contract helpers', () => {
  const table = 'social_messages';
  const policies = [
    {
      tablename: table,
      policyname: `tenant_iso_${table}`,
      permissive: 'PERMISSIVE',
      roles: ['anvatrix_app'],
      cmd: 'ALL',
      qual: '(tenant_id = anvatrix.current_tenant_id())',
      with_check: '(tenant_id = anvatrix.current_tenant_id())',
    },
    {
      tablename: table,
      policyname: `platform_all_${table}`,
      permissive: 'PERMISSIVE',
      roles: ['anvatrix_platform_app'],
      cmd: 'ALL',
      qual: 'true',
      with_check: 'true',
    },
  ];

  it('accepts only the canonical two-policy set', () => {
    assert.equal(exactPolicySet(policies, table), true);
    assert.equal(exactPolicySet([...policies, { ...policies[0], policyname: 'extra' }], table), false);
    assert.equal(exactPolicySet(policies.map((policy, index) => index
      ? policy : { ...policy, qual: 'true' }), table), false);
  });

  it('requires exact role privilege sets and rejects extra privileges', () => {
    const rows = ['SELECT', 'INSERT', 'UPDATE', 'DELETE'].map((privilege_type) => ({
      table_name: table,
      grantee: 'anvatrix_app',
      privilege_type,
    }));
    assert.equal(exactPrivileges(rows, table, 'anvatrix_app'), true);
    assert.equal(exactPrivileges([...rows, {
      table_name: table, grantee: 'anvatrix_app', privilege_type: 'TRUNCATE',
    }], table, 'anvatrix_app'), false);
    assert.equal(exactPrivileges(rows.map((row, index) => index === 0
      ? { ...row, is_grantable: 'YES' } : row), table, 'anvatrix_app'), false);
    assert.equal(exactPrivileges(rows, table, 'PUBLIC', []), true);
    assert.equal(noUnexpectedPrivileges(rows, [], table, ['anvatrix_app']), true);
    assert.equal(noUnexpectedPrivileges([...rows, {
      table_name: table, grantee: 'unexpected_reader', privilege_type: 'SELECT',
    }], [], table, ['anvatrix_app']), false);
    assert.equal(noUnexpectedPrivileges(rows, [{
      table_name: table, column_name: 'raw_payload', acl: '{unexpected_reader=r}',
    }], table, ['anvatrix_app']), false);
  });
});
