// Interactive 2FA enrollment for the bootstrap platform_owner.
//
// Run AFTER the server is up (in another terminal: `npm run dev`):
//   node enroll-2fa.js
//
// It logs in with the PLATFORM_OWNER_* creds from .env, fetches a TOTP secret,
// prints it to THIS terminal (add it to your authenticator app), then LOOPS
// asking for the 6-digit code until one is accepted — WITHOUT regenerating the
// secret on each retry, so a wrong code never invalidates your authenticator
// entry. Each code is checked LOCALLY (the same check the server uses) before
// being sent, so a stale-secret app or a skewed phone clock gets a clear
// diagnosis instead of a bare "invalid_totp".
// Shell-agnostic (works in PowerShell, cmd, bash) — no curl/quoting needed.
const readline = require('readline');
const { config } = require('./src/config');
const { verifyTotp } = require('./src/services/totp');

const BASE = `http://127.0.0.1:${config.port}/platform/auth`;
const rl = readline.createInterface({ input: process.stdin, output: process.stdout });
const ask = (q) => new Promise((r) => rl.question(q, (a) => r(a.trim())));

async function jpost(path, body, token) {
  const headers = { 'Content-Type': 'application/json' };
  if (token) headers.Authorization = `Bearer ${token}`;
  const res = await fetch(BASE + path, {
    method: 'POST',
    headers,
    body: body ? JSON.stringify(body) : undefined,
  });
  let data;
  try { data = await res.json(); } catch { data = {}; }
  return { status: res.status, data };
}

async function main() {
  const o = config.platformOwner;
  if (!o.email || !o.password) {
    console.error('PLATFORM_OWNER_EMAIL / PLATFORM_OWNER_PASSWORD missing in .env');
    process.exit(1);
  }

  console.log(`\n-> Logging in as ${o.email} ...`);
  let login;
  try {
    login = await jpost('/login', { email: o.email, password: o.password });
  } catch (e) {
    console.error('  x cannot reach the server — is `npm run dev` running?', e.message);
    process.exit(1);
  }
  if (login.status !== 200) {
    console.error('  x login failed:', login.status, login.data);
    process.exit(1);
  }
  if (login.data.mfa_required) {
    console.log('  i 2FA is ALREADY enabled on this account — nothing to enroll.');
    process.exit(0);
  }
  if (!login.data.mfa_setup_required || !login.data.setup_token) {
    console.error('  x unexpected login response:', login.data);
    process.exit(1);
  }
  const setupToken = login.data.setup_token;
  console.log('  ok got setup token (valid ~30 min)');

  console.log('-> Requesting a FRESH TOTP secret ...');
  const setup = await jpost('/2fa/setup', null, setupToken);
  if (setup.status !== 200) {
    console.error('  x setup failed:', setup.status, setup.data);
    process.exit(1);
  }
  const secret = setup.data.secret;

  console.log('\n  ============================================================');
  console.log('   IMPORTANT: this is a NEW secret. If a previous try left an');
  console.log('   "Anvatrix Platform" entry in your app, DELETE it first — an old');
  console.log('   entry holds an old secret and its codes will NEVER be accepted.');
  console.log('  ------------------------------------------------------------');
  console.log('   Add to Google Authenticator / Authy:');
  console.log('     Account : ' + o.email);
  console.log('     Key     : ' + secret);
  console.log('     Type    : Time-based');
  console.log('   (or scan this otpauth URL as a QR code):');
  console.log('     ' + setup.data.otpauth_url);
  console.log('  ============================================================\n');

  // Retry loop. The secret is NOT regenerated in here, so a wrong code is
  // harmless — just try the next one. Each code is verified locally first (same
  // check the server runs) to diagnose a stale-secret app or skewed clock.
  // eslint-disable-next-line no-constant-condition
  while (true) {
    const input = await ask('Enter the 6-digit code from the "Anvatrix Platform" entry (or "q" to quit): ');
    if (input.toLowerCase() === 'q') {
      console.log('  i aborted — nothing changed; re-run any time: node enroll-2fa.js');
      return;
    }
    const code = input.replace(/\D/g, '');
    if (code.length !== 6) {
      console.log('  ! that is not a 6-digit code — try again.\n');
      continue;
    }
    if (!verifyTotp(code, secret)) {
      console.log('  x that code does NOT match this secret. Most likely either:');
      console.log('      - your app still has an OLD "Anvatrix Platform" entry — delete it,');
      console.log('        then add the Key printed above, OR');
      console.log('      - your phone clock is off — turn on automatic/network time (in Google');
      console.log('        Authenticator: ⋮ menu -> Time correction for codes -> Sync now).');
      console.log('    Then wait for the NEXT code and try again.\n');
      continue;
    }

    console.log('-> Code matches — enabling 2FA ...');
    const enable = await jpost('/2fa/enable', { totp: code }, setupToken);
    if (enable.status !== 200) {
      // Rare: the 30s window rolled over right at submit time — just loop.
      console.log('  ! the code expired at the last second — try the next one.\n');
      continue;
    }

    console.log('\n  ok 2FA ENABLED — you now have a full platform session.');
    console.log('\n  SAVE THESE RECOVERY CODES (shown ONCE, each usable once):');
    (enable.data.recovery_codes || []).forEach((c, i) =>
      console.log('     ' + String(i + 1).padStart(2, ' ') + '. ' + c)
    );
    console.log('\n  Keep them somewhere safe (a password manager). From now on log in');
    console.log('  with: email + password + a 6-digit code.\n');
    return;
  }
}

main()
  .catch((e) => { console.error('error:', e.message); process.exitCode = 1; })
  .finally(() => rl.close());
