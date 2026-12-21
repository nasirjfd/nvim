local lib = require("lib")
local h = require("support")

-- gd in a Git diff whose definition is not on disk: the declaration is looked up in the commit and
-- opened there (the commit's version of the file), never at a wrong place of the file on disk. When the
-- declaration is on disk unchanged, the file on disk opens instead.

local CALLS = "helper(); inner(); Thing::make();"

local function open_commit_diff(screen)
  screen:exec("vim.cmd('CodeDiff graph')")
  h.wait(screen, function()
    return screen:exec(
      [[local g = require('codediff.ui.graph').get(vim.api.nvim_get_current_tabpage()); return g and g.details and next(g.details.files or {}) ~= nil]]
    )
  end, "graph not ready")
  screen:input("<CR><CR>")
  h.wait(screen, function()
    return screen:exec([[
      local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
      return s and s.refresh and not s.refresh.loading and not s.refresh.running
        and vim.api.nvim_get_current_win() == s.modified_win and vim.api.nvim_win_get_cursor(0)[1] == 7
    ]])
  end, "commit diff did not settle on the first change")
  screen:exec([[
    _G.diff_tab = vim.api.nvim_get_current_tabpage()
    _G.diff_win = vim.api.nvim_get_current_win()
  ]])
end

local function where(screen)
  return vim.inspect(screen:exec([[
    return { name = vim.api.nvim_buf_get_name(0), line = vim.fn.line('.'), text = vim.fn.getline('.'),
      diff = vim.api.nvim_get_current_win() == _G.diff_win, msgs = vim.fn.execute('messages') }
  ]]))
end

local function gd_at(screen, col)
  screen:exec(
    "vim.api.nvim_set_current_win(_G.diff_win); vim.api.nvim_win_set_cursor(0, { 7, "
      .. col
      .. " })"
  )
  screen:input("gd")
end

lib.test("gd in a Git diff goes to a declaration that is only in the commit", function()
  local base = { "one", "function inner() {", "}", "four", "five", "six", "seven", "eight" }
  local dir = h.repo({
    ["a.txt"] = base,
    ["b.txt"] = { "x" },
    ["Thing.txt"] = { "class Thing", "function make() {", "}" },
    ["Other.txt"] = { "class Other", "", "function make() {", "}" },
  })
  local changed = vim.deepcopy(base)
  changed[7] = CALLS
  h.write(dir .. "/a.txt", changed)
  h.write(dir .. "/b.txt", { "x", "function helper() {", "}" })
  h.git(dir, "commit", "-qam", "change")
  -- on disk: inner() was renamed and b.txt is gone; the calls line is unchanged
  local disk = vim.deepcopy(changed)
  disk[2] = "function inner_renamed() {"
  h.write(dir .. "/a.txt", disk)
  os.remove(dir .. "/b.txt")

  local screen = h.nvim(dir)
  open_commit_diff(screen)

  -- a file that is not on disk: the commit's version of it
  gd_at(screen, 0)
  h.wait(screen, function()
    return screen:exec([[
      return vim.api.nvim_get_current_tabpage() ~= _G.diff_tab
        and vim.api.nvim_buf_get_name(0):match('^codediff://.*/b%.txt$') ~= nil
        and vim.fn.line('.') == 2 and vim.fn.getline('.') == 'function helper() {'
    ]])
  end, function()
    return "gd did not open b.txt of the commit: " .. where(screen)
  end)
  screen:input("<C-o>")
  h.wait(screen, function()
    return screen:exec("return vim.api.nvim_get_current_win() == _G.diff_win")
  end, function()
    return "Ctrl+O did not return to the diff: " .. where(screen)
  end)

  -- a declaration of this file that is not on disk: the diff pane itself moves to it
  gd_at(screen, 10)
  h.wait(screen, function()
    return screen:exec([[
      return vim.api.nvim_get_current_win() == _G.diff_win and vim.fn.line('.') == 2
        and vim.fn.getline('.') == 'function inner() {'
    ]])
  end, function()
    return "gd did not move to inner() in the diff: " .. where(screen)
  end)

  -- Class::name prefers the class's own file over other declarations of the name
  gd_at(screen, 26)
  h.wait(screen, function()
    return screen:exec([[
      return vim.fn.expand('%:t') == 'Thing.txt' and vim.bo.buftype == '' and vim.fn.line('.') == 2
    ]])
  end, function()
    return "gd did not open Thing.txt on disk: " .. where(screen)
  end)

  -- the line under the cursor differs from disk and b.txt is back on disk unchanged: the file on disk
  h.git(dir, "checkout", "--", "b.txt")
  disk[7] = "edited on disk"
  h.write(dir .. "/a.txt", disk)
  screen:exec("vim.cmd('silent! checktime')")
  gd_at(screen, 0)
  h.wait(screen, function()
    return screen:exec([[
      return vim.api.nvim_get_current_tabpage() ~= _G.diff_tab and vim.bo.buftype == ''
        and vim.fn.expand('%:t') == 'b.txt' and vim.fn.line('.') == 2
    ]])
  end, function()
    return "gd did not open b.txt on disk: " .. where(screen)
  end)
  screen:close()
end)

lib.test("declarations of a name are recognised, uses are not", function()
  local screen = h.nvim(h.repo({ ["a.txt"] = { "x" } }))
  local hits = screen:exec([[
    local out = {}
    for _, line in ipairs({
      'public function make(): void', 'function M.make()', 'local function make(x)',
      'class make', 'enum make: string', 'func (r *Repo) make() error', 'def make(self):',
      'private static $make = 1;', 'public const make = 2;', '    case make;',
      '$this->make();', 'make();', 'public function other($make)', '$make = 3;',
      'function remake()', 'class maker',
    }) do
      out[#out + 1] = require('core.git-jumps').declares(line, 'make')
    end
    return out
  ]])
  lib.eq({
    true,
    true,
    true,
    true,
    true,
    true,
    true,
    true,
    true,
    true,
    false,
    false,
    false,
    false,
    false,
    false,
  }, hits)
  screen:close()
end)
