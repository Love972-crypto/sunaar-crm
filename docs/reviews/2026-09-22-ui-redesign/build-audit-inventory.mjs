// Read-only source inventory; writes reports beside this script only.
// Discovery counts are not proof of behavioral/runtime coverage.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import {execFileSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';

const out = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(out, '../../..');
const read = p => fs.readFileSync(path.join(root, p), 'utf8');
const list = p => execFileSync('rg', ['--files', p], {cwd:root, encoding:'utf8'}).trim().split(/\r?\n/).filter(Boolean).map(p=>p.replaceAll('\\','/'));
const hash = text => crypto.createHash('sha256').update(text).digest('hex');
const lineAt = (s,i) => s.slice(0,i).split('\n').length;
const ledger = JSON.parse(read('docs/programme/route-ledger.json'));
const ia = JSON.parse(read('tools/ia-model.json'));
const dart = list('app/lib').filter(p=>p.endsWith('.dart'));
const backend = list('backend/src').filter(p=>p.endsWith('.js'));
const classes = new Map();
const imports = new Map();
const overlayCandidates=[];
const sourceDigests={};
const canReach = value => value === 'YES' || (typeof value === 'string' && value.includes('only'));
for (const p of dart) {
  const s=read(p); sourceDigests[p]=hash(s);
  for (const m of s.matchAll(/\bclass\s+(\w+)\s+extends\s+(?:StatefulWidget|StatelessWidget|ConsumerWidget)\b/g)) {
    const found=classes.get(m[1])??[]; found.push({path:p,line:lineAt(s,m.index)});classes.set(m[1],found);
  }
  const deps=[];
  for (const m of s.matchAll(/(?:import|export)\s+['"]([^'"]+)['"]/g)) {
    let dep=m[1];
    if(dep.startsWith('package:anvatrix_crm/'))dep='app/lib/'+dep.slice('package:anvatrix_crm/'.length);
    else if(!dep.includes(':'))dep=path.posix.normalize(path.posix.join(path.posix.dirname(p),dep));
    else continue;
    if(fs.existsSync(path.join(root,dep)))deps.push(dep);
  }
  imports.set(p,deps);
  for(const m of s.matchAll(/\b(showDialog|showModalBottomSheet|showDatePicker|showDateRangePicker|showTimePicker|showAnvDialog|showAnvSideSheet|showAppSideSheet|OverlayEntry|PopupMenuButton|MenuAnchor)\s*(?:<[^;()]*>)?\s*\(/g)) {
    overlayCandidates.push({path:p,line:lineAt(s,m.index),kind:m[1]});
  }
}
function closure(seeds){const seen=new Set();const q=[...seeds];while(q.length){const p=q.pop();if(seen.has(p))continue;seen.add(p);q.push(...(imports.get(p)??[]));}return [...seen].sort();}
const capFor=new Map();
for(const c of ia.capabilities)for(const p of c.routes){if(capFor.has(p))throw new Error('Duplicate IA path '+p);capFor.set(p,c.id);}
const routes=ledger.rows.map(r=>({...r,capabilityId:capFor.get(r.path)??null,pageSources:r.pages.flatMap(p=>classes.get(p)??[])}));
const pages=[...new Set(routes.flatMap(r=>r.pages))].sort();
const capabilities=ia.capabilities.map(c=>{
  const rows=routes.filter(r=>r.capabilityId===c.id);
  const pageSources=rows.flatMap(r=>r.pageSources).filter((p,i,a)=>a.findIndex(x=>x.path===p.path)===i);
  const deps=closure(pageSources.map(p=>p.path));
  return {...c,pageWidgets:[...new Set(rows.flatMap(r=>r.pages))],pageSources,reachablePersonas:ledger.personas.filter(p=>rows.some(r=>canReach(r.access[p.id]))).map(p=>p.id),importClosureCount:deps.length,serviceImports:deps.filter(p=>p.startsWith('app/lib/services/')),overlayCandidateCount:overlayCandidates.filter(o=>deps.includes(o.path)).length};
});
const apiDeclarations=[];
const mounts=[];
for(const p of backend){const s=read(p);sourceDigests[p]=hash(s);for(const m of s.matchAll(/\b(router|app)\.(get|post|put|patch|delete|options|head|all)\s*\(\s*(['"`])([^'"`]+)\3/g))apiDeclarations.push({path:p,line:lineAt(s,m.index),method:m[2].toUpperCase(),route:m[4]});if(p==='backend/src/server.js')for(const m of s.matchAll(/app\.use\s*\(\s*(['"])([^'"]+)\1/g))mounts.push({path:p,line:lineAt(s,m.index),prefix:m[2]});}
const routedClassSet=new Set(pages);
const nonRoutedClassifications={
  SignupPage:{classification:'Unrouted remnant: /signup redirects directly to the wizard; do not count as a live registration surface.',entryEvidence:{path:'app/lib/core/router.dart',line:835}},
  DepartmentFormPage:{classification:'Active imperative create/edit dialog, owned by org-structure.',entryEvidence:{path:'app/lib/pages/app/sheets.dart',line:144}},
  DesignationFormPage:{classification:'Active imperative create/edit dialog, owned by org-structure.',entryEvidence:{path:'app/lib/pages/app/sheets.dart',line:152}}
};
const nonRoutedPageCandidates=[...classes].filter(([name,refs])=>name.endsWith('Page')&&!routedClassSet.has(name)&&refs.some(r=>r.path.includes('/pages/'))).map(([name,sources])=>({name,sources,...(nonRoutedClassifications[name]??{classification:'Needs manual classification: embedded, obsolete, or externally reached. Not automatically new scope.'})}));
const sourceFamilies={dartFiles:dart.length,backendJsFiles:backend.length,flutterTestFiles:list('app/test').filter(p=>p.endsWith('_test.dart')).length,backendTestFiles:list('backend/test').filter(p=>/\.(test|spec)\.[cm]?js$/.test(p)).length,androidFiles:list('app/android').filter(p=>!p.endsWith('key.properties')&&!/\.(jks|keystore)$/.test(p)),webFiles:list('app/web'),jobs:backend.filter(p=>p.includes('/jobs/')),backendRoutes:backend.filter(p=>p.includes('/routes/'))};
for(const p of ['tools/ia-model.json','docs/programme/route-ledger.json'])sourceDigests[p]=hash(read(p));
const summary={generatedAt:new Date().toISOString(),method:'Static discovery + committed IA/route ledger. Query variants and dynamic/runtime behavior require separate manual review. Reachability includes platform-only cells; it does not assert that each pair works on both platforms.',zones:ia.zones.length,capabilities:capabilities.length,declaredRoutes:routes.length,distinctPageWidgets:pages.length,unmappedRoutes:routes.filter(r=>!r.capabilityId).map(r=>r.path),unresolvedPageSources:pages.filter(p=>!classes.has(p)),navlessRouteCount:routes.filter(r=>!r.navId).length,authenticatedNavlessRouteCount:routes.filter(r=>!r.navId&&r.path.startsWith('/app')).length,authenticatedRoutePersonaPairs:routes.reduce((n,r)=>n+ledger.personas.filter(p=>p.id!=='anon'&&canReach(r.access[p.id])).length,0),overlayCallCandidates:overlayCandidates.length,apiDeclarationCandidates:apiDeclarations.length,serverMountCandidates:mounts.length,nonRoutedPageCandidates:nonRoutedPageCandidates.length,sourceFamilies};
const payload={summary,capabilities,routes,overlayCandidates,apiDeclarations,mounts,nonRoutedPageCandidates,sourceDigests};
fs.writeFileSync(path.join(out,'application-inventory.json'),JSON.stringify(payload,null,2)+'\n');
const csvEscape=x=>'"'+String(x??'').replaceAll('"','""')+'"';
const columns=['capabilityId','path','pages','pageSources','navId','roles'];
const rows=routes.map(r=>[r.capabilityId,r.path,r.pages.join(' | '),r.pageSources.map(p=>p.path+':'+p.line).join(' | '),r.navId,Object.entries(r.access).filter(([p,v])=>canReach(v)).map(([p,v])=>p+(v==='YES'?'':' ('+v+')')).join(' | ')]);
fs.writeFileSync(path.join(out,'route-capability-map.csv'),'\uFEFF'+[columns,...rows].map(r=>r.map(csvEscape).join(',')).join('\n')+'\n');
const reports=fs.readdirSync(out).filter(p=>/^\d\d-coverage\.json$/.test(p));
const coverage=reports.flatMap(p=>JSON.parse(fs.readFileSync(path.join(out,p),'utf8')).map(r=>({...r,report:p})));
const missing=capabilities.filter(c=>!coverage.some(r=>r.capabilityId===c.id)).map(c=>c.id);
const unknown=coverage.filter(r=>!capabilities.some(c=>c.id===r.capabilityId)).map(r=>r.capabilityId);
const duplicate=[...new Set(coverage.map(r=>r.capabilityId))].filter(id=>coverage.filter(r=>r.capabilityId===id).length>1);
const invalidEvidence=coverage.flatMap(r=>(r.evidence??[]).filter(e=>!fs.existsSync(path.join(root,e.path))||!Number.isInteger(e.line)||e.line<1||e.line>read(e.path).split('\n').length).map(e=>({capabilityId:r.capabilityId,...e})));
const review={generatedAt:summary.generatedAt,coverageFiles:reports,coveredCapabilities:capabilities.length-missing.length,totalCapabilities:capabilities.length,missing,unknown,duplicate,invalidEvidence,coverage};
fs.writeFileSync(path.join(out,'coverage-check.json'),JSON.stringify(review,null,2)+'\n');
console.log(JSON.stringify({...summary,sourceFamilies:{dartFiles:sourceFamilies.dartFiles,backendJsFiles:sourceFamilies.backendJsFiles,flutterTestFiles:sourceFamilies.flutterTestFiles,backendTestFiles:sourceFamilies.backendTestFiles,androidFiles:sourceFamilies.androidFiles.length,webFiles:sourceFamilies.webFiles.length,jobs:sourceFamilies.jobs.length,backendRoutes:sourceFamilies.backendRoutes.length},review:{covered:review.coveredCapabilities,total:review.totalCapabilities,missing,unknown,duplicate,invalidEvidence}},null,2));
if(summary.unmappedRoutes.length||summary.unresolvedPageSources.length||unknown.length||invalidEvidence.length||duplicate.length||(process.argv.includes('--require-coverage')&&missing.length))process.exitCode=1;
