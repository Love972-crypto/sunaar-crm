// ============================================================================
// Anvatrix AI CRM — write the OpenAPI spec to disk  (apptask Day 10 · T4)
// ============================================================================
//   npm run openapi    → regenerates backend/docs/openapi.json
//
// Pure codegen: imports the Zod-derived document from src/openapi.js and writes
// it out. No DB, no network — safe to run anywhere. The committed docs/openapi.json
// is the artifact reviewers / a Swagger UI / the Flutter client codegen consume.

const fs = require('fs');
const path = require('path');

const { buildOpenApiDocument } = require('../src/openapi');

const outPath = path.join(__dirname, '..', 'docs', 'openapi.json');
fs.mkdirSync(path.dirname(outPath), { recursive: true });

const doc = buildOpenApiDocument();
fs.writeFileSync(outPath, JSON.stringify(doc, null, 2) + '\n');

const paths = Object.keys(doc.paths || {}).length;
const schemas = Object.keys((doc.components && doc.components.schemas) || {}).length;
console.log(`[openapi] wrote ${outPath} — ${paths} paths, ${schemas} schemas`);
