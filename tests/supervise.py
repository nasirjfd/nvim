"""Own one test run's processes, including reparented and detached children."""

import os
import re
import signal
import subprocess
import sys
import time
import uuid


def supervise(command):
    # Only the child inherits this marker. Never match process names or kill the
    # user's editor. A nested test run gets its own independent marker.
    marker = "NVIM_TEST_RUN_ID=" + uuid.uuid4().hex
    pattern = re.compile(r"(?:^|\s)" + re.escape(marker) + r"(?:\s|$)")
    interrupted = 0

    def stop(signum, _frame):
        nonlocal interrupted
        interrupted = signum

    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, stop)

    def members():
        # macOS and Linux: include the full environment, even for orphaned jobs.
        # It may contain credentials: keep this output private and never log it.
        result = subprocess.run(
            ["ps", "eww", "-axo", "pid=,command="],
            capture_output=True, text=True, check=True,
        )
        return [
            int(line.split(None, 1)[0])
            for line in result.stdout.splitlines() if pattern.search(line)
        ]

    def send(pids, sig):
        for pid in pids:
            try:
                os.kill(pid, sig)
            except ProcessLookupError:
                pass

    child = None
    try:
        env = dict(os.environ, NVIM_TEST_RUN_ID=marker.split("=", 1)[1])
        child = subprocess.Popen(command, env=env, start_new_session=True)
        while child.poll() is None and not interrupted:
            try:
                child.wait(timeout=0.1)
            except subprocess.TimeoutExpired:
                pass
    finally:
        # Run on success, failure, runner crash, Ctrl-C, and shell/tool termination.
        # Ignore repeated signals until every marked child is gone.
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, signal.SIG_IGN)
        deadline = time.monotonic() + 2
        remaining = members()
        cleaned = set(remaining)
        while remaining and time.monotonic() < deadline:
            send(remaining, signal.SIGTERM)
            time.sleep(0.05)
            remaining = members()
            cleaned.update(remaining)
        deadline = time.monotonic() + 3
        while remaining and time.monotonic() < deadline:
            send(remaining, signal.SIGKILL)
            time.sleep(0.05)
            remaining = members()
            cleaned.update(remaining)
        if child is not None:
            child.wait(timeout=5)
        if remaining:
            raise RuntimeError("Test processes could not be stopped: " + str(remaining))
        if cleaned:
            print(f"tests: stopped {len(cleaned)} remaining test process(es)", file=sys.stderr)
    return 128 + interrupted if interrupted else (
        child.returncode if child.returncode >= 0 else 128 - child.returncode
    )


if __name__ == "__main__":
    sys.exit(supervise(sys.argv[1:]))
