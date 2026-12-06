-- An editable buffer over the body rows reserved by a review's comment box.
-- The Git snapshot and its line numbers remain untouched.
local M = {}
local api = vim.api

function M.config(draft)
  local anchor = draft.anchor
  if not anchor or not api.nvim_win_is_valid(anchor.win) then
    return
  end
  local row = vim.fn.screenpos(anchor.win, anchor.line, 1).row
  local info = vim.fn.getwininfo(anchor.win)[1]
  local top = info.winrow + (vim.wo[anchor.win].winbar ~= "" and 1 or 0)
  local bottom = info.winrow + api.nvim_win_get_height(anchor.win) - 1
  row = row > 0 and row + anchor.offset or 0
  if row < top or row > bottom then
    return
  end
  return {
    relative = "editor",
    row = row - 1,
    col = info.wincol + info.textoff + 1,
    width = anchor.width,
    height = math.min(draft.height, bottom - row + 1),
    zindex = 49,
  }
end

function M.place(draft)
  if not draft.win or not api.nvim_win_is_valid(draft.win) then
    return
  end
  local config = M.config(draft)
  config = config and vim.tbl_extend("force", config, { hide = false }) or { hide = true }
  if not vim.deep_equal(draft.config, config) then
    draft.config = config
    api.nvim_win_set_config(draft.win, config)
  end
end

function M.open(draft, body, submit, close)
  local config = M.config(draft)
  if not config then
    return false
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "gitlab-review-comment"
  local lines = vim.split(body, "\n", { plain = true })
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  draft.buf = buf
  draft.config = vim.tbl_extend("force", config, { hide = false })
  draft.win = api.nvim_open_win(
    buf,
    true,
    vim.tbl_extend("force", config, {
      style = "minimal",
      border = "none",
    })
  )
  vim.wo[draft.win].wrap = true
  vim.wo[draft.win].winhighlight = "Normal:NormalFloat,NormalFloat:NormalFloat"
  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(close)
    end,
  })
  vim.keymap.set({ "n", "i" }, "<C-CR>", function()
    submit(vim.trim(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")))
  end, { buffer = buf, desc = "Submit GitLab comment", nowait = true })
  vim.keymap.set(
    { "n", "i" },
    "<Esc>",
    close,
    { buffer = buf, desc = "Cancel comment", nowait = true }
  )
  vim.keymap.set("n", "q", close, { buffer = buf, desc = "Cancel comment", nowait = true })
  api.nvim_win_set_cursor(draft.win, { #lines, #lines[#lines] })
  vim.cmd.startinsert({ bang = true })
  return true
end

return M
