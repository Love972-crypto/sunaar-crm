"""Sunaar CRM - LOCAL DEVELOPMENT ONLY.

Runs the backend from this working copy against a PostgreSQL that lives
inside this folder and listens only on 127.0.0.1. It never loads a .env file
and refuses any database other than the local dummy ones below.

    python local.py setup    create the local cluster + sunaar_dev (first time)
    python local.py migrate  apply migrations to sunaar_dev (local only)
    python local.py api      run the API on http://127.0.0.1:43127
    python local.py pg       just start PostgreSQL
    python local.py stop     stop PostgreSQL
    python local.py psql "<sql>"   run a SQL statement on sunaar_dev
"""
import json
import os
import secrets
import shutil
import subprocess
import sys
from pathlib import Path

base = Path(__file__).resolve().parent
repo = base.parent
backend = repo / 'backend'
binpath = base / 'pg18' / 'bin'
datadir = base / 'pgdata'
pghost = '127.0.0.1'
pgport = '43129'
api_port = '43127'
web_port = '43128'
DEV_DB = 'sunaar_dev'
ALLOWED_DBS = {DEV_DB, 'sunaar_dev_suite', 'postgres'}
login = 'operator@sunaar.test'
secretfile = base / 'local-settings.json'
system_keys = {
    'systemroot', 'windir', 'systemdrive', 'path', 'comspec', 'pathext', 'temp', 'tmp',
    'userprofile', 'appdata', 'localappdata', 'programfiles', 'programfiles(x86)',
    'programw6432', 'username', 'userdomain', 'homedrive', 'homepath', 'allusersprofile',
    'programdata', 'number_of_processors', 'computername', 'processor_architecture',
}


def settings():
    """Random local-only secrets, generated once, never committed."""
    if not secretfile.exists():
        conf = {k: secrets.token_urlsafe(30) for k in ['owner', 'tenant', 'platform', 'jwt', 'jwt_platform', 'login']}
        with secretfile.open('x', encoding='utf8') as f:
            json.dump(conf, f)
        (base / 'Local CRM login.txt').write_text(
            'Sunaar LOCAL DEV CRM (dummy data only)\n'
            'http://127.0.0.1:' + web_port + '/\n'
            'Login: ' + login + '\nPassword: ' + conf['login'] + '\n', encoding='utf8')
    return json.loads(secretfile.read_text(encoding='utf8'))


def environment(db=DEV_DB, runtime=False):
    # Safety guard: only the local dummy databases on loopback, nothing else.
    assert db in ALLOWED_DBS, 'refusing non-local database: ' + db
    assert pghost == '127.0.0.1'
    c = settings()
    env = {k: v for k, v in os.environ.items() if k.lower() in system_keys}
    origins = ','.join('http://' + h + ':' + web_port for h in ('127.0.0.1', 'localhost'))
    e = dict(
        PGHOST=pghost, PGPORT=pgport, PGDATABASE=db,
        PGUSER='anvatrix_app' if runtime else 'neondb_owner',
        PGPASSWORD=c['tenant'] if runtime else c['owner'],
        PGSSLMODE='disable', PORT=api_port,
        ANVATRIX_APP_DB_USER='anvatrix_app', ANVATRIX_APP_DB_PASSWORD=c['tenant'],
        ANVATRIX_PLATFORM_DB_USER='anvatrix_platform_app', ANVATRIX_PLATFORM_DB_PASSWORD=c['platform'],
        JWT_SECRET_TENANT=c['jwt'], JWT_SECRET_PLATFORM=c['jwt_platform'], JWT_SECRET=c['jwt'],
        JWT_ISSUER='http://127.0.0.1:' + api_port,
        API_BASE_URL='http://127.0.0.1:' + api_port,
        APP_BASE_URL='http://127.0.0.1:' + web_port,
        CORS_ORIGINS=origins,
        NODE_ENV='test' if db.endswith('_suite') else 'development',
        LOG_LEVEL='warn',
        # Point dotenv at a path that does not exist so no .env is ever loaded.
        DOTENV_CONFIG_PATH=str(base / 'no-production-env'),
        # Outward-facing background jobs stay OFF on the local machine.
        MIN_WAGE_SWEEPER_ENABLED='false', AI_AGENTS_ENABLED='false',
        ONBOARDING_DRIP_SWEEPER_ENABLED='false', GOOGLE_SHEETS_SWEEPER_ENABLED='false',
        META_SUBSCRIPTION_REPAIR_SWEEPER_ENABLED='false', WEBHOOK_DISPATCHER_ENABLED='false',
        WA_BROADCAST_SWEEPER_ENABLED='false',
    )
    if not runtime:
        e.update(
            BOOTSTRAP_TENANT_NAME='Sunaar Local Dev', BOOTSTRAP_TENANT_SLUG='sunaar-local-dev',
            BOOTSTRAP_NAME='Local Dev Operator', BOOTSTRAP_EMAIL=login,
            BOOTSTRAP_PASSWORD=c['login'], BOOTSTRAP_MOBILE='9000000123',
            # Dummy platform GST seller: the migration sanity check needs the row
            # to exist. Format-valid but NOT a real registration.
            GST_SELLER_LEGAL_NAME='Local Dev Seller (dummy)', GST_SELLER_STATE_CODE='03',
            GST_SELLER_GSTIN='03AAAAA0000A1Z5', GST_SELLER_EMAIL='billing@sunaar.test')
    e['DATABASE_URL'] = 'postgresql://' + e['PGUSER'] + ':' + e['PGPASSWORD'] + '@' + pghost + ':' + pgport + '/' + db
    return {**env, **e}


def run(cmd, env=None, **kw):
    return subprocess.run([str(v) for v in cmd], cwd=backend, env=env, check=True, **kw)


def psql(db, sql, output=False):
    proc = run([binpath / 'psql.exe', '-X', '-A', '-t', '-v', 'ON_ERROR_STOP=1', '-c', sql],
               environment(db), capture_output=output, text=True)
    return proc.stdout.strip() if output else None


def pg():
    c = settings()
    if not (datadir / 'PG_VERSION').exists():
        pw = base / 'init.pw'
        try:
            pw.write_text(c['owner'] + '\n', encoding='ascii')
            run([binpath / 'initdb.exe', '-D', datadir, '-U', 'neondb_owner', '--pwfile', pw,
                 '--auth=scram-sha-256', '--encoding=UTF8', '--locale=C'], environment('postgres'))
        finally:
            pw.unlink(missing_ok=True)
        with (datadir / 'postgresql.conf').open('a', encoding='utf8') as f:
            f.write("\nlisten_addresses = '127.0.0.1'\nport = " + pgport +
                    "\nshared_preload_libraries = 'pg_stat_statements'\nmax_connections = 180\n")
    st = subprocess.run([str(binpath / 'pg_ctl.exe'), '-D', str(datadir), 'status'], capture_output=True)
    if st.returncode:
        run([binpath / 'pg_ctl.exe', '-D', datadir, '-l', base / 'postgres.log', '-w', 'start'],
            environment('postgres'))


def stop():
    subprocess.run([str(binpath / 'pg_ctl.exe'), '-D', str(datadir), '-m', 'fast', 'stop'])


def bootstrap_schema():
    """Fresh-database workaround (found on 4 Dec 2026): schema.sql alters two
    tables before it creates them. Apply a re-ordered copy in memory first; the
    product file itself is not changed, and the standard runner then applies
    the unmodified source on top."""
    sql = (backend / 'db' / 'schema.sql').read_text(encoding='utf8')
    first = "ALTER TABLE anvatrix.users   ADD COLUMN IF NOT EXISTS avatar_url TEXT;"
    second = "ALTER TABLE anvatrix.customer_stage_transitions ADD COLUMN IF NOT EXISTS from_lifecycle TEXT;"
    third = "ALTER TABLE anvatrix.customer_stage_transitions ADD COLUMN IF NOT EXISTS to_lifecycle   TEXT;"
    for stmt in (first, second, third):
        assert sql.count(stmt) == 1, 'schema.sql changed; re-check the bootstrap workaround'
        sql = sql.replace(stmt, '')
    marker = 'CREATE TABLE IF NOT EXISTS anvatrix.customer_stage_transitions ('
    end = sql.index('\n);', sql.index(marker)) + 3
    sql = sql[:end] + '\n' + first + '\n' + second + '\n' + third + '\n' + sql[end:]
    env = environment()
    env['PGCLIENTENCODING'] = 'UTF8'
    env['PGOPTIONS'] = '-c search_path=anvatrix,public'
    p = subprocess.run([str(binpath / 'psql.exe'), '-X', '-q', '-v', 'ON_ERROR_STOP=1', '-f', '-'],
                       input=sql.encode('utf8'), env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    (base / 'bootstrap-schema.log').write_bytes(p.stdout)
    if p.returncode:
        print(p.stdout.decode('utf8', 'replace')[-900:])
        raise SystemExit('schema bootstrap failed')


def migrate():
    pg()
    node = shutil.which('node')
    e = environment()
    first = subprocess.run([node, 'db/migrate-all.js'], cwd=backend, env=e)
    if first.returncode:
        # A fresh database stops at the sanity check until the (dummy) platform
        # GST seller row exists. Seed it, then run the standard runner again.
        run([node, 'db/seed-gst-settings.js'], e)
        run([node, 'db/migrate-all.js'], e)


def setup():
    pg()
    fresh = psql('postgres', "select count(*) from pg_database where datname='" + DEV_DB + "'", True) == '0'
    if fresh:
        psql('postgres', 'create database ' + DEV_DB)
    e = environment()
    node = shutil.which('node')
    run([node, 'db/create-rls-roles.js'], e)
    if fresh:
        bootstrap_schema()
    migrate()
    run([node, 'db/seed.js'], e)


def api():
    pg()
    env = environment(runtime=True)
    # Pretend ERP (seed-erp-demo.js): when its tables exist in this same dummy database, the
    # ERP link reads them. Nothing outside 127.0.0.1 is ever contacted.
    if psql(DEV_DB, "SELECT to_regclass('payments.v_bill_net') IS NOT NULL", True) == 't':
        tenant = psql(DEV_DB, "SELECT id FROM anvatrix.tenants WHERE slug = 'sunaar-local-dev'", True)
        if tenant:
            env['ERP_DATABASE_URL'] = env['DATABASE_URL']
            env['ERP_TENANT_ID'] = tenant
    node = shutil.which('node')
    # Bind to loopback only.
    run([node, '-e',
         "const app=require('./src/server'); const listen=app.listen.bind(app);"
         "app.listen=(port,cb)=>listen(port,'127.0.0.1',cb);app.start();"], env)


if __name__ == '__main__':
    cmd = sys.argv[1] if len(sys.argv) > 1 else ''
    if cmd == 'setup':
        setup()
    elif cmd == 'migrate':
        migrate()
    elif cmd == 'api':
        api()
    elif cmd == 'pg':
        pg()
    elif cmd == 'stop':
        stop()
    elif cmd == 'psql':
        print(psql(DEV_DB, sys.argv[2], True))
    elif cmd == 'node':
        # e.g. python local.py node db/seed-gst-settings.js   (local DB only)
        run([shutil.which('node')] + sys.argv[2:], environment())
    else:
        print(__doc__)
