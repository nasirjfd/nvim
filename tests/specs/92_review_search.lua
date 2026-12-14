local lib = require("lib")
local h = require("support")

lib.test(
  "Cmd+Shift+J searches a gr review's files and opens the match inside the review",
  function()
    local dir = h.repo({ ["a.txt"] = { "base" }, ["b.txt"] = { "one", "two" } })
    h.git(dir, "branch", "master")
    h.git(dir, "checkout", "-qb", "feature")
    h.write(dir .. "/a.txt", { "changed" })
    h.write(dir .. "/b.txt", { "one", "two", "three", "needle on the branch" })
    h.git(dir, "commit", "-qam", "feature work")
    h.git(dir, "checkout", "-q", "master")
    local screen = h.nvim(dir)
    screen:exec("vim.cmd('CodeDiff graph')")
    h.wait(screen, function()
      return screen:exec([[
      local g = require('codediff.ui.graph').get()
      if not g or g.loading then return false end
      for line, commit in ipairs(g.commits) do
        if commit.subject == 'feature work' then
          _G.graph_tab = g.tabpage
          vim.api.nvim_set_current_win(g.winid)
          vim.api.nvim_win_set_cursor(g.winid, {line, 0})
          return true
        end
      end
    ]])
    end, "graph did not load")
    screen:input("gr")
    h.wait(screen, function()
      return screen:exec([[
      local tab = vim.api.nvim_get_current_tabpage()
      local panel = require('codediff.ui.lifecycle').get_panel_view(tab)
      local s = require('codediff.ui.lifecycle').get_session(tab)
      return tab ~= _G.graph_tab and panel and vim.api.nvim_get_current_win() == panel.winid
        and s and s.refresh and not s.refresh.loading and not s.refresh.running
        and s.stored_diff_result ~= nil and s.modified_win
        and vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(s.modified_win)):sub(-5) == 'a.txt'
        and #vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(s.modified_win), 0, -1, false) > 0
    ]])
    end, "gr did not open the review")
    screen:exec("_G.review_tab = vim.api.nvim_get_current_tabpage()")
    screen:input("<D-S-j>")

    h.wait(screen, function()
      return screen:exec("return vim.bo.filetype == 'snacks_picker_input' and vim.fn.mode() == 'i'")
    end, "Cmd+Shift+J did not open the search")
    screen:input("needle")
    h.wait(screen, function()
      return screen:exec([[
      local p = Snacks.picker.get()[1]
      local item = p and p:current()
      return item and item.path == 'b.txt' and #p:items() == 1
    ]])
    end, "the branch's text was not found")
    screen:input("<CR>")
    h.wait(screen, function()
      return screen:exec([[
      local tab = vim.api.nvim_get_current_tabpage()
      local s = require('codediff.ui.lifecycle').get_session(tab)
      return tab == _G.review_tab and s and vim.api.nvim_get_current_win() == s.modified_win
        and vim.api.nvim_buf_get_name(0):sub(-5) == 'b.txt'
        and vim.api.nvim_win_get_cursor(0)[1] == 4
        and vim.api.nvim_get_current_line() == 'needle on the branch'
    ]])
    end, "the match did not open in the review's diff at its line")
    lib.eq("master", vim.trim(h.git(dir, "branch", "--show-current")))
    screen:close()
  end
)
