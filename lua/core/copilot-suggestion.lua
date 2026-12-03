local M = {}
local pending

local install_messages = {
  downloading = "Downloading the Copilot server on first use. Try Ctrl+Enter again when it finishes.",
  verifying = "Verifying the Copilot server. Try Ctrl+Enter again in a moment.",
  extracting = "Installing the Copilot server. Try Ctrl+Enter again in a moment.",
}

function M.trigger()
  if vim.bo.buftype ~= "" or not vim.bo.modifiable or vim.b.completion == false then
    return
  end
  local buf = vim.api.nvim_get_current_buf()
  local client = require("copilot.client")
  local suggestion = require("copilot.suggestion")
  local attempt = {}
  pending = attempt
  local deadline = vim.uv.now() + 12000
  local function request()
    if pending ~= attempt or vim.api.nvim_get_current_buf() ~= buf or vim.fn.mode() ~= "i" then
      return
    end
    if client.startup_error then
      vim.notify(client.startup_error, vim.log.levels.WARN, { title = "Copilot" })
    elseif client.initialized then
      if suggestion.is_visible() then
        suggestion.accept()
      else
        local server = client.get()
        if not server then
          vim.notify("Copilot is not running. Check :Copilot status.", vim.log.levels.WARN)
          return
        end
        require("copilot.api").check_status(
          server,
          { options = { localChecksOnly = true } },
          function(err, status)
            if
              pending ~= attempt
              or vim.api.nvim_get_current_buf() ~= buf
              or vim.fn.mode() ~= "i"
            then
              return
            end
            if err then
              vim.notify(
                "Could not check Copilot sign-in. Run :Copilot status.",
                vim.log.levels.WARN
              )
            elseif status and status.status == "NotAuthorized" then
              vim.notify(
                "This GitHub account is not authorized for Copilot. Check :Copilot status.",
                vim.log.levels.WARN
              )
            elseif not (status and status.user) then
              vim.notify(
                "Copilot is signed out. Run :Copilot auth signin, then retry Ctrl+Enter.",
                vim.log.levels.INFO
              )
            else
              suggestion.next()
            end
          end
        )
      end
    else
      local status = client.setup_pending and require("copilot.lsp.installer").get_status()
      local message = status and install_messages[status.state]
      if message then
        vim.notify(message, vim.log.levels.INFO, { title = "Copilot" })
      elseif vim.uv.now() < deadline then
        vim.defer_fn(request, 100)
      else
        vim.notify("Copilot did not start. Check :Copilot status.", vim.log.levels.WARN)
      end
    end
  end
  request()
end

return M
