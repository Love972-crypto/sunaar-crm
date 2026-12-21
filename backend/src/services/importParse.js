// ============================================================================
// Import parsing helpers (§7.10 · Day 22 — column mapping + date-format detect).
// PURE, side-effect-free functions (no R2, no DB) so they're directly unit-tested.
// The route reads the file bytes from R2 and feeds them here.
// ============================================================================
const { parse: parseCsvSync } = require('csv-parse/sync');
const iconv = require('iconv-lite');
const ExcelJS = require('exceljs');

// Customer fields a header can map to (drives the wizard dropdown). `date: true`
// marks fields that need a date-format confirmation in step 4.
const FIELD_TARGETS = [
  { field: 'name', label: 'Name', required: true },
  { field: 'phone', label: 'Phone' },
  { field: 'email', label: 'Email' },
  { field: 'city', label: 'City' },
  { field: 'state', label: 'State' },
  { field: 'pincode', label: 'Pincode' },
  { field: 'country', label: 'Country' },
  { field: 'source', label: 'Lead source' },
  { field: 'notes', label: 'Notes' },
  { field: 'dob', label: 'Date of birth', date: true },
  { field: 'doa', label: 'Anniversary', date: true },
  { field: 'gender', label: 'Gender' },
  { field: 'lifecycle_stage', label: 'Stage' },
  { field: 'temperature', label: 'Temperature' },
  { field: 'tags', label: 'Tags' },
];

// Header-alias library (Naam→name, Mobile No→phone, …). Lowercased, punctuation-
// stripped on both sides before matching.
const ALIASES = {
  name: ['name', 'naam', 'full name', 'fullname', 'customer name', 'lead name', 'contact name', 'client name', 'party name'],
  first_name: ['first name', 'firstname', 'fname', 'given name'],
  last_name: ['last name', 'lastname', 'surname', 'lname'],
  phone: ['phone', 'mobile', 'mobile no', 'mobile number', 'phone number', 'phone no', 'contact', 'contact no', 'contact number', 'whatsapp', 'whatsapp no', 'cell', 'cell no', 'number', 'ph', 'ph no'],
  email: ['email', 'e mail', 'email id', 'email address', 'mail', 'emailid'],
  city: ['city', 'town'],
  state: ['state', 'province'],
  pincode: ['pincode', 'pin', 'pin code', 'postal code', 'zip', 'zipcode', 'zip code'],
  country: ['country'],
  source: ['source', 'lead source', 'leadsource', 'channel'],
  notes: ['notes', 'note', 'remarks', 'remark', 'comment', 'comments', 'description', 'desc', 'message'],
  dob: ['dob', 'date of birth', 'birth date', 'birthdate', 'birthday'],
  doa: ['doa', 'anniversary', 'date of anniversary', 'anniversary date'],
  gender: ['gender', 'sex'],
  // 21-Dec-2026: the downloadable lead template has a Tags column — map it without a manual step.
  tags: ['tags', 'tag', 'labels', 'label'],
};

// ── encoding ─────────────────────────────────────────────────────────────────
/** Decode raw file bytes to a string using the (chardet-)detected encoding. */
function decodeBytes(buffer, encoding) {
  const enc = (encoding || 'UTF-8').toLowerCase();
  try {
    if (enc.includes('utf-8') || enc === 'ascii') return stripBom(buffer.toString('utf8'));
    if (iconv.encodingExists(enc)) return stripBom(iconv.decode(buffer, enc));
  } catch (_) {
    // fall through to utf8
  }
  return stripBom(buffer.toString('utf8'));
}

function stripBom(s) {
  return s.charCodeAt(0) === 0xfeff ? s.slice(1) : s;
}

// ── CSV / Excel → { headers, rows } (rows = data only, array of string[]) ──────
function parseCsv(text) {
  const records = parseCsvSync(text, {
    skip_empty_lines: true,
    relax_column_count: true,
    relax_quotes: true,
    bom: true,
    trim: true,
  });
  if (!records.length) return { headers: [], rows: [] };
  const headers = (records[0] || []).map((h) => String(h ?? '').trim());
  const rows = records.slice(1).map((r) => r.map((c) => String(c ?? '').trim()));
  return { headers, rows };
}

function cellToString(v) {
  if (v == null) return '';
  if (v instanceof Date) return v.toISOString().slice(0, 10); // Excel dates → unambiguous ISO
  if (typeof v === 'object') {
    if (v.text != null) return String(v.text).trim(); // rich text / hyperlink
    if (v.result != null) return String(v.result).trim(); // formula result
    return String(v).trim();
  }
  return String(v).trim();
}

/** Read the largest non-empty worksheet of an .xlsx buffer → { headers, rows }. */
async function parseExcel(buffer) {
  const wb = new ExcelJS.Workbook();
  await wb.xlsx.load(buffer);
  let ws = null;
  let maxRows = -1;
  wb.eachSheet((sheet) => {
    if (sheet.rowCount > maxRows) {
      maxRows = sheet.rowCount;
      ws = sheet;
    }
  });
  if (!ws) return { headers: [], rows: [] };
  const all = [];
  ws.eachRow((row) => {
    const vals = (row.values || []).slice(1).map(cellToString); // row.values is 1-indexed
    all.push(vals);
  });
  // Drop fully-empty rows.
  const nonEmpty = all.filter((r) => r.some((c) => c !== ''));
  if (!nonEmpty.length) return { headers: [], rows: [] };
  const headers = nonEmpty[0].map((h) => String(h ?? '').trim());
  return { headers, rows: nonEmpty.slice(1) };
}

/** Dispatch to CSV or Excel by extension / content-type. Excel uses the raw
 *  buffer (it's a binary zip); CSV/TSV/TXT is decoded with [encoding] first. */
async function parseFile({ buffer, encoding, fileName = '', contentType = '' }) {
  const name = fileName.toLowerCase();
  // CONTENT-FIRST detection: an .xlsx is a ZIP archive → magic bytes "PK" (0x50
  // 0x4B …). The filename / content-type from a web file picker can be empty or
  // wrong, which silently routed real Excel files to the CSV parser (→ garbage →
  // "no headers"). Sniffing the bytes is bulletproof.
  const isZip =
    buffer.length >= 4 &&
    buffer[0] === 0x50 &&
    buffer[1] === 0x4b &&
    (buffer[2] === 0x03 || buffer[2] === 0x05 || buffer[2] === 0x07) &&
    (buffer[3] === 0x04 || buffer[3] === 0x06 || buffer[3] === 0x08);
  const isExcel =
    isZip ||
    name.endsWith('.xlsx') ||
    name.endsWith('.xls') ||
    contentType.includes('spreadsheetml') ||
    contentType.includes('ms-excel');
  if (isExcel) return parseExcel(buffer);
  const text = decodeBytes(buffer, encoding);
  return parseCsv(text);
}

// ── header → field auto-mapping ────────────────────────────────────────────────
function normalizeHeader(h) {
  return String(h || '')
    .toLowerCase()
    .replace(/[._/\\-]+/g, ' ')
    .replace(/[^a-z0-9 ]+/g, '')
    .replace(/\s+/g, ' ')
    .trim();
}

/** Suggest a `{ header: field }` map from a header row. First match wins; a field
 *  is never auto-assigned to two headers. */
function suggestMapping(headers) {
  const out = {};
  const used = new Set();
  for (const header of headers) {
    const norm = normalizeHeader(header);
    if (!norm) continue;
    for (const [field, aliases] of Object.entries(ALIASES)) {
      if (used.has(field)) continue;
      if (aliases.includes(norm)) {
        out[header] = field;
        used.add(field);
        break;
      }
    }
  }
  return out;
}

// ── Indian number / date helpers ───────────────────────────────────────────────
/** Strip grouping commas so Indian `1,00,000` (and Western `100,000`) → 100000. */
function cleanIndianNumber(raw) {
  if (raw == null) return null;
  const s = String(raw).replace(/[, ]+/g, '').trim();
  if (!/^[-+]?\d+(\.\d+)?$/.test(s)) return null;
  return Number(s);
}

const _ISO = /^\d{4}-\d{1,2}-\d{1,2}$/;
const _DMY = /^(\d{1,2})[/.-](\d{1,2})[/.-](\d{2,4})$/;

/**
 * Detect a column's date format from its values (§7.10 algorithm):
 *   • ISO YYYY-MM-DD                     → 'ISO'      (unambiguous)
 *   • any 1st part > 12                  → 'DMY'      (1st part must be the day)
 *   • any 2nd part > 12                  → 'MDY'      (2nd part must be the day)
 *   • both > 12 across rows              → 'mixed'    (flag — inconsistent)
 *   • all parts ≤ 12                     → 'ambiguous'→ ASK the user
 *   • no value looks like a date         → null       (not a date column)
 * Returns { format, sample } (sample = a representative ambiguous value to show).
 */
function detectDateFormat(values) {
  const vals = (values || []).map((v) => String(v ?? '').trim()).filter(Boolean);
  if (!vals.length) return null;

  let dateLike = 0;
  let iso = 0;
  let firstGt12 = false;
  let secondGt12 = false;
  let sample = null;

  for (const v of vals) {
    if (_ISO.test(v)) {
      dateLike += 1;
      iso += 1;
      continue;
    }
    const m = _DMY.exec(v);
    if (!m) continue;
    dateLike += 1;
    const a = parseInt(m[1], 10);
    const b = parseInt(m[2], 10);
    if (a > 12) firstGt12 = true;
    if (b > 12) secondGt12 = true;
    if (a <= 12 && b <= 12 && sample == null) sample = v; // a value that needs asking
  }

  if (dateLike === 0) return null; // not a date column
  if (iso === dateLike) return { format: 'ISO', sample: vals[0] };
  if (firstGt12 && secondGt12) return { format: 'mixed', sample: sample ?? vals[0] };
  if (firstGt12) return { format: 'DMY', sample: vals.find((v) => _DMY.test(v)) ?? vals[0] };
  if (secondGt12) return { format: 'MDY', sample: vals.find((v) => _DMY.test(v)) ?? vals[0] };
  return { format: 'ambiguous', sample: sample ?? vals[0] };
}

/** Column index → up to [limit] non-empty sample values. */
function columnValues(rows, colIndex, limit = 20) {
  const out = [];
  for (const r of rows) {
    const v = r[colIndex];
    if (v != null && String(v).trim() !== '') {
      out.push(String(v).trim());
      if (out.length >= limit) break;
    }
  }
  return out;
}

/**
 * For each header, sample its column and (if it looks like dates) detect the
 * format. Returns [{ header, index, format, sample }] for DATE-looking columns only.
 */
function analyzeDateColumns(headers, rows) {
  const cols = [];
  headers.forEach((header, i) => {
    const det = detectDateFormat(columnValues(rows, i));
    if (det) cols.push({ header, index: i, format: det.format, sample: det.sample });
  });
  return cols;
}

module.exports = {
  FIELD_TARGETS,
  ALIASES,
  decodeBytes,
  parseCsv,
  parseExcel,
  parseFile,
  normalizeHeader,
  suggestMapping,
  cleanIndianNumber,
  detectDateFormat,
  columnValues,
  analyzeDateColumns,
};
