// PM2 process config for the Anvatrix backend on a Hostinger VPS.
//
//   Start:  pm2 start  deploy/hostinger/ecosystem.config.js
//   Reload: pm2 reload deploy/hostinger/ecosystem.config.js --update-env
//   Logs:   pm2 logs anvatrix-backend
//
// 🔴 instances:1 + exec_mode:'fork' is LOAD-BEARING, not a stylistic default.
// The backend runs SEVEN in-process background sweepers (task reminders, SLA breach,
// import cleanup, dunning, attendance reminders, monthly leave accrual, onboarding
// email drip — see src/server.js start()). Under PM2 *cluster* mode (N instances)
// EACH instance starts its OWN copy of every sweeper → duplicate emails, double
// notifications, double leave accrual. Keep it a SINGLE fork. If you ever need more
// throughput, scale by running the sweepers in a separate single process, NOT by
// clustering this one.

const path = require('path');

// Resolve everything relative to THIS file, so the config works no matter where the
// repo is cloned (e.g. /var/www/anvatrix or /home/anvatrix/app).
const REPO_ROOT = path.resolve(__dirname, '..', '..');
const BACKEND = path.join(REPO_ROOT, 'backend');
const LOGS = path.join(REPO_ROOT, 'logs');

module.exports = {
  apps: [
    {
      name: 'anvatrix-backend',
      cwd: BACKEND,
      script: 'src/server.js',

      // ── single process — never cluster (see header) ──
      instances: 1,
      exec_mode: 'fork',

      // The app reads backend/.env itself via dotenv (cwd = backend). PM2 only needs to
      // force the environment; everything else comes from .env.
      env: { NODE_ENV: 'production' },

      // Restart if memory creeps past ~500MB (PG pools + pdfkit invoice rendering).
      max_memory_restart: '500M',

      // 🔴 MUST exceed the app's own graceful-drain hard-exit (10s in server.js shutdown()).
      // PM2 sends SIGINT on stop/reload; the app drains sweepers + both PG pools, then
      // exits. A too-short kill_timeout would SIGKILL it mid-drain (lost in-flight work).
      kill_timeout: 12000,

      // server.js handles SIGINT *and* SIGTERM, so PM2's default SIGINT is fine.
      autorestart: true,
      watch: false,

      // Logs live inside the one app folder (created by server-setup.sh).
      out_file: path.join(LOGS, 'backend-out.log'),
      error_file: path.join(LOGS, 'backend-err.log'),
      merge_logs: true,
      time: true,
    },
  ],
};
