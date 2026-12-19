-- Option+Backspace deletes the previous word in every text field: prompts, pickers, the ggc boxes.
-- Ghostty sends it as Ctrl+W (ghostty/config); other terminals as <M-BS> or a split <Esc> + <BS>.
-- Snacks' own Ctrl+W (an expression returning <C-S-W>) deleted nothing (core/delete-word.lua).
local lib = require("lib")
local h = require("support")

local OPENERS = {
  prompt = [[vim.ui.input({ prompt = 'Name' }, function(v) _G.answer = v end)]],
  files = [[Snacks.picker.files()]],
  grep = [[Snacks.picker.grep()]],
  ggc = [[require('core.git-branch-commit').open()]],
}

local function open(opener)
  local dir = h.repo({ ["a.txt"] = { "a" } })
  local screen = h.nvim(dir)
  local start = screen:exec("return vim.api.nvim_get_current_buf()")
  screen:exec(OPENERS[opener])
  h.wait(screen, function()
    return screen:exec(
      "return vim.fn.mode() == 'i' and vim.api.nvim_get_current_buf() ~= ...",
      { start }
    )
  end, opener .. " did not open in insert mode")
  if opener == "ggc" then
    screen:input("<Tab>") -- the message box: the branch box turns spaces into dashes
    h.wait(screen, function()
      return screen:exec([[
        local s = require('core.git-branch-commit').state()
        return s and vim.api.nvim_get_current_buf() == s.message_buf
      ]])
    end, "Tab did not move to the message box")
  end
  local buf = screen:exec("return vim.api.nvim_get_current_buf()")
  screen:input("foo bar baz")
  h.wait(screen, function()
    return screen:exec("return vim.api.nvim_get_current_line() == 'foo bar baz'")
  end, "typing in " .. opener .. " failed")
  return screen, buf
end

local function expect(screen, buf, line, what)
  h.wait(screen, function()
    return screen:exec(
      [[
      local buf, line = ...
      return vim.api.nvim_get_current_buf() == buf and vim.fn.mode() == 'i'
        and vim.api.nvim_get_current_line() == line
    ]],
      { buf, line }
    )
  end, what .. ": expected " .. vim.inspect(line))
end

for _, opener in ipairs({ "prompt", "files", "grep", "ggc" }) do
  lib.test("Option+Backspace deletes the previous word in " .. opener, function()
    local screen, buf = open(opener)
    screen:input("<C-w>")
    expect(screen, buf, "foo bar ", "Ctrl+W (Ghostty's Option+Backspace)")
    screen:input("<M-BS>")
    expect(screen, buf, "foo ", "<M-BS>")
    if opener ~= "ggc" then
      -- split by a terminal relay: Escape, then Backspace a moment later. The field stays open.
      screen:input("bar")
      expect(screen, buf, "foo bar", "typing again")
      screen:exec("vim.defer_fn(function() vim.api.nvim_input('<BS>') end, 30)")
      screen:input("<Esc>")
      expect(screen, buf, "foo ", "split <Esc><BS>")
    end
    screen:close()
  end)
end

-- The commit message prompt opens with the branch's last message selected (core/input-select.lua):
-- one Option+Backspace (or Backspace, Delete) removes all of it, not just its last word.
for _, key in ipairs({ "<C-w>", "<M-BS>", "<BS>", "<Del>" }) do
  lib.test("a prompt's preselected text is cleared at once by " .. key, function()
    local screen = h.nvim(h.tmpdir())
    screen:exec(
      [[vim.ui.input({ prompt = 'Msg', default = 'last commit message' }, function(v) _G.answer = v end)]]
    )
    h.wait(screen, function()
      return screen:exec(
        "return vim.bo.filetype == 'snacks_input' and vim.fn.mode() == 'i' and vim.b.input_default_selection"
      )
    end, "the prompt did not open with its text selected")
    screen:input(key)
    h.wait(screen, function()
      return screen:exec("return vim.api.nvim_get_current_line() == '' and vim.fn.mode() == 'i'")
    end, key .. " did not clear the selected text")
    screen:input("new text<CR>")
    h.wait(screen, function()
      return screen:exec("return _G.answer == 'new text'")
    end, "the new text was not submitted")
    screen:close()
  end)
end
