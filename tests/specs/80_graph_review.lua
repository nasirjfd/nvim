local lib = require("lib")
local h = require("support")

lib.test("gr reviews a whole branch and Ctrl+Esc returns to the selected commit", function()
  local dir = h.repo({ ["a.txt"] = { "base" } })
  h.git(dir, "branch", "master")
  h.git(dir, "checkout", "-qb", "feature")
  h.write(dir .. "/a.txt", { "first change" })
  h.git(dir, "commit", "-qam", "review from here")
  h.write(dir .. "/b.txt", { "second change" })
  h.git(dir, "add", ".")
  h.git(dir, "commit", "-qm", "later change")
  h.git(dir, "checkout", "-q", "master")

  local screen = h.nvim(dir)
  screen:exec("vim.cmd('CodeDiff graph')")
  h.wait(screen, function()
    return screen:exec([[
      local graph = require('codediff.ui.graph').get()
      if not graph or graph.loading then return false end
      for line, commit in ipairs(graph.commits) do
        if commit.subject == 'review from here' then
          _G.review_origin = graph.tabpage
          vim.api.nvim_set_current_win(graph.winid)
          vim.api.nvim_win_set_cursor(graph.winid, {line, 0})
          return true
        end
      end
      return false
    ]])
  end, "the older feature commit did not load")
  screen:input("gr")
  h.wait(screen, function()
    return screen:exec([[
      local session = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
      return session and session.back and session.panel and session.stored_diff_result ~= nil
        and #session.panel.data.status_result.unstaged == 2
    ]])
  end, "gr did not open a review with both changes")
  lib.eq("master", vim.trim(h.git(dir, "branch", "--show-current")))
  screen:input("<C-Esc>")
  h.wait(screen, function()
    return screen:exec([[
      local graph = require('codediff.ui.graph').get(_G.review_origin)
      if not graph or vim.api.nvim_get_current_win() ~= graph.winid then return false end
      local line = vim.api.nvim_win_get_cursor(graph.winid)[1]
      return graph.commits[line].subject == 'review from here'
    ]])
  end, "Ctrl+Esc did not return to the older commit")
  screen:close()
end)
