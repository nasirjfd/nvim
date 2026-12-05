local lib = require("lib")
local h = require("support")

lib.test("gr opens the review file list and Esc returns to the selected commit", function()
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
  local function at_file_list()
    return screen:exec([[
      local tab = vim.api.nvim_get_current_tabpage()
      local session = require('codediff.ui.lifecycle').get_session(tab)
      return session and session.back and session.panel.view and session.stored_diff_result ~= nil
        and vim.api.nvim_get_current_win() == session.panel.view.winid
        and #session.panel.data.status_result.unstaged == 2
    ]])
  end
  local function check_commit()
    h.wait(screen, function()
      return screen:exec([[
      local graph = require('codediff.ui.graph').get(_G.review_origin)
      if not graph or vim.api.nvim_get_current_win() ~= graph.winid then return false end
      local line = vim.api.nvim_win_get_cursor(graph.winid)[1]
      return graph.commits[line].subject == 'review from here'
    ]])
    end, "Esc did not return to the older commit")
  end

  screen:input("gr")
  h.wait(screen, at_file_list, "gr did not focus the review file list with both changes")
  lib.eq("master", vim.trim(h.git(dir, "branch", "--show-current")))
  screen:input("<Esc>")
  check_commit()

  screen:input("gr")
  h.wait(screen, at_file_list, "gr did not reopen the review file list")
  screen:input("<CR>")
  h.wait(screen, function()
    return screen:exec([[
      local session = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
      return session and vim.api.nvim_get_current_win() == session.modified_win
    ]])
  end, "Enter did not focus the file diff")
  screen:input("<Esc>")
  h.wait(screen, at_file_list, "Esc from the file diff did not go to the list first")
  screen:input("<Esc>")
  check_commit()

  screen:input("gr")
  h.wait(screen, at_file_list, "gr did not reopen the review file list")
  screen:input("<C-Esc>")
  check_commit()
  screen:close()
end)
