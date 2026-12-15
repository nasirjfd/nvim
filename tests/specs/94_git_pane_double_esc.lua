local lib = require("lib")
local h = require("support")

local HINT = "Press Esc again to leave the Git pane"

local function hint_visible(screen)
  return screen:exec(
    [[
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local cfg = vim.api.nvim_win_get_config(win)
      if cfg.relative == 'editor' and cfg.focusable == false then
        local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), '\n')
        if text:find(..., 1, true) then
          -- top middle of the screen, not the bottom
          local pos = vim.api.nvim_win_get_position(win)
          local width = vim.api.nvim_win_get_width(win)
          local middle = math.abs(pos[2] + width / 2 - vim.o.columns / 2) <= 2
          return pos[1] <= 1 and middle
        end
      end
    end
    return false
  ]],
    { HINT }
  )
end

local function open_git(screen)
  screen:exec("vim.cmd('edit a.txt'); _G.origin_tab = vim.api.nvim_get_current_tabpage()")
  screen:exec("vim.cmd('CodeDiff scm')")
  h.wait(screen, function()
    return screen:exec([[
      return vim.bo.filetype == 'codediff-explorer'
        and vim.api.nvim_get_current_tabpage() ~= _G.origin_tab
        and vim.fn.maparg('<Esc>', 'n', false, true).desc == 'Leave the Git pane (press twice)'
    ]])
  end, "Git pane did not load")
  return screen:exec("return vim.api.nvim_get_current_tabpage()")
end

lib.test(
  "Esc twice in the Git pane goes back to the tab before it, with a hint after the first",
  function()
    local dir = h.repo({ ["a.txt"] = { "one" } })
    h.write(dir .. "/a.txt", { "changed" })
    local screen = h.nvim(dir)
    local git_tab = open_git(screen)

    screen:input("<Esc>")
    h.wait(screen, function()
      return hint_visible(screen)
    end, "the first Esc did not show the press-again hint")
    lib.eq(
      git_tab,
      screen:exec("return vim.api.nvim_get_current_tabpage()"),
      "one Esc left the pane"
    )

    screen:input("<Esc>")
    h.wait(screen, function()
      return screen:exec("return vim.api.nvim_get_current_tabpage() == _G.origin_tab")
    end, "the second Esc did not go back to the tab before the Git pane")
    lib.eq("a.txt", screen:exec("return vim.fn.expand('%:t')"))
    lib.eq(
      true,
      screen:exec("return vim.api.nvim_tabpage_is_valid(...)", { git_tab }),
      "the Git tab was closed"
    )
    screen:close()
  end
)

lib.test("Another key between the two Escs starts the count over", function()
  local dir = h.repo({ ["a.txt"] = { "one" } })
  h.write(dir .. "/a.txt", { "changed" })
  local screen = h.nvim(dir)
  local git_tab = open_git(screen)

  screen:input("<Esc>")
  h.wait(screen, function()
    return hint_visible(screen)
  end, "the first Esc did not show the press-again hint")
  screen:input("j")
  h.wait(screen, function()
    return not hint_visible(screen)
  end, "another key did not close the hint")
  screen:input("<Esc>")
  h.wait(screen, function()
    return hint_visible(screen)
  end, "the Esc after another key did not show the hint again")
  lib.eq(
    git_tab,
    screen:exec("return vim.api.nvim_get_current_tabpage()"),
    "Esc, j, Esc left the pane"
  )
  screen:close()
end)
