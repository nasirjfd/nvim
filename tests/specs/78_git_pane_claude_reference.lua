local lib = require("lib")
local h = require("support")

lib.test("Cmd+L sends the Git pane project, file, or selected lines", function()
  local dir = h.repo({ [".gitignore"] = { "packages/" } })
  local nested = dir .. "/packages/pkg"
  vim.fn.mkdir(nested, "p")
  h.git(nested, "init", "-qb", "feat/nested")
  h.write(nested .. "/a.txt", { "one", "two", "three", "four" })
  h.git(nested, "add", ".")
  h.git(nested, "commit", "-qm", "base")
  h.write(nested .. "/a.txt", { "one", "changed", "three", "four" })
  local screen = h.nvim(dir)
  screen:exec([[
    vim.env.HERDR_PANE_ID = 'test-pane'
    local system = vim.system
    vim.system = function(cmd, opts, callback)
      if cmd[1]:match('/send%-ref%.sh$') then
        _G.sent_reference = cmd[2]
        callback({code=0, stdout='', stderr=''})
        return {}
      end
      return system(cmd, opts, callback)
    end
    vim.cmd('edit .gitignore')
    vim.cmd('CodeDiff scm')
  ]])

  local function focus_row(kind, field, value)
    h.wait(screen, function()
      return screen:exec(
        [[
        local kind, field, value = ...
        local lifecycle = require('codediff.ui.lifecycle')
        local tab = vim.api.nvim_get_current_tabpage()
        local p, s = lifecycle.get_panel_view(tab), lifecycle.get_session(tab)
        if not p or not p.tree or not s or p.awaiting_initial
            or (s.refresh and (s.refresh.loading or s.refresh.running)) then return false end
        for line = 1, vim.api.nvim_buf_line_count(p.bufnr) do
          local node = p.tree:get_node(line)
          local data = node and node.data
          if data and (data.type or 'file') == kind and data[field] == value
              and (kind ~= 'repository' or data.branch) then
            vim.api.nvim_set_current_win(p.winid)
            vim.cmd.normal({ args = { line .. 'G' }, bang = true })
            return true
          end
        end
        return false
      ]],
        { kind, field, value }
      )
    end, "Git pane did not show " .. value)
  end

  local function send(keys, expected)
    screen:exec("_G.sent_reference = nil")
    screen:input(keys .. "<D-l>")
    h.wait(screen, function()
      return screen:exec("return _G.sent_reference ~= nil")
    end, "Cmd+L did not send " .. expected)
    lib.eq(expected .. " ", screen:exec("return _G.sent_reference"))
  end

  focus_row("repository", "git_root", nested)
  send("", "pkg->branch:feat/nested")

  focus_row("file", "path", "a.txt")
  local file = "@packages/pkg/a.txt"
  send("", file)
  screen:input("<CR>")
  h.wait(screen, function()
    return screen:exec([[
      local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
      return vim.api.nvim_get_current_win() == s.modified_win and vim.endswith(vim.api.nvim_buf_get_name(0), '/pkg/a.txt')
    ]])
  end, "Enter did not focus the working copy")
  send("2G", file .. "#L2")
  send("3GVk", file .. "#L2-3")
  h.wait(screen, function()
    return screen:exec([[
      local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
      if vim.fn.mode() ~= 'n' or not vim.api.nvim_win_is_valid(s.original_win) then return false end
      vim.api.nvim_set_current_win(s.original_win)
      return vim.startswith(vim.api.nvim_buf_get_name(0), 'codediff://')
    ]])
  end, "could not focus the original side of the diff")
  send("2G", file .. "#L2")
  screen:close()
end)
