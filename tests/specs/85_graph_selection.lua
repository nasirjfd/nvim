local lib = require("lib")
local h = require("support")

lib.test("commit file selection uses the graph's blue row highlight", function()
  local dir = h.repo({ ["a-selected-file.txt"] = { "one" }, ["second-file.txt"] = { "two" } })
  local screen = h.nvim(dir, 180, 45)
  screen:exec("vim.cmd('CodeDiff graph')")
  h.wait(screen, function()
    return screen:exec([[
      local g = require('codediff.ui.graph').get()
      return g and g.details and next(g.details.files or {}) ~= nil
    ]])
  end, "commit files did not load")
  screen:input("<CR>")
  h.wait(screen, function()
    return screen:exec("return vim.bo.filetype == 'codediff-graph-details'")
  end, "commit file list did not get focus")

  local function selected_row_matches()
    local expected = screen:exec([[
      return vim.api.nvim_get_hl(0, {name='CodeDiffGraphCursorLine', link=false}).bg
    ]])
    lib.ok(expected ~= nil, "graph selection must have a background")
    h.wait(screen, function()
      screen:flush()
      local row, col = h.find_on_screen(screen, "a-selected-file.txt")
      return row ~= nil and screen:highlight(row, col).background == expected
    end, "commit file selection does not match the graph's blue highlight")
  end
  selected_row_matches()
  screen:exec("vim.cmd('colorscheme jb')")
  selected_row_matches()
  -- Recreating the panel must retain the same window-local selection mapping.
  screen:exec([[
    local g = require('codediff.ui.graph').get()
    local details = require('codediff.ui.graph.details')
    details.toggle(g)
    details.toggle(g)
    details.focus(g)
  ]])
  selected_row_matches()
  screen:close()
end)
