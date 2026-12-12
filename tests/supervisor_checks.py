"""Regression checks invoked by specs/89_test_cleanup.lua."""

import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest


SUPERVISOR = str(Path(__file__).with_name("supervise.py"))
LEAF = """
import os, signal, sys, time
signal.signal(signal.SIGTERM, signal.SIG_IGN)
open(sys.argv[1], 'w').write(str(os.getpid()))
while True: time.sleep(1)
"""
PARENT = """
import os, subprocess, sys, time
subprocess.Popen([sys.executable, '-c', sys.argv[2], sys.argv[1]], start_new_session=True)
while not os.path.exists(sys.argv[1]): time.sleep(.01)
if sys.argv[3] == 'wait':
    while True: time.sleep(1)
if sys.argv[3] == 'crash': os.kill(os.getpid(), 9)
sys.exit(int(sys.argv[3]))
"""


def wait_for(predicate, message):
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(0.01)
    raise AssertionError(message)


def alive(pid):
    try:
        os.kill(pid, 0)
        # A reparented zombie has released its memory; init will reap it.
        state = subprocess.run(
            ["ps", "-o", "stat=", "-p", str(pid)], capture_output=True, text=True
        ).stdout.strip()
        return bool(state) and not state.startswith("Z")
    except ProcessLookupError:
        return False


class Cleanup(unittest.TestCase):
    def check_run(self, mode, expected, interrupt=None):
        with tempfile.TemporaryDirectory() as tmp:
            pidfile = Path(tmp) / "pid"
            # This process must never be included in the run's cleanup.
            unrelated = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
            runner = subprocess.Popen([
                sys.executable, SUPERVISOR, sys.executable, "-c", PARENT,
                str(pidfile), LEAF, mode,
            ])
            leaf = None
            try:
                wait_for(lambda: pidfile.exists() and pidfile.read_text().strip(),
                         "detached child did not start")
                leaf = int(pidfile.read_text())
                if interrupt:
                    runner.send_signal(interrupt)
                self.assertEqual(runner.wait(timeout=15), expected)
                wait_for(lambda: not alive(leaf), "detached child leaked after run")
                self.assertIsNone(unrelated.poll(), "cleanup killed an unrelated process")
            finally:
                if runner.poll() is None:
                    runner.terminate()
                    runner.wait(timeout=15)
                if leaf and alive(leaf):
                    os.kill(leaf, signal.SIGKILL)
                unrelated.terminate()
                unrelated.wait(timeout=5)

    def test_success(self):
        self.check_run("0", 0)

    def test_failure(self):
        self.check_run("7", 7)

    def test_runner_crash(self):
        self.check_run("crash", 137)

    def test_ctrl_c(self):
        self.check_run("wait", 130, signal.SIGINT)

    def test_termination(self):
        self.check_run("wait", 143, signal.SIGTERM)


if __name__ == "__main__":
    unittest.main()
