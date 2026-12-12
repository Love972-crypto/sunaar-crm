// ============================================================================
// Anvatrix AI CRM — within-tenant row visibility scope  (§5.5/§6.3 · Day 9)
// ============================================================================
// RLS (db/rls.sql) pins every row to the caller's tenant. This middleware is the
// NEXT layer down: WHICH of that tenant's rows a given user may see, by role
// (apptask Day-9 T5). Must run after authRequired (it reads req.auth.role).
//
//   super_admin / admin             → 'all'    whole tenant
//   manager (with a branch)  → 'branch' rows in their branch
//   user                            → 'own'    only rows assigned to them
//
// Unknown/forged roles fall through to the most restrictive 'own' so a stray token
// can never over-read.
//
// Attaches req.scope with two clause builders. Each ADDS its bind value(s) to a live
// `params` array and returns a SQL fragment (or '' for full access) to AND into a
// WHERE — mirroring the dynamic query style already used in routes/customers.js:
//   • customerClause(params)        → filters a table exposing assigned_agent_id + branch_id
//   • taskClause(params, tenantId)  → filters tasks (branch resolves via the users table)

const FULL_ACCESS = new Set(['super_admin', 'admin']);

// The SAME role→scope decision applyScope() uses, but as a pure function callable from any
// create path (no middleware/req.scope needed). Create paths MUST default row ownership from
// this so a freshly-created row lands in a bucket its own creator can read — otherwise an
// 'own'-scope role (user, or a branchless manager) creates a row
// with assigned_agent_id=NULL that its own list filter (assigned_agent_id=self) then hides.
//   'all'    → super_admin / admin
//   'branch' → manager WITH a branch
//   'own'    → everyone else
function effectiveScopeKind(auth) {
  if (!auth) return 'own';
  if (FULL_ACCESS.has(auth.role)) return 'all';
  if (auth.role === 'manager' && auth.branchId) return 'branch';
  return 'own';
}

// Ownership a create path should stamp so the creator can see the new row under their own scope:
//   own    → assign to self (else their assigned_agent_id=self filter hides it)
//   branch → tag with their branch (else their branch_id=branch filter hides it)
//   all    → nothing forced (admins read every row anyway)
function defaultOwnership(auth) {
  const kind = effectiveScopeKind(auth);
  return {
    assignedAgentId: kind === 'own' ? (auth && auth.userId) || null : null,
    branchId: kind === 'all' ? null : (auth && auth.branchId) || null,
  };
}

function applyScope(req, res, next) {
  if (!req.auth) return res.status(401).json({ error: 'unauthenticated' });

  let kind;
  if (FULL_ACCESS.has(req.auth.role)) kind = 'all';
  else if (req.auth.role === 'manager' && req.auth.branchId) kind = 'branch';
  else kind = 'own';

  req.scope = {
    kind,
    userId: req.auth.userId,
    branchId: req.auth.branchId || null,

    // For customers — or any table exposing assigned_agent_id + branch_id columns.
    // The caller's query already carries `tenant_id = $1`, so we only add the
    // within-tenant predicate here.
    customerClause(params, { assignedCol = 'assigned_agent_id', branchCol = 'branch_id' } = {}) {
      if (this.kind === 'all') return '';
      if (this.kind === 'branch') {
        params.push(this.branchId);
        return `${branchCol} = $${params.length}`;
      }
      params.push(this.userId);
      return `${assignedCol} = $${params.length}`;
    },

    // For tasks: 'own' = my tasks; 'branch' = tasks whose assignee sits in my branch
    // (tasks carry no branch_id, so we resolve through the users table). Passing
    // tenantId keeps the subquery correct even on Day-1, when the app still connects
    // as the RLS-exempt owner and policies aren't filtering rows yet.
    taskClause(params, tenantId) {
      if (this.kind === 'all') return '';
      if (this.kind === 'branch') {
        params.push(tenantId);
        const t = params.length;
        params.push(this.branchId);
        const b = params.length;
        return `assigned_to_user_id IN (SELECT id FROM anvatrix.users WHERE tenant_id = $${t} AND branch_id = $${b})`;
      }
      params.push(this.userId);
      return `assigned_to_user_id = $${params.length}`;
    },
  };

  next();
}

module.exports = { applyScope, effectiveScopeKind, defaultOwnership };
