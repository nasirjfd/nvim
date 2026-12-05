local lib = require("lib")
local h = require("support")

lib.test("OpenCode installs Sol–Luna on Build without changing other agents", function()
  local dir = h.tmpdir()
  local config = dir .. "/opencode/opencode.json"
  local function install()
    local result = vim
      .system({ "zsh", "opencode/install.sh" }, {
        env = { XDG_CONFIG_HOME = dir },
        text = true,
      })
      :wait(5000)
    lib.eq(0, result.code, result.stderr)
    return vim.json.decode(table.concat(vim.fn.readfile(config), "\n"))
  end

  local fresh = install()
  lib.eq("build", fresh.default_agent)
  lib.eq("openai/gpt-6.1-sol", fresh.agents.build.model)
  lib.eq({
    { action = "external_directory", resource = "*", effect = "allow" },
    { action = "subagent", resource = "*", effect = "deny" },
    { action = "subagent", resource = "luna-worker", effect = "allow" },
  }, fresh.agents.build.permissions)
  lib.eq("openai/gpt-6-luna#high", fresh.agents["luna-worker"].model)
  lib.eq(
    { action = "*", resource = "*", effect = "deny" },
    fresh.agents["luna-worker"].permissions[1]
  )

  local custom = { action = "shell", resource = "git push *", effect = "ask" }
  local other = { mode = "primary", description = "Unrelated agent" }
  local existing = {
    default_agent = "plan",
    model = "openai/gpt-6.2-sol",
    agents = {
      build = { color = "#336699", permissions = { custom } },
      ["sol-deepseek"] = other,
    },
  }
  h.write(config, { vim.json.encode(existing) })
  local merged = install()
  lib.eq("build", merged.default_agent)
  lib.eq("openai/gpt-6.2-sol", merged.model)
  lib.eq(other, merged.agents["sol-deepseek"])
  lib.eq(
    vim.tbl_extend("force", fresh.agents.build, {
      color = "#336699",
      permissions = vim.list_extend({ custom }, fresh.agents.build.permissions),
    }),
    merged.agents.build
  )
  lib.eq(merged, install())
end)
