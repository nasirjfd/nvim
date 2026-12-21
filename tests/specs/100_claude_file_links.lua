local lib = require("lib")

local function node()
  local found = vim.fn.exepath("node")
  if found == "" then
    local installed = vim.fn.glob(vim.fn.expand("~/.nvm/versions/node/*/bin/node"), false, true)
    found = installed[#installed]
  end
  lib.ok(found ~= nil and found ~= "", "Node.js is required for the Claude link tests")
  return found
end

lib.test("Claude file links pick the Neovim pane of Claude's own herdr tab", function()
  local result = vim
    .system({ node(), "--test", "claude-links/open-in-nvim.test.mjs" }, { text = true })
    :wait(60000)
  lib.eq(0, result.code, (result.stdout or "") .. (result.stderr or ""))
end)

lib.test("Claude output gets nvimopen links for files and project-relative paths", function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/lua", "p")
  vim.fn.writefile({ "x" }, dir .. "/lua/here.lua")
  local fake = dir .. "/claude"
  vim.fn.writefile({
    "#!/bin/sh",
    'printf "lua/here.lua:5 and src/Pkg/A.php:155 and /nope/x.txt\\n"',
  }, fake)
  vim.fn.setfperm(fake, "rwx------")
  -- The wrapper needs a terminal: script(1) gives it one.
  local result = vim
    .system({ "script", "-q", "/dev/null", vim.fn.getcwd() .. "/claude-links/claude-nvim.py" }, {
      cwd = dir,
      env = { CLAUDE_REAL = fake, HERDR_PANE_ID = "w:p4" },
      text = true,
    })
    :wait(20000)
  local out = result.stdout or ""
  local real = vim.uv.fs_realpath(dir)
  lib.ok(
    out:find(
      "nvimopen://open?path=" .. real .. "/lua/here.lua&line=5&col=1&pane=w%3Ap4\27\\",
      1,
      true
    ),
    out
  )
  lib.ok(out:find("path=src/Pkg/A.php&line=155&col=1&pane=w%3Ap4&root=" .. real, 1, true), out)
  lib.ok(not out:find("path=/nope", 1, true), out)
end)
