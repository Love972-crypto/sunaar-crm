// ============================================================================
// Import row → customer mapping + validation (§7.10 · Day 23).
// PURE helpers (no DB) so they unit-test directly. The route parses the file
// (importParse), then for each data row calls buildRow() + validateRow(), and
// the runner inserts/upserts the valid ones.
// ============================================================================

const _pad = (n) => String(n).padStart(2, '0');

function _isoOrNull(y, mon, day) {
  if (!(mon >= 1 && mon <= 12) || !(day >= 1 && day <= 31)) return null;
  if (!(y >= 1900 && y <= 2200)) return null;
  // Reject IMPOSSIBLE calendar dates (Feb 30, 31 Apr, 29 Feb in a non-leap year):
  // day 1..31 alone lets them through, and the resulting string throws 22008 at
  // the DATE column — which (with no per-row savepoint) aborts the whole import.
  // A bad date must return null (field dropped, row still imports).
  const d = new Date(Date.UTC(y, mon - 1, day));
  if (d.getUTCFullYear() !== y || d.getUTCMonth() !== mon - 1 || d.getUTCDate() !== day) {
    return null;
  }
  return `${y}-${_pad(mon)}-${_pad(day)}`;
}

/**
 * Parse a raw date cell to ISO `YYYY-MM-DD` using the CONFIRMED column format
 * ('ISO' | 'DMY' | 'MDY'). Numeric D/M/Y is reordered per [format]; an already-ISO
 * value (incl. exceljs's Excel-date→ISO) passes through; a text-month value like
 * "20 Jul 2022" falls back to Date parsing. Returns null if unparseable.
 * NOTE: the Date fallback is ONLY used for non-numeric strings — numeric
 * "03/04/2024" is reordered by [format] (never guessed), so DD/MM vs MM/DD stays
 * the user's choice.
 */
function parseDate(value, format = 'DMY') {
  if (value == null) return null;
  const s = String(value).trim();
  if (!s) return null;

  let m = /^(\d{4})-(\d{1,2})-(\d{1,2})$/.exec(s); // ISO
  if (m) return _isoOrNull(+m[1], +m[2], +m[3]);

  m = /^(\d{1,2})[/.\-](\d{1,2})[/.\-](\d{2,4})$/.exec(s); // numeric D/M/Y or M/D/Y
  if (m) {
    let y = +m[3];
    if (y < 100) y += y >= 70 ? 1900 : 2000; // 2-digit year heuristic
    const a = +m[1];
    const b = +m[2];
    const day = format === 'MDY' ? b : a;
    const mon = format === 'MDY' ? a : b;
    return _isoOrNull(y, mon, day);
  }

  // Text month ("20 Jul 2022", "Jul 20, 2022") — let Date parse it (unambiguous).
  const d = new Date(s);
  if (!Number.isNaN(d.getTime())) {
    return `${d.getFullYear()}-${_pad(d.getMonth() + 1)}-${_pad(d.getDate())}`;
  }
  return null;
}

const DATE_FIELDS = new Set(['dob', 'doa']);
const ENUM_FIELDS = {
  lifecycle_stage: new Set(['lead', 'opportunity', 'customer', 'won', 'lost']),
  temperature: new Set(['cold', 'warm', 'hot']),
};

/**
 * Map ONE data row → a { field: value } object using the confirmed mapping
 * ({ header: field }) and per-column date formats ({ header: 'DMY'|'MDY'|'ISO' }).
 *   • dob/doa  → parsed to ISO (or null if unparseable)
 *   • tags     → split on , ; |
 *   • lifecycle_stage / temperature → lowercased; dropped if not a known enum value
 *   • everything else → trimmed string (empty → omitted)
 * Headers mapped to the same field: last non-empty wins.
 */
function buildRow(headers, row, mapping, dateFormats = {}) {
  const out = {};
  headers.forEach((header, i) => {
    const field = mapping[header];
    if (!field) return; // unmapped / "don't import"
    const raw = row[i] == null ? '' : String(row[i]).trim();
    if (raw === '') return;

    if (DATE_FIELDS.has(field)) {
      const iso = parseDate(raw, dateFormats[header] || 'DMY');
      if (iso) out[field] = iso;
      return;
    }
    if (field === 'tags') {
      const tags = raw.split(/[,;|]/).map((t) => t.trim()).filter(Boolean);
      if (tags.length) out.tags = tags;
      return;
    }
    if (ENUM_FIELDS[field]) {
      const v = raw.toLowerCase();
      if (ENUM_FIELDS[field].has(v)) out[field] = v;
      return; // unknown enum value → skip (don't error the row)
    }
    out[field] = raw;
  });
  return out;
}

/** Validate a built row. A lead needs a name (the only NOT NULL identity field). */
function validateRow(fields) {
  if (!fields.name || String(fields.name).trim() === '') {
    return { ok: false, error: 'Missing Name' };
  }
  if (String(fields.name).length > 200) {
    return { ok: false, error: 'Name too long (max 200)' };
  }
  return { ok: true };
}

// ── the file's "Source" column → a lead-source row (21-Dec-2026) ─────────────────
// Until now the column was mapped and then dropped, so an imported lead had no source at all.
// A name the app already knows becomes that source, so the lead shows and reports under it;
// anything else is kept as a CSV import with the file's own wording as the subtype. Every
// imported lead gets a source row — with no Source column it is simply "CSV import".
const KNOWN_IMPORT_SOURCES = [
  [/^(facebook|fb)( ?(ads?|lead ?ads?|leads?))?$/, 'fb_lead_ads'],
  [/^(facebook )?messenger$/, 'facebook_message'],
  [/^(instagram|insta|ig)( ?dm)?$/, 'instagram_dm'],
  [/^(website|web|web ?form|website ?form|site)$/, 'web_form'],
  [/^(whatsapp|whats app|wa)$/, 'whatsapp_inbound'],
  [/^(google ?sheets?|sheets?)$/, 'google_sheets'],
  [/^(referral|reference|referred|refer)$/, 'referral'],
  [/^(phone|phone ?call|call|calling|tele ?calling)$/, 'phone_call'],
  [/^(manual|walk ?in|walkin|direct)$/, 'manual'],
];

function importSourceFor(text) {
  const raw = String(text == null ? '' : text).replace(/\s+/g, ' ').trim();
  if (!raw) return { source: 'excel_import', source_subtype: null };
  const key = raw.toLowerCase().replace(/[_-]+/g, ' ');
  for (const [re, code] of KNOWN_IMPORT_SOURCES) {
    if (re.test(key)) return { source: code, source_subtype: 'import' };
  }
  return { source: 'excel_import', source_subtype: raw.slice(0, 60) };
}

module.exports = { parseDate, buildRow, validateRow, DATE_FIELDS, ENUM_FIELDS, importSourceFor };
