"""Linux release gate. Only run synthetic tests selected by CI and Linux install."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import zipfile

from analyzer import run_analyzer

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
os.chdir(ROOT)
CI = Path('.github/scripts')
KNOWN = set((HERE / 'known-linux.txt').read_text().splitlines())
PREVIOUS_TAG = 'v0.8.0-preview'
PREVIOUS_SHA256 = 'E0FEB678AA93EF52EB6F9CAC5711DBB94E9D72BAB362D9FD3E06644BFE38D613'
PREVIOUS_ZIP = Path(os.environ.get('SUMI_RELEASE_FIXTURES', '/release-fixtures')) / f'sumi-guard-{PREVIOUS_TAG}.zip'
rows = []


def run_process(home, *command, extra_path=()):
    env = dict(os.environ, HOME=str(home), USERPROFILE=str(home),
               CODEX_HOME=str(home / '.codex'), TMPDIR=str(home),
               POWERSHELL_TELEMETRY_OPTOUT='1')
    if extra_path:
        env['PATH'] = os.pathsep.join([*(str(p) for p in extra_path), env['PATH']])
    with subprocess.Popen(command,
                          env=env, start_new_session=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True) as proc:
        try:
            output = proc.communicate(timeout=300)[0]
            return proc.returncode, output
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.communicate()
            return -1, 'timeout'


def run(home, *args, extra_path=()):
    return run_process(home, 'pwsh', '-NoProfile', '-NonInteractive', '-File',
                       *args, extra_path=extra_path)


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
        ok = (code == 0 and ran == total >= 1345 and not report['mistakes']
              and report['timing']['timeouts'] == 0
              and report['timing']['max_ms'] < 1500)
    except (ValueError, KeyError, TypeError):
        ran, ok = 0, False
    check(f'Stop corpus ({ran}/{total} cases)', ok)

    # These deliberately unsafe examples are documented limitations, not
    # should-pass cases. Check that the separate measurement itself ran.
    limits = Path('tests/fixtures/script-inspection-limits')
    code, output = run(home, 'tools/Measure-SumiGuardStopRules.ps1', '-Format',
                       'Json', '-CorpusDirectory', limits)
    try:
        report = json.loads(output)
        count = sum(report['totals'].values())
        missed = sum(case['actual'] == 'none' and case['expected'] != 'none'
                     for case in report['mistakes'])
        ok = (code == 0 and count == 6 and report['totals']['stop'] == 5
              and report['totals']['pass'] == 1
              and not any(case['expected'] == 'none' for case in report['mistakes']))
    except (ValueError, KeyError, TypeError):
        count, missed, ok = 0, 0, False
    check(f'Known-limits corpus ({count}/6 cases)', ok)
    rows.append((f'Known inspection gaps ({missed}/5)', 'EXCLUDED'))


def install_zip(home, archive, tag, digest, folder, extra_path=()):
    """Run the verified archive entry point (Authenticode is Windows-only)."""
    if hashlib.sha256(archive.read_bytes()).hexdigest().upper() != digest:
        return False
    with zipfile.ZipFile(archive) as z:
        z.extractall(folder)
    code, _ = run(home, folder / 'install.ps1', '-Version', tag,
                  extra_path=extra_path)
    return code == 0


def upgrade(home, archive, tag, digest, collision):
    for folder in ['.claude', '.codex']:
        (home / folder).mkdir()
    configs = [home / '.claude/settings.json', home / '.codex/hooks.json']
    for config in configs:
        config.write_text('{"existing":42}', encoding='utf-8')
    before_settings = [config.read_bytes() for config in configs]
    if not install_zip(home, PREVIOUS_ZIP, PREVIOUS_TAG, PREVIOUS_SHA256,
                       home / 'old-archive'):
        return False
    guard = home / '.sumi/guard'
    app, legacy = guard / 'app', home / '.sumi/events'
    bin_dir = app / 'bin'
    if ((app / 'VERSION').read_text().strip() != PREVIOUS_TAG
            or not (bin_dir / 'sumi-guard').is_file()):
        return False
    registered_settings = [config.read_bytes() for config in configs]
    manifest = json.loads((guard / 'installation.json').read_text())
    backups_before = {p.name: p.read_bytes() for p in (guard / 'backups').iterdir()}
    # Generate one real event of the previous version and a
    # pending request by feeding synthetic robot input to the old hook. No
    # command or robot operation runs.
    action = json.dumps(dict(agent='synthetic', kind='robot_motion', tool='move',
                             content='altitude_m=50'))
    code, output = run(home, app / 'hooks/Invoke-SumiGuardStopHook.ps1',
                       '-Agent', 'generic', '-RawHookInputJson', action)
    if code or 'SG-STOP-EXAMPLE-ROBOT-ALTITUDE' not in output:
        return False
    old_events = list((guard / 'events').glob('*.jsonl'))
    if len(old_events) != 1:
        return False
    event = old_events[0]
    original_event = event.read_bytes()
    requests = {p.name: p.read_bytes() for p in (guard / 'approvals/requests').glob('*.json')}
    if not requests:
        return False
    legacy.mkdir(exist_ok=True)
    external_event = legacy / '2000-01-01.jsonl'
    external_event.write_text('{"source":"external-synthetic"}\n')
    shared_files = [home / '.sumi/state.json', home / '.sumi/state.json.lock', external_event]
    shared_files[0].write_bytes(b'external synthetic state')
    shared_files[1].write_bytes(b'external synthetic lock')
    external_bin = home / 'npm-bin'
    if collision:
        external_bin.mkdir()
        external = external_bin / 'sumi'
        external.write_text('#!/bin/sh\nexit 99\n')
        external.chmod(0o755)
        shared_files.append(external)
    shared_before = [(p.read_bytes(), p.stat().st_mode) for p in shared_files]
    path = [external_bin, bin_dir] if collision else [bin_dir]
    new_folder = home / 'new-archive'
    if not install_zip(home, archive, tag, digest, new_folder, path):
        return False
    # Re-run the same verified archive installer, as the one-line update does.
    code, output = run(home, new_folder / 'install.ps1', '-Version', tag, extra_path=path)
    if code or (collision and '別ツールの sumi があります' not in output):
        return False
    environment_path = os.pathsep.join([*(str(p) for p in path), os.environ['PATH']])
    launcher = shutil.which('sumi-guard', path=environment_path)
    alias = shutil.which('sumi', path=environment_path)
    expected_alias = external_bin / 'sumi' if collision else bin_dir / 'sumi'
    if (launcher != str(bin_dir / 'sumi-guard') or alias != str(expected_alias)
            or (bin_dir / 'sumi.cmd').exists()
            or (collision and (bin_dir / 'sumi').exists())):
        return False
    if ((app / 'VERSION').read_text().strip() != tag
            or [config.read_bytes() for config in configs] != registered_settings
            or json.loads((guard / 'installation.json').read_text()) != manifest
            or {p.name: p.read_bytes() for p in (guard / 'backups').iterdir()} != backups_before
            or event.read_bytes() != original_event
            or {p.name: p.read_bytes() for p in (guard / 'approvals/requests').glob('*.json')} != requests):
        return False
    code, output = run_process(home, 'sumi-guard', 'status', extra_path=path)
    if code or tag not in output or output.count('registered=True') != 2:
        return False
    code, output = run_process(home, 'sumi-guard', 'doctor', extra_path=path)
    if code or output.count('[OK]') != 5 or (collision and '別ツールの sumi があります' not in output):
        return False
    code, output = run_process(home, 'sumi-guard', 'test', extra_path=path)
    if code or 'PASS: deny' not in output:
        return False
    code, _ = run_process(home, 'sumi-guard', 'uninstall', extra_path=path)
    return (code == 0 and not app.exists()
            and [config.read_bytes() for config in configs] == before_settings
            and [(p.read_bytes(), p.stat().st_mode) for p in shared_files] == shared_before
            and event.read_bytes() == original_event)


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
    for folder in ['.claude', '.codex']:
        (home / folder).mkdir(exist_ok=True)
    bin_dir = home / '.sumi/guard/app/bin'
    if not check('Install', install_zip(home, archive, tag, digest, app)
                 and (bin_dir / 'sumi-guard').exists()):
        return
    code, output = run_process(home, 'sumi-guard', 'doctor', extra_path=[bin_dir])
    check('sumi-guard doctor', code == 0 and output.count('[OK]') == 5)
    code, output = run_process(home, 'sumi-guard', 'test', extra_path=[bin_dir])
    check('sumi-guard test', code == 0 and 'PASS: deny' in output)
    check('Uninstall', run_process(home, 'sumi-guard', 'uninstall', extra_path=[bin_dir])[0] == 0
          and not bin_dir.exists())
    if not check(f'Published {PREVIOUS_TAG} ZIP SHA256', PREVIOUS_ZIP.is_file()
                 and hashlib.sha256(PREVIOUS_ZIP.read_bytes()).hexdigest().upper() == PREVIOUS_SHA256):
        return
    for collision in (False, True):
        label = f'{PREVIOUS_TAG} upgrade ({"PATH collision" if collision else "no collision"})'
        with TemporaryDirectory() as tmp:
            check(label, upgrade(Path(tmp), archive, tag, digest, collision))


suite = (CI / 'Invoke-SumiGuardCiTestSuite.ps1').read_text()
included = suite.split('$includedTests = @(')[1].split('$excludedTests = @(')[0]
names = re.findall(r"name = '([^']+\.ps1)'", included) + ['Invoke-OneCommandInstallTests.ps1']
check('CI inventory', len(KNOWN) == 24 and KNOWN <= set(names) and len(set(names)) >= 39)
with TemporaryDirectory() as tmp:
    code, output = run(Path(tmp), CI / 'Invoke-SumiGuardSyntaxCheck.ps1')
    check('Syntax', code == 0 and not re.search(r'"success":\s*false', output))
    retry_code, retry_output = run_process(Path(tmp), 'python3', HERE / 'test_analyzer.py')
    check('Analyzer retry test', retry_code == 0)
    status, failed_attempts = run_analyzer(lambda: run(
        Path(tmp), CI / 'Invoke-SumiGuardAnalyzerCheck.ps1', '-FailOnSeverity', 'Error'))
    rows.append(('Analyzer', status))
    if retry_code:
        failed_attempts.append(('Analyzer retry test', retry_output))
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
for label, output in failed_attempts:
    print(f'\n--- {label}\n{output}')
raise SystemExit(0 if success else 1)
