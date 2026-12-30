"""Retry the analyzer step only when the analyzer itself crashed."""
import re

MAX_RETRIES = 2

# The whole output must be this one error record from Invoke-ScriptAnalyzer.
# A finding, a summary or any other text next to it means the result is not a
# plain crash, and an unknown error is not retried either.
CRASH = re.compile(
    r'Invoke-ScriptAnalyzer: \S*Invoke-SumiGuardAnalyzerCheck\.ps1:\d+\s*\n'
    r'Line \|\s*\n'
    r'\s*\d+ \|[^\n]*Invoke-ScriptAnalyzer[^\n]*\n'
    r'\s*\|\s*~+\s*\n'
    r'\s*\|\s*Object reference not set to an instance of an object\.')


def is_crash(code, output):
    plain = re.sub(r'\x1b\[[0-9;]*m', '', output).replace('\r\n', '\n')
    return code == 1 and CRASH.fullmatch(plain.strip()) is not None


def run_analyzer(run_once):
    """Return (status for the table, [(label, output) of failed attempts])."""
    failures = []
    for retries in range(MAX_RETRIES + 1):
        code, output = run_once()
        note = f' (retried {retries})' if retries else ''
        if code == 0 and not re.search(r'"success":\s*false', output):
            return 'PASS' + note, failures
        crash = is_crash(code, output)
        reason = 'analyzer crash' if crash else 'findings or unknown error'
        failures.append((f'Analyzer attempt {retries + 1}: exit {code}, {reason}', output))
        if not crash:
            break
    return 'FAIL' + note, failures
