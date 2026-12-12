-- Open structured OpenCode references over Neovim RPC, never by typing into a terminal.
local M = {}

function M.setup()
  if not vim.env.HERDR_PANE_ID or not vim.env.HERDR_SOCKET_PATH then
    return
  end
  local uid = vim.uv.os_get_passwd().uid
  local dir = vim.uv.os_tmpdir():gsub("/$", "") .. "/nvim-herdr-" .. uid
  vim.fn.mkdir(dir, "p", 448)
  local info = vim.uv.fs_lstat(dir)
  if
    not info
    or info.type ~= "directory"
    or info.uid ~= uid
    or vim.fn.setfperm(dir, "rwx------") ~= 1
  then
    error("Cannot create a private Neovim/herdr registry: " .. dir)
  end
  local key = vim.fn.sha256(vim.env.HERDR_SOCKET_PATH .. "/" .. vim.env.HERDR_PANE_ID)
  local file = dir .. "/" .. key .. ".json"
  if vim.v.servername == "" then
    vim.fn.serverstart()
  end
  vim.fn.writefile({
    vim.json.encode({
      pane = vim.env.HERDR_PANE_ID,
      herdr = vim.env.HERDR_SOCKET_PATH,
      server = vim.v.servername,
      pid = vim.fn.getpid(),
    }),
  }, file)
  if vim.fn.setfperm(file, "rw-------") ~= 1 then
    vim.fn.delete(file)
    error("Cannot secure the Neovim/herdr registry entry: " .. file)
  end
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("HerdrOpenRegistry", { clear = true }),
    callback = function()
      local ok, entry = pcall(function()
        return vim.json.decode(table.concat(vim.fn.readfile(file), "\n"))
      end)
      if ok and entry.pid == vim.fn.getpid() then
        vim.fn.delete(file)
      end
    end,
  })
end

function M.open(request)
  local ok, result = pcall(function()
    if request.pane ~= vim.env.HERDR_PANE_ID or request.herdr ~= vim.env.HERDR_SOCKET_PATH then
      error("Neovim pane connection changed. Try again.", 0)
    end
    if vim.fn.mode() ~= "n" then
      error("Neovim is busy. Finish the current input or dialog, then try again.", 0)
    end
    if type(request.path) ~= "string" or request.path:sub(1, 1) ~= "/" then
      error("Expected an absolute file path.", 0)
    end
    if vim.fn.filereadable(request.path) ~= 1 then
      error("File no longer exists: " .. request.path, 0)
    end
    for _, field in ipairs({ "line", "column" }) do
      local value = request[field]
      if type(value) ~= "number" or value < 1 or value ~= math.floor(value) then
        error("Invalid reference " .. field, 0)
      end
    end
    local api = vim.api
    local win = require("core.leave-codediff").editor_window(api.nvim_get_current_win())
    if win then
      api.nvim_set_current_win(win)
    end
    local function plain(candidate)
      return api.nvim_win_get_config(candidate).relative == ""
        and vim.bo[api.nvim_win_get_buf(candidate)].buftype == ""
        and not vim.bo[api.nvim_win_get_buf(candidate)].modified
        and not vim.wo[candidate].diff
    end
    if not plain(api.nvim_get_current_win()) then
      local found
      for _, candidate in ipairs(api.nvim_tabpage_list_wins(0)) do
        if plain(candidate) then
          found = candidate
          break
        end
      end
      if found then
        api.nvim_set_current_win(found)
      else
        vim.cmd("tabnew")
      end
    end
    -- Structured :edit arguments cannot execute a command embedded in a filename.
    vim.cmd.edit({ args = { request.path } })
    local line = math.min(request.line, api.nvim_buf_line_count(0))
    local text = api.nvim_buf_get_lines(0, line - 1, line, false)[1] or ""
    api.nvim_win_set_cursor(0, { line, math.min(request.column - 1, #text) })
    vim.cmd("normal! zvzz")
    return { ok = true }
  end)
  return ok and result or { ok = false, error = tostring(result) }
end

return M
