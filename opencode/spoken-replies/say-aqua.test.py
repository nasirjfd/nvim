import importlib.util
import io
from pathlib import Path
import plistlib
import subprocess
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location(
    "say_aqua", Path(__file__).with_name("say-aqua.py")
)
adapter = importlib.util.module_from_spec(spec)
spec.loader.exec_module(adapter)


class Stream(io.TextIOWrapper):
    def isatty(self):
        return False


class AquaTests(unittest.TestCase):
    def test_gui_uses_direct_say_without_a_job(self):
        with patch.object(adapter.signal, "signal"), patch.object(adapter.os, "umask"), \
                patch.object(adapter.subprocess, "run", return_value=subprocess.CompletedProcess(
                    [], 0, stdout="Aqua\n"
                )), patch.object(adapter.os, "execv", side_effect=SystemExit) as execute:
            with self.assertRaises(SystemExit):
                adapter.main(["-v", "Aaron", "hi"])
            execute.assert_called_once_with("/usr/bin/say", ["say", "-v", "Aaron", "hi"])

    def test_background_routes_even_without_herdr_environment(self):
        with patch.object(adapter.signal, "signal"), patch.object(adapter.os, "umask"), \
                patch.object(adapter.subprocess, "run", return_value=subprocess.CompletedProcess(
                    [], 0, stdout="Background\n"
                )), patch.object(adapter, "run_aqua", return_value=0) as route:
            self.assertEqual(adapter.main(["-f", "-"]), 0)
            route.assert_called_once_with(["-f", "-"])

    def run_job(self, status=0, interrupt=False, bootstrap_error=False):
        commands = []
        roots = []
        payload = b'Private text; "$HOME" \xe2\x9c\x93\n'
        stdin = Stream(io.BytesIO(payload), encoding="utf8")
        stderr = Stream(io.BytesIO(), encoding="utf8")
        stdout = Stream(io.BytesIO(), encoding="utf8")
        args = ["-v", 'Name with spaces; "$(false)"', "-f", "-"]

        def run(command, **_kwargs):
            commands.append(command)
            if command[1] == "bootstrap":
                root = Path(command[-1]).parent
                roots.append(root)
                job = plistlib.loads(Path(command[-1]).read_bytes())
                self.assertEqual(root.stat().st_mode & 0o777, 0o700)
                self.assertEqual(job["ProgramArguments"][4:], args)
                self.assertEqual(Path(job["StandardInPath"]).read_bytes(), payload)
                self.assertNotIn("KeepAlive", job)
                self.assertNotIn("HERDR_ENV", job["EnvironmentVariables"])
                if bootstrap_error:
                    return subprocess.CompletedProcess(command, 5, stderr=b"GUI unavailable\n")
                if not interrupt:
                    Path(job["EnvironmentVariables"]["OPENCODE_SAY_STATUS"]).write_text(str(status))
                    Path(job["StandardErrorPath"]).write_bytes(b"diagnostic")
            return subprocess.CompletedProcess(command, 0, stdout="", stderr=b"")

        with patch.object(adapter.sys, "stdin", stdin), \
                patch.object(adapter.sys, "stderr", stderr), \
                patch.object(adapter.sys, "stdout", stdout), \
                patch.object(adapter.subprocess, "run", side_effect=run), \
                patch.object(adapter.time, "sleep", side_effect=KeyboardInterrupt if interrupt else None):
            if interrupt:
                with self.assertRaises(KeyboardInterrupt):
                    adapter.run_aqua(args)
            else:
                self.assertEqual(adapter.run_aqua(args), 5 if bootstrap_error else status)
            self.assertEqual(commands[-1][1], "bootout")
            self.assertTrue(commands[-1][2].startswith("gui/"))
            self.assertTrue(all(not root.exists() for root in roots))
            if not interrupt:
                self.assertIn(b"GUI unavailable" if bootstrap_error else b"diagnostic",
                              stderr.buffer.getvalue())

    def test_aqua_passes_arguments_and_stdin_without_interpolation_and_cleans_up(self):
        self.run_job()

    def test_propagates_failure_and_cleans_up(self):
        self.run_job(status=134)
        self.run_job(bootstrap_error=True)

    def test_cancellation_boots_out_job_and_removes_private_text(self):
        self.run_job(interrupt=True)


if __name__ == "__main__":
    unittest.main()
