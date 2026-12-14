local lib = require("lib")
local h = require("support")

lib.test(
  "Cmd+L sends the Git graph project and the selected row's branch through the normal Claude handoff",
  function()
    local dir = h.repo({ ["a.txt"] = { "base" } })
    h.git(dir, "checkout", "-qb", "feat/other")
    h.git(dir, "commit", "-q", "--allow-empty", "-m", "other work")
    h.git(dir, "checkout", "-qb", "feat/current", "HEAD~1")
    h.git(dir, "commit", "-q", "--allow-empty", "-m", "current work")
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
    vim.cmd('CodeDiff graph')
  ]])
    h.wait(screen, function()
      return screen:exec([[
      local g = require('codediff.ui.graph').get()
      return g and not g.loading and #g.commits > 0
    ]])
    end, "graph did not load")
    local project = vim.fn.fnamemodify(dir, ":t")
    screen:exec([[
    local g = require('codediff.ui.graph').get()
    for line, commit in ipairs(g.commits) do
      if commit.subject == 'current work' then
        vim.api.nvim_set_current_win(g.winid)
        vim.api.nvim_win_set_cursor(g.winid, {line, 0})
      end
    end
  ]])
    screen:input("<D-l>")
    h.wait(screen, function()
      return screen:exec("return _G.sent_reference ~= nil")
    end, "Cmd+L did not use the Claude handoff")
    lib.eq(project .. "->branch:feat/current ", screen:exec("return _G.sent_reference"))

    -- The selected row's branch, not the checked-out one.
    screen:exec([[
    local g = require('codediff.ui.graph').get()
    for line, commit in ipairs(g.commits) do
      if commit.subject == 'other work' then
        vim.api.nvim_set_current_win(g.winid)
        vim.api.nvim_win_set_cursor(g.winid, {line, 0})
      end
    end
    _G.sent_reference = nil
  ]])
    screen:input("<D-l>")
    h.wait(screen, function()
      return screen:exec("return _G.sent_reference ~= nil")
    end, "selected row's branch was not sent")
    lib.eq(project .. "->branch:feat/other ", screen:exec("return _G.sent_reference"))
    screen:exec([[
    vim.cmd('tabnew a.txt')
  ]])
    lib.eq("@a.txt#L1", screen:exec("return require('core.herdr-ref').reference(1, 1)"))
    screen:close()
  end
)

lib.test(
  "gl in the Git graph asks for a merge review; Cmd+L in its gr review names the branch",
  function()
    local dir = h.repo({ ["a.txt"] = { "base" } })
    h.git(dir, "branch", "master")
    h.git(dir, "checkout", "-qb", "feature")
    h.write(dir .. "/a.txt", { "changed" })
    h.git(dir, "commit", "-qam", "feature work")
    h.git(dir, "checkout", "-q", "master")
    h.git(dir, "update-ref", "refs/remotes/origin/master", "master")
    h.git(dir, "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/master")
    local screen = h.nvim(dir)
    screen:exec([[
    vim.env.HERDR_PANE_ID = 'test-pane'
    _G.handoffs = {}
    local system = vim.system
    vim.system = function(cmd, opts, callback)
      if cmd[1]:match('/send%-ref%.sh$') then
        table.insert(_G.handoffs, cmd[2])
        callback({code=0, stdout='', stderr=''})
        return {}
      end
      return system(cmd, opts, callback)
    end
    vim.cmd('CodeDiff graph')
  ]])
    h.wait(screen, function()
      return screen:exec([[
      local g = require('codediff.ui.graph').get()
      if not g or g.loading then return false end
      for line, commit in ipairs(g.commits) do
        if commit.subject == 'feature work' then
          vim.api.nvim_set_current_win(g.winid)
          vim.api.nvim_win_set_cursor(g.winid, {line, 0})
          return true
        end
      end
    ]])
    end, "graph did not load")
    local project = vim.fn.fnamemodify(dir, ":t")
    screen:input("gl")
    h.wait(screen, function()
      return screen:exec("return #_G.handoffs == 1")
    end, "gl did not send the review prompt")

    screen:input("gr")
    h.wait(screen, function()
      return screen:exec([[
      local tab = vim.api.nvim_get_current_tabpage()
      local s = require('codediff.ui.lifecycle').get_session(tab)
      local panel = require('codediff.ui.lifecycle').get_panel_view(tab)
      if not (s and panel and vim.api.nvim_get_current_win() == panel.winid) then return false end
      for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
        if line:find('a.txt', 1, true) then
          vim.api.nvim_win_set_cursor(0, { i, 0 })
          return true
        end
      end
    ]])
    end, "gr did not open the review file list")
    screen:input("<D-l>")
    h.wait(screen, function()
      return screen:exec("return #_G.handoffs == 2")
    end, "Cmd+L on the review file list sent nothing")
    screen:input("<CR>")
    h.wait(screen, function()
      return screen:exec([[
      local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
      return s and vim.api.nvim_get_current_win() == s.modified_win
    ]])
    end, "Enter did not open the diff")
    screen:input("<D-l>")
    h.wait(screen, function()
      return screen:exec("return #_G.handoffs == 3")
    end, "Cmd+L in the review diff sent nothing")
    lib.eq({
      ('Review merging branch "feature" into "origin/master" (project "%s"). '):format(project),
      "@a.txt (on branch feature) ",
      "@a.txt#L1 (on branch feature) ",
    }, screen:exec("return _G.handoffs"))
    screen:close()
  end
)
