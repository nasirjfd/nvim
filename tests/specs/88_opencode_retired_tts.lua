local lib = require("lib")
local h = require("support")

lib.test(
  "OpenCode removes only retired TTS registrations and checks without changing config",
  function()
    local dir = h.tmpdir()
    local config = dir .. "/opencode/opencode.json"
    local name = "@semirhuduti/opencode-tts-voice"
    local function run(check)
      local args = { "zsh", "opencode/remove-retired-tts.sh" }
      if check then
        args[#args + 1] = "--check"
      end
      return vim.system(args, { env = { XDG_CONFIG_HOME = dir }, text = true }):wait(5000)
    end
    local function read()
      return table.concat(vim.fn.readfile(config), "\n")
    end
    lib.eq(0, run(true).code)
    local keep = { package = "@other/voice", options = { enabled = true } }
    local original = {
      model = "unchanged",
      plugins = { name, name .. "@0.6.0", { package = name }, keep, name .. "-other" },
      plugin = { { package = name .. "@0.6.0" }, "other" },
      agents = { custom = { mode = "primary" } },
    }
    h.write(config, { vim.json.encode(original) })
    vim.uv.fs_chmod(config, 416) -- 0640: preserve the existing permissions.
    local before = read()
    lib.eq(1, run(true).code)
    lib.eq(before, read())
    local removed = run(false)
    lib.eq(0, removed.code, removed.stderr)
    original.plugins = { keep, name .. "-other" }
    original.plugin = { "other" }
    lib.eq(original, vim.json.decode(read()))
    lib.eq(416, vim.uv.fs_stat(config).mode % 512)
    lib.eq(0, run(true).code)
    before = read()
    lib.eq(0, run(false).code)
    lib.eq(before, read())
    h.write(config, { "invalid JSON" })
    lib.eq(1, run(true).code)
    lib.eq(false, run(false).code == 0)
    lib.eq("invalid JSON", read())
    h.write(dir .. "/opencode/opencode.jsonc", { "// preserve comments", "{}" })
    lib.eq(1, run(false).code)
    lib.eq(
      "// preserve comments\n{}",
      table.concat(vim.fn.readfile(dir .. "/opencode/opencode.jsonc"), "\n")
    )
  end
)
