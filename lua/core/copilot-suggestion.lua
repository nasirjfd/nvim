local M = {}
local api = vim.api
local ns = api.nvim_create_namespace("CopilotPending")
local pending

local function at_request(attempt)
  return api.nvim_get_current_buf() == attempt.buf
    and api.nvim_buf_get_changedtick(attempt.buf) == attempt.tick
    and vim.deep_equal(api.nvim_win_get_cursor(0), attempt.cursor)
end

local function clear(attempt)
  if not attempt or attempt ~= pending then
    return
  end
  pending = nil
  api.nvim_del_augroup_by_id(attempt.group)
  if api.nvim_buf_is_valid(attempt.buf) then
    api.nvim_buf_del_extmark(attempt.buf, ns, attempt.mark)
  end
end

local function loading(buf)
  clear(pending)
  local cursor = api.nvim_win_get_cursor(0)
  local attempt = {
    buf = buf,
    cursor = cursor,
    tick = api.nvim_buf_get_changedtick(buf),
    group = api.nvim_create_augroup("CopilotPending", { clear = true }),
    mark = api.nvim_buf_set_extmark(buf, ns, cursor[1] - 1, 0, {
      virt_text = { { "Copilot thinking…", "Comment" } },
      virt_text_pos = "right_align",
      priority = 200,
    }),
  }
  pending = attempt
  api.nvim_create_autocmd("LspRequest", {
    group = attempt.group,
    buffer = buf,
    callback = function(ev)
      local d = ev.data
      local method = d.request.method
      if
        d.client_id ~= attempt.client
        or (method ~= "getCompletions" and method ~= "getCompletionsCycling")
      then
        return
      end
      if d.request.type == "pending" then
        attempt.request = d.request_id
      elseif attempt.request == d.request_id then
        clear(attempt) -- includes empty results, errors and cancellations
      end
    end,
  })
  api.nvim_create_autocmd({ "InsertLeave", "BufLeave", "BufWipeout" }, {
    group = attempt.group,
    buffer = buf,
    callback = function()
      clear(attempt)
    end,
  })
  api.nvim_create_autocmd({ "CursorMovedI", "TextChangedI", "TextChangedP" }, {
    group = attempt.group,
    buffer = buf,
    callback = function()
      if not at_request(attempt) then
        clear(attempt)
      end
    end,
  })
  vim.defer_fn(function()
    clear(attempt)
  end, 30000)
  return attempt
end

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
  if suggestion.is_visible() then
    clear(pending)
    suggestion.accept()
    return
  end
  if pending and at_request(pending) then
    return
  end
  local attempt = loading(buf)
  local deadline = vim.uv.now() + 12000
  local function request()
    if pending ~= attempt or not at_request(attempt) or vim.fn.mode() ~= "i" then
      return
    end
    if client.startup_error then
      clear(attempt)
      vim.notify(client.startup_error, vim.log.levels.WARN, { title = "Copilot" })
    elseif client.initialized then
      if suggestion.is_visible() then
        clear(attempt)
        suggestion.accept()
      else
        local server = client.get()
        if not server then
          clear(attempt)
          vim.notify("Copilot is not running. Check :Copilot status.", vim.log.levels.WARN)
          return
        end
        require("copilot.api").check_status(
          server,
          { options = { localChecksOnly = true } },
          function(err, status)
            if pending ~= attempt or not at_request(attempt) or vim.fn.mode() ~= "i" then
              return
            end
            if err then
              clear(attempt)
              vim.notify(
                "Could not check Copilot sign-in. Run :Copilot status.",
                vim.log.levels.WARN
              )
            elseif status and status.status == "NotAuthorized" then
              clear(attempt)
              vim.notify(
                "This GitHub account is not authorized for Copilot. Check :Copilot status.",
                vim.log.levels.WARN
              )
            elseif not (status and status.user) then
              clear(attempt)
              vim.notify(
                "Copilot is signed out. Run :Copilot auth signin, then retry Ctrl+Enter.",
                vim.log.levels.INFO
              )
            else
              attempt.client = server.id
              suggestion.next()
              vim.defer_fn(function()
                if not attempt.request then
                  clear(attempt) -- plugin declined to send a completion request
                end
              end, 3000)
            end
          end
        )
      end
    else
      local status = client.setup_pending and require("copilot.lsp.installer").get_status()
      local message = status and install_messages[status.state]
      if message then
        clear(attempt)
        vim.notify(message, vim.log.levels.INFO, { title = "Copilot" })
      elseif vim.uv.now() < deadline then
        vim.defer_fn(request, 100)
      else
        clear(attempt)
        vim.notify("Copilot did not start. Check :Copilot status.", vim.log.levels.WARN)
      end
    end
  end
  request()
end

return M
