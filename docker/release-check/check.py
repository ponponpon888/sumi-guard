"""Linux release gate. Only run synthetic tests selected by CI and Linux install."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory
import hashlib
import json
import os
import re
import signal
import subprocess
import zipfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
os.chdir(ROOT)
CI = Path('.github/scripts')
KNOWN = set((HERE / 'known-linux.txt').read_text().splitlines())
rows = []


def run(home, *args):
    env = dict(os.environ, HOME=str(home), USERPROFILE=str(home),
               CODEX_HOME=str(home / '.codex'), TMPDIR=str(home),
               POWERSHELL_TELEMETRY_OPTOUT='1')
    with subprocess.Popen(['pwsh', '-NoProfile', '-NonInteractive', '-File', *args],
                          env=env, start_new_session=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True) as proc:
        try:
            output = proc.communicate(timeout=300)[0]
            return proc.returncode, output
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.communicate()
            return -1, 'timeout'


def test(name):
    with TemporaryDirectory() as tmp:
        home = Path(tmp)
        script = Path('tests') / name
        if not script.is_file():
            return name, 'FAIL missing'
        args = []
        if name == 'Invoke-ManagedPowerShellAssessmentRunnerSyntheticTests.ps1':
            (home / 'empty').mkdir()
            args = ['-RunSyntheticTests', '-DemoDataPath', home / 'empty']
        code, output = run(home, script, *args)
        if code == -1:
            return name, 'FAIL timeout'
        if code == 1 and name in KNOWN:
            return name, 'KNOWN'
        failed = re.search(r'^  "(?:success|synthetic_all_passed)":\s*false', output, re.M)
        return name, 'FAIL' if code or failed else 'PASS'


def check(label, ok):
    rows.append((label, 'PASS' if ok else 'FAIL'))
    return ok


def corpus(home):
    """Run every stop-corpus case against the default rules."""
    folder = Path('tests/fixtures/stop-corpus')
    total = sum(len(f.read_text().splitlines()) for f in folder.glob('*.jsonl'))
    code, output = run(home, 'tools/Measure-SumiGuardStopRules.ps1', '-Format', 'Json')
    try:
        report = json.loads(output)
        ran = report['totals']['stop'] + report['totals']['pass']
        ok = code == 0 and ran == total >= 963 and not report['mistakes']
    except (ValueError, KeyError, TypeError):
        ran, ok = 0, False
    check(f'Stop corpus ({ran}/{total} cases)', ok)


def package(home):
    out = home / 'dist'
    tag = Path('VERSION').read_text().strip()
    if not check('Build ZIP', run(home, 'tools/Build-SumiGuardRelease.ps1',
                                  '-OutputDirectory', out)[0] == 0):
        return
    archive = out / f'sumi-guard-{tag}.zip'
    digest = hashlib.sha256(archive.read_bytes()).hexdigest().upper()
    cmd = (out / 'install-command.txt').read_text().strip()
    docs = [Path('README.md'), Path(f'docs/release-notes-{tag}.md'),
            out / 'README.md', out / 'RELEASE-NOTES.md']
    ok = (out / 'SHA256SUMS.txt').read_text().split() == [digest, archive.name]
    ok &= f"'{digest}'" in cmd and all(cmd in doc.read_text().splitlines() for doc in docs)
    if not check('SHA256 + published command', ok):
        return
    app = home / 'app'
    with zipfile.ZipFile(archive) as z:
        z.extractall(app)
    for folder in ['.claude', '.codex']:
        (home / folder).mkdir(exist_ok=True)
    cli = home / '.sumi/guard/app/sumi.ps1'
    if not check('Install', run(home, app / 'install.ps1', '-Version', tag)[0] == 0 and cli.exists()):
        return
    code, output = run(home, cli, 'doctor')
    check('sumi doctor', code == 0 and output.count('[OK]') == 5)
    code, output = run(home, cli, 'test')
    check('sumi test', code == 0 and 'PASS: deny' in output)
    check('Uninstall', run(home, cli, 'uninstall')[0] == 0 and not cli.exists())


suite = (CI / 'Invoke-SumiGuardCiTestSuite.ps1').read_text()
included = suite.split('$includedTests = @(')[1].split('$excludedTests = @(')[0]
names = re.findall(r"name = '([^']+\.ps1)'", included) + ['Invoke-OneCommandInstallTests.ps1']
check('CI inventory', len(KNOWN) == 24 and KNOWN <= set(names) and len(set(names)) >= 39)
with TemporaryDirectory() as tmp:
    for label, args in [('Syntax', []), ('Analyzer', ['-FailOnSeverity', 'Error'])]:
        code, output = run(Path(tmp), CI / f'Invoke-SumiGuard{label}Check.ps1', *args)
        check(label, code == 0 and not re.search(r'"success":\s*false', output))
    corpus(Path(tmp))
with ThreadPoolExecutor(max_workers=4) as pool:
    results = list(pool.map(test, names))
known = sum(status == 'KNOWN' for _, status in results)
passed = sum(status == 'PASS' for _, status in results)
check(f'Synthetic ({passed}/{len(names)-known})', passed + known == len(names))
rows.extend((name, status) for name, status in results if status.startswith('FAIL'))
with TemporaryDirectory() as tmp:
    try:
        package(Path(tmp))
    except Exception as error:
        check(f'Package ({type(error).__name__})', False)
rows.append((f'Known Linux failures ({known}/24)', 'EXCLUDED'))
success = check('Total', not any(status.startswith('FAIL') for _, status in rows))
print('Check                                      | Result')
print('-------------------------------------------|---------')
for label, status in rows:
    print(f'{label:42} | {status}')
raise SystemExit(0 if success else 1)
