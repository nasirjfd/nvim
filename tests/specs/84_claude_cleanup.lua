local lib = require("lib")
local h = require("support")

lib.test(
  "Claude cleanup removes personal state without touching projects or other tools",
  function()
    local home = h.tmpdir()
    local function run(mode)
      return vim
        .system({ "zsh", "machine/remove-claude.sh", mode }, {
          env = { HOME = home },
          text = true,
        })
        :wait(5000)
    end
    local removed = {
      ".claude/history.jsonl",
      ".claude.json",
      ".claude.json.backup.123",
      ".claude-code-gui/auth-secret",
      ".local/share/claude/versions/test",
      "Library/Caches/claude-cli-nodejs/cache",
      "Library/Preferences/com.anthropic.claudefordesktop.plist",
      "Applications/Claude Code URL Handler.app/Contents/Info.plist",
      ".vscode/extensions/anthropic.claude-code-1.0/package.json",
      "Library/Application Support/Code/User/globalStorage/anthropic.claude-code/state",
      "Library/Application Support/Code/CachedExtensionVSIXs/anthropic.claude-code-1.0",
    }
    local kept = {
      "project/.claude/settings.json",
      "project/CLAUDE.md",
      ".config/opencode/opencode.json",
      "Library/Application Support/OtherTool/data",
      ".vscode/extensions/other.extension/package.json",
    }
    for _, path in ipairs(vim.list_extend(vim.deepcopy(removed), kept)) do
      h.write(home .. "/" .. path, { "fixture" })
    end
    vim.fn.mkdir(home .. "/.local/bin", "p")
    vim.uv.fs_symlink(home .. "/.local/share/claude/versions/test", home .. "/.local/bin/claude")
    local db = home .. "/Library/Application Support/Code/User/globalStorage/state.vscdb"
    local sql = [[
      CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value BLOB);
      INSERT INTO ItemTable VALUES ('Anthropic.claude-code', 'private Claude state');
      INSERT INTO ItemTable VALUES ('workbench.view.extension.claude-sessions-sidebar.state', 'state');
      INSERT INTO ItemTable VALUES ('memento/webviewView.claudeVSCodeSessionsList', 'state');
      INSERT INTO ItemTable VALUES ('other.extension', 'keep');
    ]]
    local created = vim.system({ "sqlite3", db, sql }, { text = true }):wait(5000)
    lib.eq(0, created.code, created.stderr)
    vim.fn.writefile(vim.fn.readfile(db, "b"), db .. ".backup", "b")
    lib.eq(1, run("--check").code)
    lib.eq(0, run("--apply").code)
    lib.eq(0, run("--check").code)
    lib.eq(0, run("--apply").code, "cleanup must be idempotent")
    lib.eq(nil, vim.uv.fs_lstat(home .. "/.local/bin/claude"))
    for _, path in ipairs(removed) do
      lib.eq(0, vim.fn.filereadable(home .. "/" .. path), path)
    end
    for _, path in ipairs(kept) do
      lib.eq(1, vim.fn.filereadable(home .. "/" .. path), path)
    end
    for _, file in ipairs({ db, db .. ".backup" }) do
      local result = vim
        .system({ "sqlite3", file, "SELECT key || '=' || value FROM ItemTable;" }, { text = true })
        :wait(5000)
      lib.eq(0, result.code, result.stderr)
      lib.eq("other.extension=keep\n", result.stdout)
    end
  end
)
