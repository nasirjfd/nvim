local lib = require("lib")
local h = require("support")

lib.test("OpenCode Neovim plugin installs without touching other settings", function()
  local dir = h.tmpdir()
  local config = dir .. "/opencode/cli.json"
  h.write(config, { '{"theme":{"name":"catppuccin"},"plugins":["other-plugin"]}' })
  local before = vim.fn.readfile(config)
  local result = vim
    .system({ "zsh", "opencode/install-nvim.sh" }, { env = { XDG_CONFIG_HOME = dir }, text = true })
    :wait(5000)
  lib.eq(0, result.code, result.stderr)
  lib.eq(before, vim.fn.readfile(config))
  for _, file in ipairs({ "tui.ts", "references.mjs" }) do
    lib.eq(
      vim.fn.readfile("opencode/nvim-references/" .. file),
      vim.fn.readfile(dir .. "/opencode/plugins/nvim-references/" .. file)
    )
  end
end)

lib.test(
  "OpenCode Neovim bridge opens exact lines without replacing sidebar or losing edits",
  function()
    local dir = h.repo({ ["a.txt"] = { "one", "two", "three" }, ["b' | quit.txt"] = { "safe" } })
    local screen = h.nvim(dir)
    screen:exec([[
    vim.g.autosave = false
    vim.o.hidden = false
    vim.env.HERDR_PANE_ID = 'test-open-' .. vim.fn.getpid()
    vim.env.HERDR_SOCKET_PATH = '/test-herdr'
    require('core.herdr-open').setup()
    vim.cmd('edit a.txt')
    vim.api.nvim_buf_set_lines(0, 0, 1, false, {'unsaved'})
    _G.original = vim.api.nvim_get_current_buf()
    vim.cmd('vnew')
    vim.bo.buftype = 'nofile'
    _G.sidebar = vim.api.nvim_get_current_buf()
  ]])
    local pane = screen:exec("return vim.env.HERDR_PANE_ID")
    local node = vim.fn.exepath("node")
    if node == "" then
      local installed = vim.fn.glob(vim.fn.expand("~/.nvm/versions/node/*/bin/node"), false, true)
      node = installed[#installed]
    end
    local result = vim
      .system({
        node,
        "--input-type=module",
        "-e",
        [[import {sendToNeovim} from "./opencode/nvim-references/references.mjs";
        await sendToNeovim(JSON.parse(process.argv[1]), {pane_id: process.env.HERDR_TARGET});]],
        vim.json.encode({ path = dir .. "/b' | quit.txt", line = 500, column = 500 }),
      }, { env = { HERDR_SOCKET_PATH = "/test-herdr", HERDR_TARGET = pane }, text = true })
      :wait(15000)
    lib.eq(0, result.code, result.stderr)
    h.wait(screen, function()
      return screen:exec([[return vim.fn.expand('%:t') == "b' | quit.txt"]])
    end, "RPC did not open the selected file")
    lib.eq({ 1, 3 }, screen:exec("return vim.api.nvim_win_get_cursor(0)"))
    lib.eq(true, screen:exec("return vim.bo[_G.original].modified"))
    lib.eq("unsaved", screen:exec("return vim.api.nvim_buf_get_lines(_G.original,0,1,false)[1]"))
    lib.eq("nofile", screen:exec("return vim.bo[_G.sidebar].buftype"))
    lib.eq(
      false,
      screen:exec([[
    return require('core.herdr-open').open({pane='wrong',herdr='/test-herdr'}).ok
  ]])
    )
    lib.eq(
      true,
      screen:exec([[
      local setfperm = vim.fn.setfperm
      vim.fn.setfperm = function() return 0 end
      local ok, err = pcall(require('core.herdr-open').setup)
      vim.fn.setfperm = setfperm
      return not ok and tostring(err):find('private Neovim/herdr registry', 1, true) ~= nil
    ]])
    )
    screen:close()
  end
)

lib.test("OpenCode Neovim mouse clicks preserve web links and route files through RPC", function()
  local node = vim.fn.exepath("node")
  if node == "" then
    local installed = vim.fn.glob(vim.fn.expand("~/.nvm/versions/node/*/bin/node"), false, true)
    node = installed[#installed]
  end
  lib.ok(node ~= nil and node ~= "", "Node.js is required for the OpenCode plugin tests")
  local result = vim
    .system({ node, "--test", "opencode/nvim-references/references.test.mjs" }, { text = true })
    :wait(60000)
  lib.eq(0, result.code, (result.stdout or "") .. (result.stderr or ""))
end)
