"""Owned, local updater acceptance; never installs or accesses production."""
import json
import os
import pathlib
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request
from urllib.parse import quote

root = pathlib.Path(__file__).resolve().parents[2]
scratch = root / '.uat'
scratch.mkdir(exist_ok=True)
evidence = pathlib.Path(tempfile.mkdtemp(prefix='updater-signal-', dir=scratch))
env = {**os.environ, 'APP_ENV': 'local', 'NODE_ENV': 'test',
       'DOSA_EMISSION_ENABLED': 'false', 'DOSA_PRODUCTION_EMISSION_ENABLED': 'false'}

if '--postgres-only' in sys.argv:
    data = json.loads(subprocess.check_output(
        ['docker', 'inspect', 'fullpos-final-review-pg-20261210'], text=True))[0]
    if data['Config']['Labels'].get('fullpos.audit.owner') != '20261210-final-review':
        raise SystemExit('Owned local PostgreSQL label required')
    password = next(value.split('=', 1)[1] for value in data['Config']['Env']
                    if value.startswith('POSTGRES_PASSWORD='))
    env['GUARDIAN_UAT_DATABASE_URL'] = (
        f'postgresql://postgres:{quote(password, safe="")}@127.0.0.1:55500/fullpos_ecf_ephemeral_test')
    with open(evidence / 'postgres-socket.log', 'w', encoding='utf-8') as log:
        result = subprocess.run(['cmd', '/c', 'npm --workspace apps/api test -- --runTestsByPath '
            'src/app-updates/updater-publication-guardian.pg.integration-spec.ts --forceExit'],
            cwd=root, env=env, stdout=log, stderr=subprocess.STDOUT)
    print('Owned PostgreSQL/Socket.IO exit:', result.returncode)
    print('Evidence:', evidence)
    raise SystemExit(result.returncode)

with socket.socket() as probe:
    if probe.connect_ex(('127.0.0.1', 4004)) == 0:
        raise SystemExit('Local fixture port is occupied; refused to replace another process')
env.update(DALEVENTAS_POS_ROOT=str(evidence / 'storage'),
           FULLPOS_WINDOWS_CHANNEL='uat-mayoreo', FULLPOS_UPDATER_SIGNAL_FIXTURE='1')
with open(evidence / 'fixture.log', 'w', encoding='utf-8') as fixture_log:
    fixture = subprocess.Popen(['node', str(root / 'scripts/uat/updater-signal-fixture.cjs')],
        cwd=root, env=env, stdout=fixture_log, stderr=subprocess.STDOUT)
    try:
        for _ in range(50):
            if fixture.poll() is not None:
                raise SystemExit('Owned local fixture exited before readiness')
            try:
                with urllib.request.urlopen('http://127.0.0.1:4004/health', timeout=1) as response:
                    if json.load(response) == {'fixture': True}:
                        break
            except Exception:
                pass
            time.sleep(.1)
        else:
            raise SystemExit('Owned local fixture readiness timed out')
        with open(evidence / 'windows.log', 'w', encoding='utf-8') as log:
            result = subprocess.run(['cmd', '/c', 'flutter test --no-pub '
                'integration_test/updater_recovery_windows_test.dart -d windows '
                '--dart-define=FULLPOS_UAT_PROFILE=true --dart-define=APP_ENV=local '
                '--dart-define=API_BASE_URL=http://127.0.0.1:4004 '
                '--dart-define=UPDATER_SIGNAL_UAT=true'], cwd=root / 'apps/fulltech_app',
                env=env, stdout=log, stderr=subprocess.STDOUT)
        print('Native Windows updater exit:', result.returncode)
        print('Evidence:', evidence)
        raise SystemExit(result.returncode)
    finally:
        fixture.terminate()
        fixture.wait(timeout=10)
