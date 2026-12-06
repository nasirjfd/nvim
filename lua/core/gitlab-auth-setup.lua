-- Keep token entry in Neovim's native secret prompt: no buffer, undo, or input history.
local M = {}

function M.input_token()
  vim.fn.inputsave()
  local ok, token = pcall(vim.fn.inputsecret, "GitLab personal access token: ")
  vim.fn.inputrestore()
  if ok then
    return token
  end
end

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
    title = " GitLab token sign-in ",
    title_pos = "center",
  })
  vim.wo[win].wrap = true
  local ui = { busy = false }
  local status = "Create a personal access token, or use one you already have."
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
      "1. Press o to open GitLab's personal access token page in the browser.",
      "   Name: Neovim MR review (prefilled)",
      "   Scope: api (prefilled; required to comment and approve)",
      "   Choose an expiry, then create the token and copy it once.",
      "2. Return here and press Enter to paste it into a masked prompt.",
      "   Press Enter again to sign in. Esc cancels the prompt.",
      "3. glab saves it in macOS Keychain; Neovim verifies access and reloads MRs.",
      "",
      "No OAuth application, localhost callback, or terminal wizard is needed.",
      "The api scope allows API writes; nothing is posted just by signing in.",
      "Never paste your account password. Only enter a personal access token.",
      "If token creation is disabled by your organization, this method cannot work.",
      "",
      "o  Open token page     Enter / i  Paste token and sign in",
      "Esc / q  Cancel       Instructions and errors stay here until dismissed.",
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
  function ui.open_browser()
    if ui.busy then
      return
    end
    local ok, process = pcall(
      vim.ui.open,
      "https://"
        .. host
        .. "/-/user_settings/personal_access_tokens?name=Neovim%20MR%20review&scopes=api"
    )
    if not ok or not process then
      ui.status("Could not open the browser. Press o to retry.")
    end
  end
  map("o", ui.open_browser, "Open GitLab personal access tokens")
  local function enter_token()
    if ui.busy then
      return
    end
    local token = M.input_token()
    if not api.nvim_win_is_valid(win) or not token or token == "" then
      return
    end
    token = vim.trim(token)
    if token == "" or token:find("%s") then
      ui.status("Paste only the personal access token, without spaces or line breaks.")
      return
    end
    actions.save(token)
  end
  map("<CR>", enter_token, "Paste personal access token and sign in")
  map("i", enter_token, "Paste personal access token and sign in")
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
