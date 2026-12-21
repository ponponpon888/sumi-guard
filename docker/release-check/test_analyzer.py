"""Test the analyzer retry with a fake PSScriptAnalyzer in a temporary folder.

The real check script runs and finds the fake in the module folder of a
temporary HOME, so the error text and the findings have their real shape. The installed
PSScriptAnalyzer is not touched.
"""
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import subprocess
import unittest

from analyzer import is_crash, run_analyzer

SCRIPT = Path(__file__).resolve().parents[2] / '.github/scripts/Invoke-SumiGuardAnalyzerCheck.ps1'
MANIFEST = """@{ ModuleVersion = '99.0.0'; RootModule = 'PSScriptAnalyzer.psm1'
CmdletsToExport = 'Invoke-ScriptAnalyzer' }
"""
MODULE = r"""
$types = Add-Type -PassThru -TypeDefinition @'
using System;
using System.IO;
using System.Management.Automation;
[Cmdlet("Invoke", "ScriptAnalyzer")]
public class FakeAnalyzer : PSCmdlet {
    [Parameter] public string Path { get; set; }
    [Parameter] public SwitchParameter Recurse { get; set; }
    void Finding(string severity, string message) {
        var o = new PSObject();
        o.Properties.Add(new PSNoteProperty("Severity", severity));
        o.Properties.Add(new PSNoteProperty("RuleName", "FakeRule"));
        o.Properties.Add(new PSNoteProperty("ScriptPath", "fake.ps1"));
        o.Properties.Add(new PSNoteProperty("Line", 1));
        o.Properties.Add(new PSNoteProperty("Message", message));
        WriteObject(o);
    }
    protected override void EndProcessing() {
        string plan = Environment.GetEnvironmentVariable("FAKE_PLAN");
        string[] steps = File.ReadAllLines(plan);
        File.WriteAllLines(plan, new ArraySegment<string>(steps, 1, steps.Length - 1));
        switch (steps[0]) {
            case "crash": throw new NullReferenceException();
            case "other": throw new InvalidOperationException("synthetic other error");
            case "error": Finding("Error", "synthetic finding"); break;
            case "warning": Finding("Warning", "synthetic finding"); break;
            case "quote": Finding("Error", new NullReferenceException().Message); break;
            case "clean": break;
            default: throw new InvalidOperationException("unknown step");
        }
    }
}
'@
Import-Module -Assembly $types[0].Assembly
Export-ModuleMember -Cmdlet Invoke-ScriptAnalyzer
"""


class AnalyzerRetryTest(unittest.TestCase):
    def analyze(self, *steps):
        """Return (status, failed attempts, number of runs) for planned steps."""
        with TemporaryDirectory() as tmp:
            home = Path(tmp)
            module = home / '.local/share/powershell/Modules/PSScriptAnalyzer'
            module.mkdir(parents=True)
            (module / 'PSScriptAnalyzer.psd1').write_text(MANIFEST)
            (module / 'PSScriptAnalyzer.psm1').write_text(MODULE)
            plan = home / 'plan'
            plan.write_text('\n'.join(steps) + '\n')
            env = dict(os.environ, HOME=tmp, TMPDIR=tmp, FAKE_PLAN=str(plan))
            env.pop('XDG_DATA_HOME', None)
            env.pop('PSModulePath', None)

            def run_once():
                done = subprocess.run(
                    ['pwsh', '-NoProfile', '-NonInteractive', '-File', SCRIPT,
                     '-FailOnSeverity', 'Error'],
                    env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                    text=True, timeout=120)
                return done.returncode, done.stdout

            status, failures = run_analyzer(run_once)
            return status, failures, len(steps) - len(plan.read_text().splitlines())

    def test_clean_run_is_not_retried(self):
        self.assertEqual(self.analyze('clean', 'clean'), ('PASS', [], 1))

    def test_crash_is_retried_and_its_output_kept(self):
        status, failures, runs = self.analyze('crash', 'clean')
        self.assertEqual((status, runs), ('PASS (retried 1)', 2))
        self.assertIn('Object reference not set', failures[0][1])

    def test_at_most_two_retries(self):
        status, _, runs = self.analyze('crash', 'crash', 'clean', 'clean')
        self.assertEqual((status, runs), ('PASS (retried 2)', 3))
        status, failures, runs = self.analyze('crash', 'crash', 'crash', 'clean')
        self.assertEqual((status, len(failures), runs), ('FAIL (retried 2)', 3, 3))

    def test_findings_fail_at_once(self):
        # A new Warning exceeds the baseline. A finding that quotes the crash
        # message is still a finding.
        for step in ('error', 'warning', 'quote'):
            with self.subTest(step):
                status, failures, runs = self.analyze(step, 'clean')
                self.assertEqual((status, runs), ('FAIL', 1))
                self.assertIn('FakeRule', failures[0][1])

    def test_findings_after_a_crash_still_fail(self):
        status, _, runs = self.analyze('crash', 'error', 'clean')
        self.assertEqual((status, runs), ('FAIL (retried 1)', 2))

    def test_unknown_error_fails_at_once(self):
        status, failures, runs = self.analyze('other', 'clean')
        self.assertEqual((status, runs), ('FAIL', 1))
        self.assertIn('synthetic other error', failures[0][1])

    def test_mixed_or_missing_output_is_not_a_crash(self):
        _, failures, _ = self.analyze('crash', 'clean')
        crash = failures[0][1]
        self.assertTrue(is_crash(1, crash))
        for code, output in ((1, crash + '\nFindings per rule:'), (1, 'Warning: x\n' + crash),
                             (0, crash), (-1, 'timeout'), (1, '')):
            self.assertFalse(is_crash(code, output))


if __name__ == '__main__':
    unittest.main()
