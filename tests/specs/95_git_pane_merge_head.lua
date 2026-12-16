local lib = require("lib")
local h = require("support")

lib.test("M in the Git pane asks the agent to fetch the project head and merge it", function()
  local origin = h.repo({ ["a.txt"] = { "one" } })
  local dir = h.tmpdir() .. "/clone"
  h.git(vim.fs.dirname(dir), "clone", "-q", origin, dir)
  h.git(dir, "switch", "-qc", "feat/x")
  h.write(dir .. "/a.txt", { "changed" })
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
    vim.cmd('CodeDiff scm')
  ]])

  local function focus_row(kind)
    h.wait(screen, function()
      return screen:exec(
        [[
        local kind = ...
        local lifecycle = require('codediff.ui.lifecycle')
        local tab = vim.api.nvim_get_current_tabpage()
        local p, s = lifecycle.get_panel_view(tab), lifecycle.get_session(tab)
        if not p or not p.tree or not s or p.awaiting_initial
            or (s.refresh and (s.refresh.loading or s.refresh.running)) then return false end
        for line = 1, vim.api.nvim_buf_line_count(p.bufnr) do
          local node = p.tree:get_node(line)
          local data = node and node.data
          if data and (data.type or 'file') == kind and (kind ~= 'file' or data.path == 'a.txt')
              and (kind ~= 'repository' or data.branch) then
            vim.api.nvim_set_current_win(p.winid)
            vim.cmd.normal({ args = { line .. 'G' }, bang = true })
            return true
          end
        end
        return false
      ]],
        { kind }
      )
    end, "Git pane did not show a " .. kind .. " row")
  end

  local expected = (
    'Fetch branch "main" from origin and merge it into the current branch '
    .. '"feat/x" (project "clone", %s). '
  ):format(vim.fn.fnamemodify(dir, ":~"))
  for _, kind in ipairs({ "repository", "file" }) do
    focus_row(kind)
    screen:exec("_G.sent_reference = nil")
    screen:input("M")
    h.wait(screen, function()
      return screen:exec("return _G.sent_reference ~= nil")
    end, "M did not send the merge prompt from the " .. kind .. " row")
    lib.eq(expected, screen:exec("return _G.sent_reference"))
  end
  screen:close()
end)
