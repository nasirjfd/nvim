"""Use a short-lived Aqua job when background-context say cannot read Siri models.

The OpenCode package owns this adapter; it does not depend on a shell's PATH
wrapper, change Herdr's persistent server context, or grant filesystem access.
"""

import os
from pathlib import Path
import plistlib
import signal
import subprocess
import sys
import tempfile
import time
import uuid


def run_aqua(args, timeout=120):
    label = "local.opencode.say." + uuid.uuid4().hex
    domain = "gui/" + str(os.getuid())
    service = domain + "/" + label
    with tempfile.TemporaryDirectory(prefix="opencode-say-aqua-") as directory:
        root = Path(directory)
        status = root / "status"
        stdin = root / "stdin"
        stdout = root / "stdout"
        stderr = root / "stderr"
        stdin.write_bytes(b"" if sys.stdin.isatty() else sys.stdin.buffer.read())
        environment = {
            key: os.environ[key]
            for key in ("HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "TMPDIR")
            if key in os.environ
        }
        environment["OPENCODE_SAY_STATUS"] = str(status)
        job = {
            "Label": label,
            "ProgramArguments": [
                "/bin/sh", "-c",
                '/usr/bin/say "$@"; code=$?; '
                'printf "%s\\n" "$code" > "$OPENCODE_SAY_STATUS"; exit "$code"',
                "say", *args,
            ],
            "EnvironmentVariables": environment,
            "WorkingDirectory": os.getcwd(),
            "RunAtLoad": True,
            "StandardInPath": str(stdin),
            "StandardOutPath": str(stdout),
            "StandardErrorPath": str(stderr),
        }
        plist = root / "job.plist"
        with plist.open("wb") as output:
            plistlib.dump(job, output)
        try:
            result = subprocess.run(
                ["/bin/launchctl", "bootstrap", domain, str(plist)],
                capture_output=True, timeout=10,
            )
            if result.returncode:
                sys.stderr.buffer.write(result.stderr)
                return result.returncode
            deadline = time.monotonic() + timeout
            inspect_at = time.monotonic() + 2
            while True:
                if status.exists():
                    value = status.read_text().strip()
                    if value:
                        code = int(value)
                        break
                now = time.monotonic()
                if now >= deadline:
                    raise TimeoutError("Aqua speech synthesis timed out")
                if now >= inspect_at:
                    state = subprocess.run(
                        ["/bin/launchctl", "print", service],
                        capture_output=True, text=True, timeout=5,
                    )
                    if state.returncode or "state = not running" in state.stdout:
                        raise RuntimeError("Aqua speech job exited without a status")
                    inspect_at = now + 2
                time.sleep(0.025)
            if stdout.exists():
                sys.stdout.buffer.write(stdout.read_bytes())
            if stderr.exists():
                sys.stderr.buffer.write(stderr.read_bytes())
            return code
        finally:
            # Even a failed/interrupted bootstrap may have registered the job.
            subprocess.run(
                ["/bin/launchctl", "bootout", service],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5,
            )


def main(args):
    def terminate(_signal, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, terminate)
    signal.signal(signal.SIGINT, terminate)
    os.umask(0o077)
    context = subprocess.run(
        ["/bin/launchctl", "managername"],
        capture_output=True, text=True, timeout=5,
    )
    if context.returncode:
        raise RuntimeError("Cannot determine the macOS speech service context")
    if context.stdout.strip() != "Background":
        os.execv("/usr/bin/say", ["say", *args])
    return run_aqua(args)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except KeyboardInterrupt:
        sys.exit(130)
    except (OSError, RuntimeError, TimeoutError, subprocess.TimeoutExpired) as error:
        print("say: " + str(error), file=sys.stderr)
        sys.exit(1)
