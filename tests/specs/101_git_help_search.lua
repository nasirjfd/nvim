-- The Git pane's ? page (multi-repo-code-diff keymap_help) can be searched: / focuses the search box on
-- its top row, the page keeps only the matching shortcuts while typing, Enter goes back to the
-- filtered page, Esc closes.
local lib = require("lib")
local h = require("support")

local function git_pane(dir)
  local screen = h.nvim(dir)
  screen:exec("vim.cmd('CodeDiff scm')")
  h.wait(screen, function()
    return screen:exec([[
      local p = require('codediff.ui.lifecycle').get_panel_view(vim.api.nvim_get_current_tabpage())
      if not p or not p.tree or not (p.winid and vim.api.nvim_win_is_valid(p.winid)) then return false end
      vim.api.nvim_set_current_win(p.winid)
      return true
    ]])
  end, "the Git pane did not open")
  -- the first diff loads by stepping through the windows: the help would close on that focus change
  h.wait(screen, function()
    return h.find_on_screen(screen, "Hunk 1 of 1") ~= nil
      and screen:exec("return vim.bo.filetype") == "codediff-explorer"
  end, "the first diff did not load")
  return screen
end

lib.test(
  "git help search: / filters the ? page while typing, Enter keeps the filter, Esc closes",
  function()
    local dir = h.repo({ ["a.txt"] = { "before" } })
    h.write(dir .. "/a.txt", { "after" })
    local screen = git_pane(dir)
    screen:input("?")
    h.wait(screen, function()
      return h.find_on_screen(screen, "G I T   S H O R T C U T S") ~= nil
        and h.find_on_screen(screen, "Press / to search") ~= nil
    end, "? did not open the shortcuts page with its search box")
    lib.ok(
      h.find_on_screen(screen, "New branch, stage all, commit") ~= nil,
      "ggc is on the full page"
    )

    screen:input("/")
    h.wait(screen, function()
      return h.find_on_screen(screen, "Type to filter the shortcuts") ~= nil
    end, "/ did not focus the search box")
    screen:input("merge req")
    h.wait(screen, function()
      return h.find_on_screen(screen, "Open Merge Requests in Browser") ~= nil
        and h.find_on_screen(screen, "New branch, stage all, commit") == nil
    end, "typing did not narrow the page to the matching shortcuts")

    screen:input("<CR>")
    h.wait(screen, function()
      return screen:exec("return vim.bo.filetype") == "codediff-help"
        and screen:exec("return vim.fn.mode()") == "n"
    end, "Enter did not go back to the page")
    lib.ok(
      h.find_on_screen(screen, "New branch, stage all, commit") == nil,
      "the page stays filtered after Enter"
    )

    screen:input("/<C-u>zzqq")
    h.wait(screen, function()
      return h.find_on_screen(screen, "No shortcut matches") ~= nil
    end, "no message when nothing matches")

    screen:input("<Esc>")
    h.wait(screen, function()
      return h.find_on_screen(screen, "G I T   S H O R T C U T S") == nil
    end, "Esc in the search box did not close the page")
    lib.eq("n", screen:exec("return vim.fn.mode()"), "back in normal mode")
    screen:close()
  end
)
