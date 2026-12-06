-- A lasting, local guide. Only the public Application ID is entered here, never a token.
local M = {}

function M.open(host, actions)
  local api = vim.api
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local width = math.min(88, vim.o.columns - 4)
  local height = math.min(21, vim.o.lines - 4)
  local win = api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    style = "minimal",
    border = "rounded",
    title = " GitLab sign-in setup ",
    title_pos = "center",
  })
  vim.wo[win].wrap = true
  local ui = { busy = false }
  local status = "Create your own application (no administrator normally needed)."
  local function render()
    if not api.nvim_buf_is_valid(buf) then
      return
    end
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, {
      "Sign in to " .. host,
      "",
      status,
      "",
      "1. Press o to open your GitLab Applications page in the browser.",
      "   Add a new application with these settings:",
      "   Name: Neovim glab",
      "   Redirect URI: http://localhost:7171/auth/redirect",
      "   Confidential: OFF (uncheck it)",
      "   Scopes: openid, profile, read_user, write_repository, api",
      "2. Save the application and copy its Application ID (NOT its secret).",
      "3. Return here and press Enter to paste that public ID.",
      "   Neovim saves it for this host and continues browser authorization.",
      "",
      "If application creation is disabled, your GitLab policy needs another",
      "authentication method. No token or password belongs in this dialog.",
      "",
      "o  Open setup page     Enter / i  Enter Application ID",
      "y  Copy redirect URI   r  Retry sign-in     Esc / q  Cancel",
    })
    vim.bo[buf].modifiable = false
  end
  function ui.focus()
    if api.nvim_win_is_valid(win) then
      api.nvim_set_current_win(win)
    end
  end
  function ui.close()
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
  end
  function ui.status(message, busy)
    status, ui.busy = message, busy or false
    render()
  end
  local function map(key, fn, desc)
    vim.keymap.set("n", key, fn, { buffer = buf, nowait = true, desc = desc })
  end
  map("o", function()
    if ui.busy then
      return
    end
    local ok, process, err = pcall(vim.ui.open, "https://" .. host .. "/-/profile/applications")
    if not ok or not process then
      ui.status("Could not open the browser. Press o to retry. " .. tostring(err or ""))
    end
  end, "Open GitLab application setup")
  local function enter_id()
    if ui.busy then
      return
    end
    vim.ui.input({ prompt = "Public Application ID (not a token or secret): " }, function(id)
      if not api.nvim_win_is_valid(win) or not id then
        return
      end
      id = vim.trim(id)
      if not id:match("^[%w_-]+$") or #id < 16 or id:match("^glpat%-") then
        ui.status("Use the Application ID from your application's details, not a token or URL.")
        return
      end
      actions.save(id)
    end)
  end
  map("<CR>", enter_id, "Enter public Application ID")
  map("i", enter_id, "Enter public Application ID")
  map("y", function()
    vim.fn.setreg("+", "http://localhost:7171/auth/redirect")
    ui.status(
      "Redirect URI copied. Paste it into the new application's Redirect URI field.",
      ui.busy
    )
  end, "Copy OAuth redirect URI")
  map("r", function()
    if not ui.busy then
      actions.retry()
    end
  end, "Retry browser sign-in")
  map("<Esc>", ui.close, "Cancel GitLab sign-in")
  map("q", ui.close, "Cancel GitLab sign-in")
  api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = actions.cancel,
  })
  render()
  return ui
end

return M
