-- Branch lists (the Git pane's C, <leader>gc) put the branch with the latest commit first, and a
-- search keeps that order: the newest match is on top even when an older branch matches better.
local lib = require("lib")
local h = require("support")

local function git(dir, date, ...)
  local result = vim
    .system(
      vim.list_extend(
        {
          "git",
          "-c",
          "user.name=T",
          "-c",
          "user.email=t@example.com",
          "-c",
          "commit.gpgsign=false",
          "-C",
          dir,
        },
        { ... }
      ),
      { text = true, env = date and { GIT_COMMITTER_DATE = date, GIT_AUTHOR_DATE = date } or nil }
    )
    :wait()
  assert(result.code == 0, result.stderr)
end

-- "sms" (old, the best text match) and a branch from three days ago that also contains "sms"
local function repo()
  local dir = h.repo({ ["a.txt"] = { "a" } })
  local recent = os.date("!%Y-%m-%dT%H:%M:%S", os.time() - 3 * 86400)
  for _, branch in ipairs({
    { "sms", "2020-01-01T00:00:00" },
    { "feat/core-1-send-the-otp-by-sms", recent },
  }) do
    git(dir, nil, "checkout", "-q", "-b", branch[1], "main")
    git(dir, branch[2], "commit", "-q", "--allow-empty", "-m", branch[1])
  end
  git(dir, nil, "checkout", "-q", "main")
  return dir
end

-- the rows of the open picker, top to bottom
local function rows(screen, field)
  return screen:exec(
    [[
    local picker = Snacks.picker.get()[1]
    if not picker then return {} end
    local out = {}
    for i = 1, picker.list:count() do
      local item = picker.list:get(i)
      out[#out + 1] = (item.item and item.item[...]) or item[...] or item.text
    end
    return out
  ]],
    { field }
  )
end

local function search_sms(screen, field, label)
  h.wait(screen, function()
    return #rows(screen, field) >= 3
  end, label .. ": the branch list did not open")
  screen:input("sms")
  h.wait(screen, function()
    local r = rows(screen, field)
    return #r == 2
  end, function()
    return label .. ": the search did not narrow the list: " .. vim.inspect(rows(screen, field))
  end)
  lib.eq(
    { "feat/core-1-send-the-otp-by-sms", "sms" },
    rows(screen, field),
    label .. ": the newest match is first"
  )
  screen:input("<Esc>")
end

lib.test("branch search order: the Git pane's C keeps the newest match first", function()
  local dir = repo()
  local screen = h.nvim(dir)
  screen:exec("vim.cmd('CodeDiff scm')")
  h.wait(screen, function()
    return h.find_on_screen(screen, "a.txt") ~= nil
      or screen:exec([[
      local p = require('codediff.ui.lifecycle').get_panel_view(vim.api.nvim_get_current_tabpage())
      if p and p.winid and vim.api.nvim_win_is_valid(p.winid) then vim.api.nvim_set_current_win(p.winid) return true end
      return false
    ]])
  end, "the Git pane did not open")
  screen:exec([[
    local p = require('codediff.ui.lifecycle').get_panel_view(vim.api.nvim_get_current_tabpage())
    vim.api.nvim_set_current_win(p.winid)
    -- the repository row: C works on the repository under the cursor
    vim.api.nvim_win_set_cursor(p.winid, { 1, 0 })
  ]])
  screen:input("C")
  search_sms(screen, "name", "C")
  screen:close()
end)

lib.test("branch search order: <leader>gc keeps the newest match first", function()
  local dir = repo()
  local screen = h.nvim(dir)
  screen:exec([[
    for _, map in ipairs(vim.api.nvim_get_keymap("n")) do
      if map.desc == "Checkout Branch" then map.callback() end
    end
  ]])
  search_sms(screen, "branch", "<leader>gc")
  screen:close()
end)
