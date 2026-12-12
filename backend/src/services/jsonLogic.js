'use strict';

// ============================================================================
// Safe JSONLogic-subset evaluator (Day 123 · §7.11) — the sandboxed condition DSL for
// automation rules. Tenants store conditions in the JSONLogic SHAPE ({op: [args]}), e.g.
//   { "and": [ {"==": [{"var":"source"}, "whatsapp"]}, {">": [{"var":"score"}, 50]} ] }
// and this module decides match / no-match against an event's data context.
//
// WHY HAND-ROLLED (not the json-logic-js package): json-logic-js ships Turing-capable
// operators (reduce / filter / map / add_operation) that a size/depth cap does NOT neutralize
// — a small, shallow rule can still spin CPU or (via add_operation) inject behaviour into the
// SHARED cross-tenant dispatcher. A CLOSED SWITCH over an allowlisted operator set is strictly
// safer (the dangerous ops do not exist), needs no dependency/lockfile/network install, and has
// no version ambiguity. It is a PURE interpreter: NO eval, NO new Function, NO dynamic dispatch.
//
// TWO GUARANTEES the dispatcher relies on:
//   1. validate() rejects oversized / too-deep / too-many-node / unknown-operator rules at
//      WRITE time (CRUD 422) AND is re-checked at eval time — a DB-seeded/backfilled rule can
//      never reach evaluation with a non-allowlisted op.
//   2. evaluate() is TOTAL — it NEVER throws. Any malformed node, type error, or missing var
//      yields a clean `false` (no-match), so a bad rule can never crash processOne()'s claim
//      loop or get an event sidelined to 'error' via bumpAttempt.

// The ONLY operators a tenant rule may use. Comparison + boolean + membership + var/missing.
// Deliberately excludes every iterating/defining op (reduce, filter, map, all, some, none,
// add_operation, method, ...) — they are not in the switch, so they hard-fail validation.
const SAFE_OPS = new Set([
  'var', 'missing',
  '==', '===', '!=', '!==', '>', '>=', '<', '<=',
  'and', 'or', '!', '!!',
  'in',
]);

const DEFAULTS = Object.freeze({ maxBytes: 8000, maxDepth: 12, maxNodes: 200 });

function isOpNode(node) {
  return node !== null && typeof node === 'object' && !Array.isArray(node);
}

// Recursively validate a rule tree: byte size, depth, node count, allowlisted ops, well-formed
// var. Returns { ok: true } or { ok: false, error }. NEVER throws (callers get a clean 422 reason).
function validate(rule, opts = {}) {
  const { maxBytes, maxDepth, maxNodes } = { ...DEFAULTS, ...opts };
  let serialized;
  try {
    serialized = JSON.stringify(rule);
  } catch {
    return { ok: false, error: 'conditions_not_serializable' };
  }
  if (serialized === undefined) return { ok: false, error: 'conditions_required' };
  if (serialized.length > maxBytes) return { ok: false, error: `conditions_too_large_max_${maxBytes}b` };

  let nodes = 0;
  const walk = (node, depth) => {
    if (depth > maxDepth) return `conditions_too_deep_max_${maxDepth}`;
    nodes += 1;
    if (nodes > maxNodes) return `conditions_too_many_nodes_max_${maxNodes}`;
    if (node === null || typeof node !== 'object') return null; // literal
    if (Array.isArray(node)) {
      for (const el of node) { const e = walk(el, depth + 1); if (e) return e; }
      return null;
    }
    const keys = Object.keys(node);
    if (keys.length !== 1) return 'conditions_bad_node_shape'; // a JSONLogic op node has exactly one key
    const op = keys[0];
    if (!SAFE_OPS.has(op)) return `conditions_operator_not_allowed_${op}`;
    if (op === 'var' || op === 'missing') {
      // var arg is a string path (or [path, default] / array of paths) — never an op tree to recurse.
      return null;
    }
    return walk(node[op], depth + 1);
  };
  const err = walk(rule, 0);
  return err ? { ok: false, error: err } : { ok: true };
}

// ── pure evaluation ──────────────────────────────────────────────────────────
function truthy(v) {
  if (Array.isArray(v)) return v.length > 0;
  return !!v;
}

function getVar(data, path) {
  if (path === '' || path === null || path === undefined) return data; // JSONLogic: empty path = whole context
  const parts = String(path).split('.');
  let cur = data;
  for (const p of parts) {
    if (cur === null || cur === undefined || typeof cur !== 'object') return null;
    // Own-properties only — never walk into __proto__/constructor/prototype (returns JS internals, not
    // tenant data; read-only so it can't pollute, but it can cause confusing matches). Defense-in-depth.
    if (!Object.prototype.hasOwnProperty.call(cur, p)) return null;
    cur = cur[p];
  }
  return cur === undefined ? null : cur;
}

function toNum(v) {
  if (v === null || v === undefined || v === '') return NaN;
  const n = Number(v);
  return Number.isNaN(n) ? NaN : n;
}

// eslint-disable-next-line eqeqeq
function looseEq(a, b) { return a == b; }

function apply(node, data, depth) {
  if (depth > DEFAULTS.maxDepth) throw new Error('depth');
  if (node === null || typeof node !== 'object') return node; // literal
  if (Array.isArray(node)) return node.map((n) => apply(n, data, depth + 1));

  const keys = Object.keys(node);
  if (keys.length !== 1) throw new Error('bad node');
  const op = keys[0];
  if (!SAFE_OPS.has(op)) throw new Error('op');
  const raw = node[op];
  const args = Array.isArray(raw) ? raw : [raw];

  switch (op) {
    case 'var': {
      const path = Array.isArray(raw) ? raw[0] : raw;
      const val = getVar(data, path);
      if ((val === null || val === undefined) && Array.isArray(raw) && raw.length > 1) {
        return apply(raw[1], data, depth + 1); // default
      }
      return val;
    }
    case 'missing': {
      // returns the subset of requested keys that are absent/null in data
      const paths = Array.isArray(raw) ? raw : [raw];
      return paths.filter((p) => {
        const v = getVar(data, p);
        return v === null || v === undefined || v === '';
      });
    }
    case 'and': return args.every((a) => truthy(apply(a, data, depth + 1)));
    case 'or': return args.some((a) => truthy(apply(a, data, depth + 1)));
    case '!': return !truthy(apply(args[0], data, depth + 1));
    case '!!': return truthy(apply(args[0], data, depth + 1));
    case '==': return looseEq(apply(args[0], data, depth + 1), apply(args[1], data, depth + 1));
    case '!=': return !looseEq(apply(args[0], data, depth + 1), apply(args[1], data, depth + 1));
    case '===': return apply(args[0], data, depth + 1) === apply(args[1], data, depth + 1);
    case '!==': return apply(args[0], data, depth + 1) !== apply(args[1], data, depth + 1);
    case '>': return toNum(apply(args[0], data, depth + 1)) > toNum(apply(args[1], data, depth + 1));
    case '>=': return toNum(apply(args[0], data, depth + 1)) >= toNum(apply(args[1], data, depth + 1));
    case '<': return toNum(apply(args[0], data, depth + 1)) < toNum(apply(args[1], data, depth + 1));
    case '<=': return toNum(apply(args[0], data, depth + 1)) <= toNum(apply(args[1], data, depth + 1));
    case 'in': {
      const needle = apply(args[0], data, depth + 1);
      const hay = apply(args[1], data, depth + 1);
      if (Array.isArray(hay)) return hay.includes(needle);
      if (typeof hay === 'string') return needle != null && hay.includes(String(needle));
      return false;
    }
    default: throw new Error('unreachable');
  }
}

// Evaluate `rule` against `data`. TOTAL: any error (bad op, type, depth, malformed) → false.
// An empty/undefined rule matches EVERYTHING (a trigger with no conditions fires on every event).
function evaluate(rule, data) {
  if (rule === null || rule === undefined) return true;
  if (typeof rule === 'object' && !Array.isArray(rule) && Object.keys(rule).length === 0) return true;
  try {
    return truthy(apply(rule, data || {}, 0));
  } catch {
    return false;
  }
}

module.exports = { SAFE_OPS, DEFAULTS, validate, evaluate };
