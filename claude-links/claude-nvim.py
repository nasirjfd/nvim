#!/usr/bin/python3 -I
"""Runs Claude Code and turns file paths it prints into nvimopen:// links (Ctrl+click in herdr).

Paths are linked when the file exists under the cwd or the path is relative (found under the cwd on
click); everything else passes through byte for byte. The herdr plugin in herdr-plugin/ (Ctrl+click) or
NvimOpenLink.app (Cmd+click) runs open-in-nvim.mjs, which opens the file in the Neovim pane of the same
herdr tab. Outside herdr, or without a terminal, this just runs claude.
"""
import errno, fcntl, os, pty, re, select, signal, struct, sys, termios, tty
from urllib.parse import quote

CLAUDE = os.environ.get("CLAUDE_REAL", os.path.expanduser("~/.local/bin/claude"))
args = [CLAUDE] + sys.argv[1:]
if not os.environ.get("HERDR_PANE_ID") or not (os.isatty(0) and os.isatty(1)):
    os.execv(CLAUDE, args)

ESC = re.compile(rb"\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)|[PX^_][^\x1b]*\x1b\\|[ -/]*[0-~])")
OSC8 = re.compile(rb"\x1b\]8;[^;\x07\x1b]*;([^\x07\x1b]*)")
# A path: absolute, ~/, ./, ../ or with a directory part, or a bare name with a :line; then optional :line[:col]
PATH = re.compile(rb"(?<![\w/.~@-])((?:~/|\.{1,2}/|/)?(?:[\w.@+-]+/)*[\w@+-][\w.@+-]*\.[A-Za-z0-9]+)(?::(\d+)(?::(\d+))?)?(?![\w/])")
cwd = os.getcwd()
pane = os.environ["HERDR_PANE_ID"]
seen = {}

def target(raw, has_line):
    """The file a path names: absolute when it exists under the cwd, else project-relative (looked up under
    the cwd on click, like OpenCode does), None when it cannot be a file."""
    text = raw.decode("utf-8", "surrogateescape")
    if "/" not in text and not has_line:
        return None
    path = os.path.normpath(os.path.join(cwd, os.path.expanduser(text)))
    if path not in seen:
        seen[path] = os.path.isfile(path)
    if seen[path]:
        return path
    if text.startswith(("/", "~")) or ".." in text.split("/"):
        return None
    return text[2:] if text.startswith("./") else text

def link_text(segment):
    def repl(m):
        path = target(m.group(1), m.group(2) is not None)
        if not path:
            return m.group(0)
        url = "nvimopen://open?path=%s&line=%s&col=%s&pane=%s" % (
            quote(path, safe="/"), int(m.group(2) or 1), int(m.group(3) or 1), quote(pane, safe=""))
        if not path.startswith("/"):
            url += "&root=" + quote(cwd, safe="/")
        return b"\x1b]8;;" + url.encode() + b"\x1b\\" + m.group(0) + b"\x1b]8;;\x1b\\"
    return PATH.sub(repl, segment)

in_link = False
def transform(data):
    global in_link
    out, pos = [], 0
    for m in ESC.finditer(data):
        if m.start() > pos:
            seg = data[pos:m.start()]
            out.append(seg if in_link else link_text(seg))
        esc = m.group(0)
        o = OSC8.match(esc)
        if o:
            in_link = bool(o.group(1))
        out.append(esc)
        pos = m.end()
    if pos < len(data):
        seg = data[pos:]
        out.append(seg if in_link else link_text(seg))
    return b"".join(out)

def split_tail(buf):
    """Hold back an unfinished escape sequence or word so a path is never cut in two."""
    i = buf.rfind(b"\x1b")
    if i != -1 and len(buf) - i < 4096 and not ESC.match(buf, i):
        return buf[:i], buf[i:]
    m = re.search(rb"[^\s\x1b\x07]{1,1024}$", buf)
    if m:
        return buf[:m.start()], buf[m.start():]
    return buf, b""

def write(fd, data):
    while data:
        data = data[os.write(fd, data):]

def winsize(fd):
    try:
        fcntl.ioctl(fd, termios.TIOCSWINSZ, fcntl.ioctl(1, termios.TIOCGWINSZ, b"\0" * 8))
    except OSError:
        pass

pid, fd = pty.fork()
if pid == 0:
    os.execv(CLAUDE, args)
winsize(fd)
signal.signal(signal.SIGWINCH, lambda *_: (winsize(fd), os.kill(pid, signal.SIGWINCH)))
saved = termios.tcgetattr(0)
tty.setraw(0)
pending = b""
try:
    while True:
        try:
            ready, _, _ = select.select([0, fd], [], [], 0.03 if pending else None)
        except InterruptedError:
            continue
        if fd in ready:
            try:
                data = os.read(fd, 65536)
            except OSError as e:
                if e.errno != errno.EIO:
                    raise
                data = b""
            if not data:
                break
            head, pending = split_tail(pending + data)
            write(1, transform(head))
        elif pending:  # quiet for a moment: the word is complete
            write(1, transform(pending))
            pending = b""
        if 0 in ready:
            data = os.read(0, 65536)
            if not data:
                break
            write(fd, data)
finally:
    if pending:
        write(1, transform(pending))
    termios.tcsetattr(0, termios.TCSAFLUSH, saved)
_, status = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(status))
