#!/bin/bash
set -e
pnpm install --frozen-lockfile

# Apply branches_showroom_code_unique constraint non-interactively before push
node -e "
const { Pool } = require('pg');
const pool = new Pool({ connectionString: process.env.EXTERNAL_DB_URL });
pool.query(\`
  ALTER TABLE branches
  ADD CONSTRAINT branches_showroom_code_unique UNIQUE (showroom_code)
\`).then(() => {
  console.log('branches_showroom_code_unique constraint added');
  pool.end();
}).catch(err => {
  if (err.code === '42P07') {
    console.log('branches_showroom_code_unique already exists, skipping');
  } else {
    console.error('Constraint error (non-fatal):', err.message);
  }
  pool.end();
});
" || true

pnpm --filter @workspace/db run push-force </dev/null || true
