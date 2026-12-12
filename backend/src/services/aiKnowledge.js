'use strict';
// ============================================================================
// AI Agents — knowledge base (22-Aug-2026). Extract → chunk → store (FTS always, embeddings when
// the tenant's provider offers them) → retrieve the best few chunks for a customer message and hand
// them to the system prompt as DATA. Sources: pasted text, FAQ (question + answer), a public web
// page (SSRF-guarded fetch), or an uploaded file from the PRIVATE R2 bucket (TXT / MD / CSV / DOCX /
// PDF). Ingestion runs inline (admin action, bounded sizes); the reply path only reads.
// ============================================================================
const crypto = require('node:crypto');
const chardet = require('chardet');
const JSZip = require('jszip');
const logger = require('../logger');
const { config } = require('../config');
const r2 = require('./r2');
const { decodeBytes } = require('./importParse');
const { assertPublicHttpsUrl } = require('./actionExecutor');
const { pinnedRequest } = require('./pinnedRequest');
const llm = require('./llm');
const aiAgents = require('./aiAgents');

const MAX_TEXT_CHARS = 400_000;      // ~100 pages
const MAX_FILE_BYTES = 10 * 1024 * 1024;
const MAX_URL_BYTES = 2 * 1024 * 1024;
const CHUNK_TARGET = 900;            // characters per chunk (~220 tokens)
const CHUNK_OVERLAP = 120;
const EMBED_BATCH = 48;

const TEXT_TYPES = new Set(['text/plain', 'text/markdown', 'text/csv', 'application/json']);
const DOCX = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
const PDF = 'application/pdf';
const ALLOWED_FILE_TYPES = new Set([...TEXT_TYPES, DOCX, PDF]);

// Only a positive probe is cached (a reload before migrate:all must self-heal).
let _ready = false;
async function tablesReady(db) {
  if (_ready === true && !config.isTest) return true;
  const { rows } = await db.query("SELECT to_regclass('anvatrix.ai_knowledge_docs') AS d, to_regclass('anvatrix.ai_knowledge_chunks') AS c");
  _ready = !!(rows[0].d && rows[0].c);
  return _ready;
}

// pgvector may live in public (fresh installs) or anvatrix (older migration search_path) — and may be
// absent entirely (self-hosted Postgres without the package). Resolve once; null = no vector search.
let _vectorSchema;
async function vectorSchema(db) {
  if (_vectorSchema !== undefined && !config.isTest) return _vectorSchema;
  try {
    const { rows } = await db.query(
      `SELECT n.nspname AS schema,
              EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'anvatrix' AND table_name = 'ai_knowledge_chunks' AND column_name = 'embedding') AS has_column
         FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace WHERE e.extname = 'vector'`,
    );
    _vectorSchema = rows.length && rows[0].has_column ? String(rows[0].schema) : null;
  } catch {
    _vectorSchema = null;
  }
  return _vectorSchema;
}
const qi = (ident) => '"' + String(ident).replace(/"/g, '""') + '"';

// The FAQ columns (migrate-ai-savings.sql) may be missing on a server that pulled the code before
// running migrate:all — everything degrades to plain chunks instead of failing every reply.
let _faqReady = false;
async function faqColumnsReady(db) {
  if (_faqReady === true && !config.isTest) return true;
  try {
    const { rows } = await db.query(
      `SELECT COUNT(*)::int AS n FROM information_schema.columns
        WHERE table_schema = 'anvatrix' AND table_name = 'ai_knowledge_chunks'
          AND column_name IN ('kind', 'question', 'question_norm', 'answer')`,
    );
    _faqReady = Number(rows[0].n) === 4;
  } catch {
    _faqReady = false;
  }
  return _faqReady;
}

// pg_trgm powers typo-tolerant FAQ matching ("timming" → "timing"); optional, like pgvector.
let _trgmSchema;
async function trgmSchema(db) {
  if (_trgmSchema !== undefined && !config.isTest) return _trgmSchema;
  try {
    const { rows } = await db.query(
      "SELECT n.nspname AS schema FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace WHERE e.extname = 'pg_trgm'",
    );
    _trgmSchema = rows.length ? String(rows[0].schema) : null;
  } catch {
    _trgmSchema = null;
  }
  return _trgmSchema;
}

// SELECT fragment for the FAQ columns — constant placeholders when they are not migrated yet.
const faqSelect = (ready) => (ready
  ? 'c.kind, c.question, c.answer,'
  : "'text'::text AS kind, NULL::text AS question, NULL::text AS answer,");

// Matching form of a question: lowercase, accent-free, punctuation-free, single-spaced.
// Decimal digits of the scripts our customers type in; folding them to ASCII means "१५०००" and
// "15000" compare as the same number instead of slipping past every digit check.
const DIGIT_BLOCKS = [0x0030, 0x0660, 0x06f0, 0x0966, 0x09e6, 0x0a66, 0x0ae6, 0x0b66, 0x0be6, 0x0c66, 0x0ce6, 0x0d66, 0x0e50, 0x0ed0];
function foldDigits(text) {
  return String(text).replace(/\p{Nd}/gu, (ch) => {
    const code = ch.codePointAt(0);
    for (const start of DIGIT_BLOCKS) {
      if (code >= start && code <= start + 9) return String(code - start);
    }
    return ch;
  });
}

function normalizeQuestion(q) {
  return foldDigits(String(q || ''))
    .toLowerCase()
    .normalize('NFKC')
    // Marks (\p{M}) are kept: Devanagari matras and the virama are marks, and stripping them turns
    // "क्या आप दिल्ली भेजते हैं" into "क य आप द ल ल भ जत ह" — every Hindi question would then collide.
    .replace(/[^\p{L}\p{N}\p{M}\s]/gu, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

// ---- "is this the SAME question?" ---------------------------------------------------------------
// A trigram score alone cannot tell "the 5 lakh plan" from "the 1 lakh plan", and pg_trgm's
// word_similarity scores a broad question 1.0 against a narrower stored one. So a fuzzy or semantic
// candidate is only allowed to answer when the two questions carry the SAME facts.
const NEGATIONS = new Set(['not', 'no', 'never', 'without', 'cannot', 'cant', 'dont', 'doesnt', 'isnt', 'arent', 'wont',
  'nahi', 'nahin', 'na', 'mat', 'bina', 'नहीं', 'ना', 'मत', 'बिना']);
let _questionStop = null;
function questionStop() {
  // STOPWORDS is declared further down (retrieval section) — resolve lazily, minus the negations,
  // which are the opposite of noise here.
  if (!_questionStop) _questionStop = new Set([...STOPWORDS].filter((w) => !NEGATIONS.has(w)));
  return _questionStop;
}

function questionTokens(norm) {
  const stop = questionStop();
  return String(norm || '').split(' ').filter((w) => w && !stop.has(w));
}

// Words that ARE numbers. They must match exactly: "teen" (3) and "tees" (30) differ by one letter,
// as do "saat" (7) and "saal" (year).
const NUMBER_WORDS = new Set((
  'one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty thirty forty fifty sixty seventy eighty ninety hundred thousand million billion half quarter dozen '
  + 'ek do dou teen tin char chaar paanch panch chhe che chha saat sat aath ath nau no das dus gyarah barah terah chaudah pandrah solah satrah atharah unnis bees pachchis tees chalis pachas saath sattar assi nabbe sau hazar hajar lakh lakhs crore crores arab '
  + 'एक दो तीन चार पांच पाँच छह सात आठ नौ दस ग्यारह बारह तेरह चौदह पंद्रह सोलह सत्रह अठारह उन्नीस बीस पच्चीस तीस चालीस पचास साठ सत्तर अस्सी नब्बे सौ हजार हज़ार लाख करोड़'
).split(/\s+/));

const VOWELS = /[aeiouyāīūअआइईउऊएऐओऔािीुूेैोौृंँ]/u;
const isNumberish = (t) => /\p{Nd}/u.test(t) || NUMBER_WORDS.has(t);
// "timmings" → "timings", "adress" → "adres", "address" → "adres"
const collapseRepeats = (t) => t.replace(/(.)\1+/gu, '$1');
const stripPlural = (t) => t.replace(/(es|s)$/u, '');

// Is `long` just `short` with one extra vowel? (colour/color, jewelery/jewelry)
function oneVowelApart(a, b) {
  const [short, long] = a.length <= b.length ? [a, b] : [b, a];
  if (long.length - short.length !== 1 || short.length < 3) return false;
  for (let i = 0; i < long.length; i += 1) {
    if (!VOWELS.test(long[i])) continue;
    if (long.slice(0, i) + long.slice(i + 1) === short) return true;
  }
  return false;
}

// The SAME word, written slightly differently — never a different word. No edit distance: a single
// substitution is exactly what separates Raipur from Rampur and Tuesday from Thursday.
function tokenMatches(a, b) {
  if (a === b) return true;
  if (isNumberish(a) || isNumberish(b)) return false;
  const ca = collapseRepeats(a);
  const cb = collapseRepeats(b);
  if (ca === cb) return true;
  const pa = collapseRepeats(stripPlural(a));
  const pb = collapseRepeats(stripPlural(b));
  if (pa === pb) return true;
  if (a.length < 4 || b.length < 4) return false;
  return oneVowelApart(ca, cb) || oneVowelApart(pa, pb);
}

// The matched words must appear in the same ORDER on both sides: "exchange 22 carat for 18 carat"
// and "exchange 18 carat for 22 carat" use the same words and mean opposite things.
function alignedInOrder(customer, stored) {
  let from = 0;
  for (const t of stored) {
    let at = -1;
    for (let i = from; i < customer.length; i += 1) {
      if (tokenMatches(customer[i], t)) { at = i; break; }
    }
    if (at < 0) return false;
    from = at + 1;
  }
  return true;
}

const hasNegation = (tokens) => tokens.some((t) => NEGATIONS.has(t));
// Numbers and number words IN ORDER — "22 … 18" is not "18 … 22".
const numberSequence = (tokens) => tokens.filter(isNumberish).join(',');

function sameQuestion(customerNorm, storedNorm) {
  const c = questionTokens(customerNorm);
  const s = questionTokens(storedNorm);
  if (!c.length || !s.length) return false;
  if (numberSequence(c) !== numberSequence(s)) return false;
  if (hasNegation(c) !== hasNegation(s)) return false;
  // A qualifier the other side never mentioned changes the answer ("in Mumbai", "on Sunday",
  // "5 lakh", "XL"), so coverage must hold in BOTH directions…
  if (!s.every((t) => c.some((x) => tokenMatches(x, t)))) return false;
  if (!c.every((t) => s.some((x) => tokenMatches(x, t)))) return false;
  // …and the same words must come in the same order.
  return alignedInOrder(c, s);
}

// Only a short, single question may be answered from one stored answer. A long message, or two
// questions at once, goes to the model — a canned answer would look wrong.
const FAQ_MAX_CHARS = 220;
const FAQ_MAX_WORDS = 32;
function faqEligible(text) {
  const t = String(text || '').trim();
  if (!t || t.length > FAQ_MAX_CHARS) return false;
  if (t.split(/\s+/).length > FAQ_MAX_WORDS) return false;
  if ((t.match(/\?/g) || []).length > 1) return false;
  return true;
}

// ---- extraction ----------------------------------------------------------------------------------
function stripHtml(html) {
  return String(html)
    .replace(/<script[\s\S]*?<\/script>/gi, ' ')
    .replace(/<style[\s\S]*?<\/style>/gi, ' ')
    .replace(/<noscript[\s\S]*?<\/noscript>/gi, ' ')
    .replace(/<(br|p|div|li|h[1-6]|tr|section|article)[^>]*>/gi, '\n')
    .replace(/<[^>]+>/g, ' ')
    .replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'")
    .replace(/[ \t]+/g, ' ')
    .replace(/\n\s*\n+/g, '\n\n')
    .trim();
}

// Inflate word/document.xml with a hard cap — a 10 MB .docx can hold a multi-GB deflate bomb.
const MAX_DOCX_XML_BYTES = 24 * 1024 * 1024;
function readZipEntryCapped(entry, cap) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let total = 0;
    const stream = entry.nodeStream();
    stream.on('data', (d) => {
      total += d.length;
      if (total > cap) { stream.destroy(Object.assign(new Error('file_too_large'), { code: 'file_too_large' })); return; }
      chunks.push(d);
    });
    stream.on('error', reject);
    stream.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
  });
}

async function extractDocx(buffer) {
  let zip;
  try { zip = await JSZip.loadAsync(buffer); } catch (e) { throw Object.assign(new Error('file_unreadable'), { code: 'file_unreadable', cause: e }); }
  const entry = zip.file('word/document.xml');
  if (!entry) throw Object.assign(new Error('docx_no_document_xml'), { code: 'file_unreadable' });
  const declared = entry._data && Number(entry._data.uncompressedSize);
  if (Number.isFinite(declared) && declared > MAX_DOCX_XML_BYTES) throw Object.assign(new Error('file_too_large'), { code: 'file_too_large' });
  const xml = await readZipEntryCapped(entry, MAX_DOCX_XML_BYTES);
  if (!xml) throw Object.assign(new Error('docx_no_document_xml'), { code: 'file_unreadable' });
  return xml
    .replace(/<w:tab\/>/g, '\t')
    .replace(/<\/w:p>/g, '\n')
    .replace(/<[^>]+>/g, '')
    .replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"')
    .replace(/\n\s*\n+/g, '\n\n')
    .trim();
}

let pdfParser = null;
function loadPdfParser() {
  if (pdfParser !== null) return pdfParser;
  try {
    // eslint-disable-next-line global-require, import/no-unresolved
    const mod = require('pdf-parse');
    pdfParser = mod;
  } catch {
    pdfParser = false;
  }
  return pdfParser;
}

async function extractPdf(buffer) {
  const mod = loadPdfParser();
  if (!mod) throw Object.assign(new Error('pdf_support_unavailable'), { code: 'pdf_support_unavailable' });
  try {
    if (typeof mod.PDFParse === 'function') {
      const parser = new mod.PDFParse({ data: buffer });
      try {
        const out = await parser.getText();
        // pdf-parse v2 inserts '-- 1 of 3 --' page separators; they are noise for retrieval.
        return String(out && out.text ? out.text : '').replace(/^[ \t]*-- \d+ of \d+ --[ \t]*$/gm, '').slice(0, MAX_TEXT_CHARS * 2).trim();
      } finally {
        if (typeof parser.destroy === 'function') await parser.destroy().catch(() => {});
      }
    }
    const fn = typeof mod === 'function' ? mod : mod.default;
    const out = await fn(buffer);
    return String(out && out.text ? out.text : '').slice(0, MAX_TEXT_CHARS * 2).trim();
  } catch (e) {
    if (e && e.code === 'pdf_support_unavailable') throw e;
    // Encrypted / corrupt PDF → a stable, admin-readable code (never a 500).
    throw Object.assign(new Error('file_unreadable'), { code: 'file_unreadable', cause: e });
  }
}

async function extractText({ buffer, mimeType, fileName }) {
  const type = String(mimeType || '').split(';')[0].trim().toLowerCase();
  const ext = String(fileName || '').split('.').pop().toLowerCase();
  if (type === PDF || ext === 'pdf') return extractPdf(buffer);
  if (type === DOCX || ext === 'docx') return extractDocx(buffer);
  if (type === 'text/html' || ext === 'html' || ext === 'htm') return stripHtml(buffer.toString('utf8'));
  const encoding = chardet.detect(buffer) || 'utf-8';
  return decodeBytes(buffer, encoding).trim();
}

// ---- chunking ------------------------------------------------------------------------------------
// Split an over-long piece into fixed windows (character-based, with overlap) — the last resort for
// text without blank lines or sentence punctuation (CSV rows, price tables, minified pages).
function windows(str, size, overlap) {
  const out = [];
  if (str.length <= size) return [str];
  let at = 0;
  while (at < str.length) {
    let end = Math.min(str.length, at + size);
    if (end < str.length) {
      // prefer a newline / space boundary inside the last 20 % of the window
      const slice = str.slice(at, end);
      const nl = slice.lastIndexOf('\n');
      const sp = slice.lastIndexOf(' ');
      const cut = Math.max(nl, sp);
      if (cut > size * 0.8) end = at + cut;
    }
    out.push(str.slice(at, end).trim());
    if (end >= str.length) break;
    at = Math.max(end - overlap, at + 1);
  }
  return out.filter(Boolean);
}

function chunkText(text, { target = CHUNK_TARGET, overlap = CHUNK_OVERLAP } = {}) {
  const clean = String(text || '').replace(/\r\n/g, '\n').replace(/[ \t]+\n/g, '\n').trim();
  if (!clean) return [];
  const paragraphs = clean.split(/\n{2,}/).map((p) => p.trim()).filter(Boolean);
  const headLike = paragraphs.map((p) => p.length <= 80 && !/[.!?]$/.test(p) && (/^#+\s/.test(p) || /^[A-Z0-9][^\n]{0,78}$/.test(p)));
  const chunks = [];
  let buf = '';
  let heading = null;
  const flush = () => {
    if (buf.trim()) chunks.push({ heading, content: buf.trim() });
    buf = '';
  };
  const hardCap = Math.floor(target * 1.5);
  for (let i = 0; i < paragraphs.length; i += 1) {
    const p = paragraphs[i];
    // A short line is a heading only when body text follows it; a run of short lines (price list,
    // menu, contact sheet) is content, never a set of headings that swallow each other.
    const isHeading = headLike[i] && i + 1 < paragraphs.length && !headLike[i + 1];
    if (isHeading) {
      flush();
      heading = p.replace(/^#+\s*/, '');
      continue;
    }
    if (p.length > hardCap) {
      // Long paragraph → lines, then sentences, then fixed windows; always flushed under the cap.
      flush();
      const units = p.split(/\n+/).flatMap((line) => line.split(/(?<=[.!?।])\s+/)).flatMap((u) => windows(u, target, overlap));
      for (const s of units) {
        if ((buf + ' ' + s).length > target && buf) flush();
        buf = buf ? `${buf} ${s}` : s;
      }
      flush();
      continue;
    }
    if ((buf + '\n\n' + p).length > target && buf) flush();
    buf = buf ? `${buf}\n\n${p}` : p;
  }
  flush();
  return chunks.map((c, i) => ({ ...c, index: i, tokenEstimate: Math.ceil((c.content.length + (c.heading || '').length) / 4) }));
}

// ---- embeddings ----------------------------------------------------------------------------------
// The tenant's embedding provider = the first ENABLED agent whose provider offers embeddings (and has
// a key or a custom endpoint). Groq / xAI / Anthropic tenants simply use full-text retrieval.
async function embeddingProvider(tenantId) {
  const agents = await aiAgents.loadAgents(tenantId);
  // ENABLED only. The old fallback spent on a switched-off agent's key and billed it to that
  // agent's budget, so a tenant who paused an agent kept paying on it — and the replying agent's ₹
  // cap never saw the spend. Without one, retrieval degrades to full-text; nothing breaks.
  const candidate = agents.find((a) => a.enabled && llm.supportsEmbeddings(a.provider) && (a.api_key_set || a.provider === 'ollama' || a.provider === 'openai_compatible'));
  if (!candidate) return null;
  const secrets = await aiAgents.agentSecrets(tenantId, candidate.id);
  return { agent: candidate, cfg: aiAgents.llmConfigFor(candidate, secrets) };
}

async function embedTexts(provider, texts) {
  const out = [];
  let model = null;
  let tokens = 0;
  for (let i = 0; i < texts.length; i += EMBED_BATCH) {
    // eslint-disable-next-line no-await-in-loop
    const r = await llm.embed(provider.cfg, texts.slice(i, i + EMBED_BATCH));
    out.push(...r.vectors);
    model = `${provider.cfg.provider}:${r.model}`;
    tokens += Number((r.usage && r.usage.input) || 0);
  }
  return { vectors: out, model, tokens };
}

const vectorLiteral = (v) => `[${v.map((x) => Number(x).toFixed(7)).join(',')}]`;

// One paid embedding per inbound message: the FAQ matcher and the retriever ask for the same vector
// moments apart, and every call is written to the ledger (a "free" FAQ answer must never hide spend).
const QUERY_VECTOR_TTL_MS = 60_000;
const queryVectors = new Map();

async function embedQuery(db, { tenantId, provider, text, usage = null }) {
  // Both callers must land on the SAME key — the matcher gets the raw message, the retriever a
  // trimmed copy, and paying twice for one message would eat the saving.
  const query = String(text || '').trim().slice(0, 1000);
  const key = `${tenantId}|${provider.cfg.provider}|${provider.cfg.model || ''}|${query}`;
  const hit = queryVectors.get(key);
  if (hit && Date.now() - hit.at < QUERY_VECTOR_TTL_MS) return hit.value;
  const r = await llm.embed(provider.cfg, [query]);
  const value = { vector: r.vectors[0], model: `${provider.cfg.provider}:${r.model}` };
  queryVectors.set(key, { at: Date.now(), value });
  if (queryVectors.size > 500) {
    for (const k of queryVectors.keys()) {
      queryVectors.delete(k);
      if (queryVectors.size <= 400) break;
    }
  }
  aiAgents.recordUsage(db, {
    tenantId, agentId: provider.agent.id, feature: 'embedding',
    provider: provider.cfg.provider, model: r.model,
    usage: { input: Number((r.usage && r.usage.input) || 0), output: 0 },
    ...(usage || {}),
  }).catch(() => {});
  return value;
}

// ---- ingest --------------------------------------------------------------------------------------
// `faqEntries` (source_type 'faq'): one chunk per Q&A pair, embedded on the QUESTION so a customer
// message matches the question, not the answer prose. Everything else is chunked as text.
function faqChunks(entries) {
  return entries.map((e, i) => {
    const question = String(e.question || '').trim();
    const answer = String(e.answer || '').trim();
    const content = `Q: ${question}\nA: ${answer}`;
    return {
      index: i,
      heading: question.slice(0, 200),
      content,
      tokenEstimate: Math.ceil(content.length / 4),
      kind: 'faq',
      question,
      questionNorm: normalizeQuestion(question),
      answer,
      embedText: question,
    };
  }).filter((c) => c.question && c.answer);
}

async function ingestDocument(db, { tenantId, docId, text, faqEntries = null, userId }) {
  const body = String(text || '').slice(0, MAX_TEXT_CHARS);
  const chunks = Array.isArray(faqEntries) && faqEntries.length ? faqChunks(faqEntries) : chunkText(body);
  await db.query('DELETE FROM anvatrix.ai_knowledge_chunks WHERE tenant_id = $1 AND doc_id = $2', [tenantId, docId]);
  let embeddingModel = null;
  let vectors = null;
  let provider = null;
  if (chunks.length) {
    try {
      provider = await embeddingProvider(tenantId);
      if (provider) {
        const r = await embedTexts(provider, chunks.map((c) => c.embedText || (c.heading ? `${c.heading}\n${c.content}` : c.content)));
        vectors = r.vectors;
        embeddingModel = r.model;
        await aiAgents.recordUsage(db, { tenantId, agentId: provider.agent.id, userId, feature: 'embedding', provider: provider.cfg.provider, model: r.model.split(':').slice(1).join(':'), usage: { input: r.tokens, output: 0 } });
      }
    } catch (e) {
      logger.warn({ err: e.message, tenantId, docId }, '[ai-knowledge] embeddings skipped — full-text retrieval only');
      vectors = null;
      embeddingModel = null;
    }
  }
  const { rows: doc } = await db.query('SELECT agent_id FROM anvatrix.ai_knowledge_docs WHERE tenant_id = $1 AND id = $2', [tenantId, docId]);
  const agentId = doc[0] ? doc[0].agent_id : null;
  const vschema = vectors ? await vectorSchema(db) : null;
  if (vectors && !vschema) { vectors = null; embeddingModel = null; }
  const faqReady = await faqColumnsReady(db);
  for (const c of chunks) {
    const vec = vectors && vectors[c.index] ? vectorLiteral(vectors[c.index]) : null;
    const cols = ['tenant_id', 'doc_id', 'agent_id', 'chunk_index', 'heading', 'content', 'token_estimate'];
    const params = [tenantId, docId, agentId, c.index, c.heading, c.content, c.tokenEstimate];
    const values = params.map((_, i) => `$${i + 1}`);
    if (vschema) {
      params.push(vec); values.push(`$${params.length}::${qi(vschema)}.vector`);
      params.push(vec ? embeddingModel : null); values.push(`$${params.length}`);
      cols.push('embedding', 'embedding_model');
    }
    if (faqReady) {
      cols.push('kind', 'question', 'question_norm', 'answer');
      for (const v of [c.kind || 'text', c.question || null, c.questionNorm || null, c.answer || null]) {
        params.push(v); values.push(`$${params.length}`);
      }
    }
    // eslint-disable-next-line no-await-in-loop
    await db.query(
      `INSERT INTO anvatrix.ai_knowledge_chunks (${cols.join(', ')}) VALUES (${values.join(', ')})`,
      params,
    );
  }
  await db.query(
    `UPDATE anvatrix.ai_knowledge_docs SET char_count = $3, chunk_count = $4, embedding_model = $5, content_hash = $6, status = 'ready', last_error = NULL, updated_at = now()
      WHERE tenant_id = $1 AND id = $2`,
    [tenantId, docId, body.length, chunks.length, embeddingModel, crypto.createHash('sha256').update(body).digest('hex')],
  );
  return { chunks: chunks.length, embedded: !!embeddingModel, embeddingModel };
}

async function fetchUrlText(url) {
  // Audit 26-Aug-2026 (P0-6). assertPublicHttpsUrl screens the host, but `fetch` then resolved the
  // name a SECOND time at connect - a TTL-0 rebind could swap a private address into that gap and
  // this bot would read an internal service. pinnedRequest hands the socket a re-screened address
  // (the same safeLookup the webhook dispatcher uses) while TLS keeps the original hostname, and it
  // never follows redirects.
  await assertPublicHttpsUrl(url);
  let res;
  try {
    res = await pinnedRequest(url, {
      method: 'GET',
      headers: { 'user-agent': 'AnvatrixCRM-KnowledgeBot/1.0', accept: 'text/html,text/plain,text/markdown;q=0.9,*/*;q=0.5' },
      timeoutMs: 15000,
      maxBytes: MAX_URL_BYTES,
    });
  } catch (e) {
    const code = e && e.code;
    if (code === 'response_too_large') throw Object.assign(new Error('url_too_large'), { code: 'url_too_large' });
    if (code === 'timeout' || code === 'ETIMEDOUT') throw Object.assign(new Error('url_timeout'), { code: 'url_timeout' });
    throw Object.assign(new Error('url_unreachable'), { code: 'url_unreachable' });
  }
  // A 3xx is never followed (see above), so it stays an explicit refusal rather than a silent hop.
  if (res.status >= 300 && res.status < 400) throw Object.assign(new Error('url_redirects'), { code: 'url_redirects' });
  if (res.status < 200 || res.status >= 300) throw Object.assign(new Error(`url_http_${res.status}`), { code: 'url_http_error', status: res.status });
  // RAW bytes: a URL may serve a PDF or DOCX, and a utf8 round-trip would corrupt it before
  // extractText ever sees it.
  const buffer = res.body;
  if (buffer.length > MAX_URL_BYTES) throw Object.assign(new Error('url_too_large'), { code: 'url_too_large' });
  const type = String(res.headers['content-type'] || 'text/html');
  const text = await extractText({ buffer, mimeType: type, fileName: '' });
  if (!text.trim()) throw Object.assign(new Error('url_no_text'), { code: 'url_no_text' });
  return { text, mimeType: type.split(';')[0].trim(), bytes: buffer.length };
}

async function fetchFileText(r2Key, mimeType, fileName) {
  const head = await r2.headObject(r2Key);
  if (head.size != null && head.size > MAX_FILE_BYTES) throw Object.assign(new Error('file_too_large'), { code: 'file_too_large' });
  const buffer = await r2.getObjectBytes(r2Key);
  if (buffer.length > MAX_FILE_BYTES) throw Object.assign(new Error('file_too_large'), { code: 'file_too_large' });
  const text = await extractText({ buffer, mimeType: mimeType || head.contentType, fileName });
  if (!text.trim()) throw Object.assign(new Error('file_no_text'), { code: 'file_no_text' });
  return { text, bytes: buffer.length };
}

// ---- retrieval -----------------------------------------------------------------------------------
// Filler words (English + Hinglish) that carry no retrieval signal; everything else (>= 3 chars) is a keyword.
const STOPWORDS = new Set(('a an the and or but if then is are was were be been am do does did have has had what which who whom whose when where why how this that these those it its i me my we our you your they them their he she his her to of in on at for from by with about as into than too very can could would should will shall may might must not no yes please tell say says said give get know want need like also just only some any all much many more most such there here '
  + 'hai hain tha thi ho hoga hogi kya kyu kyon kaise kab kaha kaun mera meri mere tera teri tere apna apni apne aap mujhe muje humko hume koi kuch bhi toh bata batao karo kar ka ki ke ko se mein par pe aur ya yeh ye woh wo '
  + 'hi hii hello helo hey hlo namaste namaskar please plz pls kindly thanks thanx thankyou sir madam maam bhai bhaiya ji dear boss ok okay').split(/\s+/));
function queryWords(q) {
  const out = [];
  for (const raw of String(q || '').toLowerCase().split(/[^\p{L}\p{N}]+/u)) {
    const w = raw.replace(/['\\:&|!()<>*]/g, '');
    if (w.length < 3 || STOPWORDS.has(w) || out.includes(w)) continue;
    out.push(w);
    if (out.length >= 8) break;
  }
  return out;
}

const MAX_CHUNK_INJECT_CHARS = 1600;
const MAX_KNOWLEDGE_CHARS = 6000;

// Cap what reaches the system prompt: per chunk and in total (a 100k-token paste must never blow the
// provider's context window and dead-letter the job).
function capResults(list, limit) {
  const out = [];
  let total = 0;
  for (const r of list) {
    if (out.length >= limit) break;
    const text = String(r.text || '').slice(0, MAX_CHUNK_INJECT_CHARS);
    if (!text.trim()) continue;
    if (total + text.length > MAX_KNOWLEDGE_CHARS && out.length) break;
    total += text.length;
    out.push({ ...r, text });
  }
  return out;
}

// ---- document scope (audit 26-Aug-2026, P0-5) ---------------------------------------------------
// Sharing used to be INFERRED from a nullable FK: agent_id NULL meant "shared with every agent".
// ai_knowledge_docs.agent_id is ON DELETE SET NULL, so deleting an agent published its private
// documents to every other agent in the tenant. `scope` states the intent instead, and an orphaned
// scoped document (scope='agent' with agent_id NULL after the FK fired) matches no agent at all.
// Positive-only probe, like tablesReady/faqColumnsReady: a server that pulled the code before
// migrate:all ran keeps the previous predicate rather than throwing on a missing column.
let _scopeCol = false;
async function scopeColumnReady(db) {
  if (_scopeCol === true && !config.isTest) return true;
  try {
    const { rows } = await db.query(
      `SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'anvatrix' AND table_name = 'ai_knowledge_docs' AND column_name = 'scope' LIMIT 1`,
    );
    _scopeCol = rows.length > 0;
  } catch { _scopeCol = false; }
  return _scopeCol;
}

/** Retrieval predicate over the DOCUMENT: $1 = tenant, $2 = agent. */
function docScopeSql(scoped) {
  return scoped
    ? "(d.scope = 'shared' OR (d.scope = 'agent' AND d.agent_id = $2))"
    : '(d.agent_id IS NULL OR d.agent_id = $2)';
}

async function retrieve(db, { tenantId, agentId = null, query, limit = 5, usage = null }) {
  const q = String(query || '').trim().slice(0, 1000);
  if (!q || !(await tablesReady(db))) return [];
  // Scope through the DOCUMENT (the chunk's copy can go stale when an agent is deleted).
  const scope = `c.tenant_id = $1 AND d.tenant_id = $1 AND ${docScopeSql(await scopeColumnReady(db))}`;
  const join = 'anvatrix.ai_knowledge_chunks c JOIN anvatrix.ai_knowledge_docs d ON d.id = c.doc_id AND d.tenant_id = c.tenant_id';
  const cols = faqSelect(await faqColumnsReady(db));
  const seen = new Set();
  const results = [];
  const TITLE_ONLY = 0.001; // a document's opening chunk offered because its TITLE matched
  let contentHits = 0;      // genuine passage matches (vector / full-text / loose)
  // Hits carry the DOCUMENT title (what the admin uploaded — "Deduction policy.pdf") plus the
  // chunk heading; the prompt label and the "From:" chip are built from these, never from a
  // section heading alone.
  const push = (x, score) => {
    const key = x.content;
    if (seen.has(key)) return;
    seen.add(key);
    results.push({
      docId: x.doc_id, title: x.title, heading: x.heading || null, text: x.content, score,
      kind: x.kind || 'text', question: x.question || null, answer: x.answer || null,
    });
    if (score > TITLE_ONLY) contentHits += 1;
  };
  // Natural questions → OR of the meaningful words ("what is the deduction for late coming" →
  // deduction | late | coming). plainto_tsquery ANDs every word and the 'simple' config neither
  // stems nor drops stopwords, so a real question would match nothing; ts_rank_cd still ranks the
  // passage that carries MORE of the words higher.
  const keywords = queryWords(q);
  const orQuery = keywords.length ? keywords.join(' | ') : null;
  // 1) vector search — only when this provider's embedded chunks exist (no wasted paid embed call).
  try {
    const vschema = await vectorSchema(db);
    const provider = vschema ? await embeddingProvider(tenantId) : null;
    if (provider) {
      const { rows: models } = await db.query(
        `SELECT c.embedding_model FROM ${join} WHERE ${scope} AND c.embedding IS NOT NULL AND c.embedding_model LIKE $3 GROUP BY 1 ORDER BY COUNT(*) DESC LIMIT 1`,
        [tenantId, agentId, `${provider.cfg.provider}:%`],
      );
      if (models.length) {
        const { vector, model } = await embedQuery(db, { tenantId, provider, text: q, usage });
        if (model === models[0].embedding_model && vector) {
          const vec = `$3::${qi(vschema)}.vector`;
          const { rows } = await db.query(
            `SELECT c.doc_id, c.heading, c.content, d.title, ${cols} 1 - (c.embedding OPERATOR(${qi(vschema)}.<=>) ${vec}) AS score
               FROM ${join}
              WHERE ${scope} AND c.embedding_model = $4
              ORDER BY c.embedding OPERATOR(${qi(vschema)}.<=>) ${vec}
              LIMIT $5`,
            [tenantId, agentId, vectorLiteral(vector), model, limit],
          );
          for (const x of rows) if (Number(x.score) > 0.25) push(x, Number(x.score));
        }
      }
    }
  } catch (e) {
    logger.warn({ err: e.message, tenantId }, '[ai-knowledge] vector retrieval failed — falling back to full-text');
  }
  // 2) full-text (simple config handles Hinglish / Hindi tokens) — unioned with the vector hits so
  //    chunks embedded under an earlier provider are still found. A document whose TITLE matches
  //    gets a boost on its content hits; its opening chunk is offered at a tiny score when nothing
  //    else matched — title-only rows can never outrank a genuine passage.
  if (orQuery && results.length < limit) {
    const { rows } = await db.query(
      `SELECT c.doc_id, c.heading, c.content, d.title, ${cols}
              CASE WHEN c.tsv @@ q
                   THEN ts_rank_cd(c.tsv, q) * (1 + CASE WHEN to_tsvector('simple', d.title) @@ q THEN 1.0 ELSE 0 END)
                   ELSE ${TITLE_ONLY} END AS score
         FROM ${join}, to_tsquery('simple', $3) q
        WHERE ${scope} AND (c.tsv @@ q OR (c.chunk_index = 0 AND to_tsvector('simple', d.title) @@ q))
        ORDER BY score DESC, c.chunk_index ASC LIMIT $4`,
      [tenantId, agentId, orQuery, limit],
    );
    for (const x of rows) push(x, Number(x.score));
  }
  // 3) loose ILIKE fallback — whenever no PASSAGE matched ('simple' has no stemming, so "refund"
  //    must still find "refunds"); title-only rows never count as a match.
  if (!contentHits && keywords.length) {
    const words = keywords.slice(0, 6);
    const { rows: loose } = await db.query(
      `SELECT c.doc_id, c.heading, c.content, d.title, ${cols} 0 AS score
         FROM ${join}
        WHERE ${scope} AND (${words.map((_, i) => `c.content ILIKE $${i + 3}`).join(' OR ')})
        ORDER BY c.created_at DESC LIMIT $${words.length + 3}`,
      [tenantId, agentId, ...words.map((w) => `%${w}%`), limit],
    );
    for (const x of loose) push(x, 0.002);
  }
  // Passage matches first, title-only openers last; stable for equal scores.
  results.sort((a, b) => b.score - a.score);
  return capResults(results, limit);
}

// ---- FAQ direct answer (no model call, ₹0) -------------------------------------------------------
// Returns { answer, question, title, docId, score, method } when ONE stored FAQ clearly answers the
// customer's message, else null. "Clearly" = above the threshold AND meaningfully ahead of the
// runner-up (two FAQs that both half-match must go to the model, never a coin toss).
// An answer the channel would cut mid-sentence is worse than a model reply — fall through instead.
function fits(hit, maxAnswerChars) {
  if (!hit) return null;
  if (maxAnswerChars > 0 && hit.answer.length > maxAnswerChars) return null;
  return hit;
}

function faqDecision(rows, min, margin, method) {
  if (!rows.length) return null;
  const best = rows[0];
  const score = Number(best.score);
  if (!(score >= min)) return null;
  const second = rows[1];
  if (second && Number(second.score) > score - margin && String(second.answer || '') !== String(best.answer || '')) return null;
  return {
    docId: best.doc_id, title: best.title, question: best.question, answer: String(best.answer || '').trim(), score, method,
  };
}

async function directAnswer(db, {
  tenantId, agentId = null, question, allowEmbedding = true, maxAnswerChars = 0, usage = null,
  minSemantic = config.ai.faqSemanticMin, minFuzzy = config.ai.faqFuzzyMin,
}) {
  if (!faqEligible(question)) return null;
  if (!(await tablesReady(db)) || !(await faqColumnsReady(db))) return null;
  const norm = normalizeQuestion(question);
  if (norm.length < 3) return null;
  const join = 'anvatrix.ai_knowledge_chunks c JOIN anvatrix.ai_knowledge_docs d ON d.id = c.doc_id AND d.tenant_id = c.tenant_id';
  const scope = `c.tenant_id = $1 AND c.kind = 'faq' AND c.answer IS NOT NULL AND d.tenant_id = $1 AND ${docScopeSql(await scopeColumnReady(db))}`;

  // 1) exact — the same question asked again. Free: no embedding, no model.
  const exact = await db.query(
    `SELECT c.doc_id, c.question, c.answer, d.title, 1::float8 AS score
       FROM ${join} WHERE ${scope} AND c.question_norm = $3 LIMIT 2`,
    [tenantId, agentId, norm],
  );
  const exactHit = faqDecision(exact.rows, 1, 0.0001, 'exact');
  if (exactHit) return fits(exactHit, maxAnswerChars);

  // 2) fuzzy — typos and shorter phrasings of the same question (pg_trgm). Also free.
  const tschema = await trgmSchema(db);
  const keywords = queryWords(norm);
  if (tschema) {
    try {
      const sim = `${qi(tschema)}.similarity(c.question_norm, $3)`;
      const word = `${qi(tschema)}.word_similarity($3, c.question_norm)`;
      const { rows } = await db.query(
        `SELECT c.doc_id, c.question, c.answer, d.title, ${sim} AS sim, ${word} AS ws
           FROM ${join}
          WHERE ${scope} AND c.question_norm IS NOT NULL
            AND (c.question_norm OPERATOR(${qi(tschema)}.%) $3 OR $3 OPERATOR(${qi(tschema)}.<%) c.question_norm)
          ORDER BY GREATEST(${sim}, ${word}) DESC LIMIT 3`,
        [tenantId, agentId, norm],
      );
      // One keyword ("gold") word-matches any question containing it — such a message may only win
      // on whole-string similarity, never on the partial signal.
      const scored = rows
        .map((r) => ({ ...r, score: keywords.length >= 2 ? Math.max(Number(r.sim), Number(r.ws)) : Number(r.sim) }))
        .sort((a, b) => b.score - a.score);
      const safe = scored.filter((r) => sameQuestion(norm, normalizeQuestion(r.question)));
      const hit = faqDecision(safe, keywords.length >= 2 ? minFuzzy : 0.9, 0.05, 'fuzzy');
      if (hit) return fits(hit, maxAnswerChars);
    } catch (e) {
      logger.warn({ err: e.message, tenantId }, '[ai-knowledge] fuzzy FAQ match unavailable');
    }
  }

  // 3) semantic — a differently worded question with the same meaning (pgvector). Costs one tiny
  //    embedding call; skipped when the caller says the budget is exhausted.
  if (!allowEmbedding) return null;
  try {
    const vschema = await vectorSchema(db);
    const provider = vschema ? await embeddingProvider(tenantId) : null;
    if (!provider) return null;
    const { rows: models } = await db.query(
      `SELECT c.embedding_model FROM ${join}
        WHERE ${scope} AND c.embedding IS NOT NULL AND c.embedding_model LIKE $3
        GROUP BY 1 ORDER BY COUNT(*) DESC LIMIT 1`,
      [tenantId, agentId, `${provider.cfg.provider}:%`],
    );
    if (!models.length) return null;
    const { vector, model } = await embedQuery(db, { tenantId, provider, text: question, usage });
    if (model !== models[0].embedding_model || !vector) return null;
    const vec = `$3::${qi(vschema)}.vector`;
    const { rows } = await db.query(
      `SELECT c.doc_id, c.question, c.answer, d.title, 1 - (c.embedding OPERATOR(${qi(vschema)}.<=>) ${vec}) AS score
         FROM ${join}
        WHERE ${scope} AND c.embedding IS NOT NULL AND c.embedding_model = $4
        ORDER BY c.embedding OPERATOR(${qi(vschema)}.<=>) ${vec} LIMIT 2`,
      [tenantId, agentId, vectorLiteral(vector), model],
    );
    // Even a 0.95 cosine can be a NARROWER question ("… in Mumbai?"): the same-question guard decides.
    const safe = rows.filter((r) => sameQuestion(norm, normalizeQuestion(r.question)));
    return fits(faqDecision(safe, minSemantic, 0.03, 'semantic'), maxAnswerChars);
  } catch (e) {
    logger.warn({ err: e.message, tenantId }, '[ai-knowledge] semantic FAQ match failed');
    return null;
  }
}

module.exports = {
  tablesReady, vectorSchema, chunkText,
  faqColumnsReady, normalizeQuestion, faqEligible, directAnswer, sameQuestion, extractText, stripHtml, ingestDocument, fetchUrlText, fetchFileText, retrieve, embeddingProvider,
  ALLOWED_FILE_TYPES, MAX_FILE_BYTES, MAX_TEXT_CHARS, DOCX, PDF,
};
