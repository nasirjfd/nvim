local M = {}

function M.trigger()
  if vim.bo.buftype ~= "" or not vim.bo.modifiable or vim.b.completion == false then
    return
  end
  local buf = vim.api.nvim_get_current_buf()
  local client = require("copilot.client")
  local suggestion = require("copilot.suggestion")
  local deadline = vim.uv.now() + 12000
  local function request()
    if vim.api.nvim_get_current_buf() ~= buf or vim.fn.mode() ~= "i" then
      return
    end
    if client.startup_error then
      vim.notify(client.startup_error, vim.log.levels.WARN, { title = "Copilot" })
    elseif client.initialized then
      if suggestion.is_visible() then
        suggestion.accept()
      else
        suggestion.next()
      end
    elseif vim.uv.now() < deadline then
      vim.defer_fn(request, 100)
    else
      vim.notify("Copilot is not ready. Check :Copilot status.", vim.log.levels.WARN)
    end
  end
  request()
end

return M
