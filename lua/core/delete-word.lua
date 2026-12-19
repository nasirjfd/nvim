-- Option+Backspace in text fields (prompts, pickers, the ggc boxes): delete the word before the
-- cursor, like macOS. Ghostty sends it as Ctrl+W (ghostty/config); terminals without that keybind
-- send <M-BS> or a split <Esc><BS>. Snacks maps Ctrl+W in its prompt and picker to an expression
-- returning <C-S-W>, which Neovim 0.12 does not treat as Ctrl+W: nothing was deleted. This one
-- edits the text directly. Spec: tests/specs/97_option_backspace.lua.
local M = {}
local api = vim.api

local function class(char)
  if char:match("^%s$") then
    return "space"
  end
  return vim.fn.match(char, "\\k") >= 0 and "word" or "punctuation"
end

--- Byte column where the word before `col` starts (spaces before the cursor go with it).
function M.start(line, col)
  local chars = vim.fn.split(line:sub(1, col), "\\zs")
  local i = #chars
  while i > 0 and class(chars[i]) == "space" do
    i = i - 1
  end
  if i > 0 then
    local kind = class(chars[i])
    while i > 0 and class(chars[i]) == kind do
      i = i - 1
    end
  end
  return #table.concat(chars, "", 1, i)
end

function M.delete()
  local row, col = unpack(api.nvim_win_get_cursor(0))
  if col == 0 then
    return
  end
  local first = M.start(api.nvim_get_current_line(), col)
  api.nvim_buf_set_text(0, row - 1, first, row - 1, col, {})
  api.nvim_win_set_cursor(0, { row, first })
end

return M
