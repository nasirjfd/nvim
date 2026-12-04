local lib = require("lib")
local h = require("support")

lib.test("Copilot stays unloaded on ordinary Tab; Ctrl+Enter requests and Tab accepts", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec("vim.cmd('edit manual.lua')")
  screen:input("i<Tab>typing")
  h.wait(screen, function()
    return screen:exec("return vim.api.nvim_get_current_line():match('^%s+typing$') ~= nil")
  end, "ordinary Tab did not indent")
  lib.ok(
    screen:exec([[
    return not package.loaded.copilot and not package.loaded.CopilotChat
      and vim.fn.maparg('<C-CR>', 'i') ~= ''
  ]]),
    "Copilot loaded early or Ctrl+Enter was not registered"
  )
  screen:exec([[
    _G.copilot_calls = 0
    package.loaded['copilot.client'] = { initialized = true, get = function() return {} end }
    package.loaded['copilot.api'] = {
      check_status = function(_, _, done) done(nil, { user = 'fixture', status = 'OK' }) end,
    }
    package.loaded['copilot.suggestion'] = {
      is_visible = function() return _G.copilot_calls == 1 end,
      next = function() _G.copilot_calls = 1 end,
      accept = function()
        vim.api.nvim_set_current_line(vim.api.nvim_get_current_line() .. ' accepted')
        _G.copilot_calls = 2
      end,
    }
    vim.keymap.set('i', '<C-CR>', require('core.copilot-suggestion').trigger)
  ]])
  screen:input("<C-CR>")
  h.wait(screen, function()
    return screen:exec("return _G.copilot_calls == 1")
  end, "Ctrl+Enter did not request the suggestion")
  screen:input("<Tab>")
  h.wait(screen, function()
    return screen:exec([[
        return _G.copilot_calls == 2
          and vim.api.nvim_get_current_line():match('^%s+typing accepted$') ~= nil
      ]])
  end, "Tab did not accept the visible suggestion")
  screen:close()
end)

lib.test("Copilot shows loading until its completion responds or is cancelled", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.cmd('edit manual.lua')
    _G.copilot_request = 0
    _G.copilot_event = function(id, kind)
      vim.api.nvim_exec_autocmds('LspRequest', {
        buffer = 0,
        data = { client_id = 17, request_id = id, request = {
          type = kind, method = 'getCompletions',
        } },
      })
    end
    package.loaded['copilot.client'] = { initialized = true, get = function() return { id = 17 } end }
    package.loaded['copilot.api'] = {
      check_status = function(_, _, done) done(nil, { user = 'fixture', status = 'OK' }) end,
    }
    package.loaded['copilot.suggestion'] = {
      is_visible = function() return false end,
      next = function()
        _G.copilot_request = _G.copilot_request + 1
        _G.copilot_event(_G.copilot_request, 'pending')
      end,
    }
    vim.keymap.set('i', '<C-CR>', require('core.copilot-suggestion').trigger)
  ]])
  local function shown()
    return h.find_on_screen(screen, "Copilot thinking") ~= nil
  end
  screen:input("i<C-CR>")
  h.wait(screen, shown, "loading indicator was not displayed")
  screen:exec("_G.copilot_event(99, 'complete')")
  lib.ok(shown(), "an unrelated response cleared the indicator")
  screen:exec("_G.copilot_event(1, 'complete')")
  h.wait(screen, function()
    return not shown()
  end, "an empty completion response did not clear the indicator")
  screen:input("<C-CR>")
  h.wait(screen, shown, "a second request did not show loading")
  screen:exec("_G.copilot_event(2, 'cancel')")
  h.wait(screen, function()
    return not shown()
  end, "cancellation did not clear the indicator")
  screen:input("<C-CR>")
  h.wait(screen, shown, "loading did not return after cancellation")
  screen:input("<Esc>")
  h.wait(screen, function()
    return not shown()
  end, "loading stayed visible after leaving Insert mode")
  screen:close()
end)

lib.test("Copilot reports a first-use download instead of requesting a suggestion", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.cmd('edit manual.lua')
    _G.copilot_note = nil
    vim.notify = function(msg, level) _G.copilot_note = { msg, level } end
    package.loaded['copilot.client'] = { initialized = false, setup_pending = true }
    package.loaded['copilot.suggestion'] = {
      is_visible = function() return false end,
      next = function() error("requested before installation") end,
    }
    package.loaded['copilot.lsp.installer'] = { get_status = function() return { state = 'downloading' } end }
    vim.keymap.set('i', '<C-CR>', require('core.copilot-suggestion').trigger)
  ]])
  screen:input("i<C-CR>")
  h.wait(screen, function()
    return screen:exec([[
      local note = _G.copilot_note
      return note and note[1]:find('Downloading the Copilot server', 1, true)
        and note[2] == vim.log.levels.INFO
    ]])
  end, "the installer progress was not reported")
  screen:close()
end)

lib.test("Copilot shows how to sign in instead of silently dropping Ctrl+Enter", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.cmd('edit manual.lua')
    vim.notify = function(msg) _G.copilot_note = msg end
    package.loaded['copilot.client'] = { initialized = true, get = function() return {} end }
    package.loaded['copilot.api'] = {
      check_status = function(_, _, done) done(nil, { status = 'NotSignedIn' }) end,
    }
    package.loaded['copilot.suggestion'] = {
      is_visible = function() return false end,
      next = function() error('requested while signed out') end,
    }
    vim.keymap.set('i', '<C-CR>', require('core.copilot-suggestion').trigger)
  ]])
  screen:input("i<C-CR>")
  h.wait(screen, function()
    return screen:exec(
      "return _G.copilot_note and _G.copilot_note:find(':Copilot auth signin', 1, true)"
    )
  end, "sign-in instructions were not shown")
  screen:close()
end)

lib.test("Copilot shows Chat device sign-in even while the chat window is closed", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.notify = function(msg, _, opts) _G.chat_note = { msg, opts } end
    require('CopilotChat')
    local notify = require('CopilotChat.utils.notify')
    require('plenary.async').run(function()
      notify.publish(notify.MESSAGE, 'Visit https://github.com/login/device and enter code: MOCK-CODE')
    end)
  ]])
  h.wait(screen, function()
    return screen:exec([[
      local note = _G.chat_note
      return note and note[1]:find('MOCK-CODE', 1, true) and note[2].timeout == 0
    ]])
  end, "the device sign-in prompt was hidden")
  screen:close()
end)

lib.test("Copilot finds Auto with a read-only model lookup", function()
  local screen = h.nvim(h.tmpdir())
  lib.ok(
    screen:exec([[
    package.loaded['CopilotChat.utils.curl'] = {
      get = function(url, opts)
        assert(url == 'https://example.test/models' and opts.json_response)
        assert(opts.headers['x-copilot-base-url'] == nil)
        return { body = { data = { {
          id = 'current-model',
          name = 'Current model',
          capabilities = { type = 'chat', tokenizer = 'o200k_base' },
          supported_endpoints = { '/responses' },
          policy = { state = 'disabled' },
          model_picker_enabled = true,
        } } } }
      end,
      post = function() error('must not change GitHub model policies') end,
    }
    local models = require('core.copilot-draft-client').models({ ['x-copilot-base-url'] = 'https://example.test' })
    return models[1].id == 'auto' and models[2].id == 'current-model'
      and models[2].use_responses and not models[2].picker
  ]]),
    "the model catalog did not retain Auto and the required endpoint metadata"
  )
  screen:close()
end)

lib.test(
  "Copilot sparkle uses the right changes and fills both Git drafts without committing",
  function()
    local dir = h.repo({ ["a.txt"] = { "before" }, ["b.txt"] = { "before" } })
    h.write(dir .. "/a.txt", { "staged-example" })
    h.git(dir, "add", "a.txt")
    h.write(dir .. "/b.txt", { "unstaged-example" })
    h.write(dir .. "/new.txt", { "do-not-send-this-content" })
    local screen = h.nvim(dir)
    screen:exec([[
    _G.drafts = {}
    _G.notes = {}
    vim.notify = function(msg) table.insert(_G.notes, msg) end
    local sparkle = require('core.commit-sparkle')
    sparkle.available = function() return true end
    package.loaded.CopilotChat = {}
    package.loaded['CopilotChat.client'] = {
      ask = function(_, opts)
        assert(opts.model == 'auto' and opts.headless and not next(opts.tools))
        assert(#opts.resources == 1)
        if not _G.failed_once then
          _G.failed_once = true
          error('Copilot request failed (HTTP 403)')
        end
        local data = opts.resources[1].data
        table.insert(_G.drafts, data)
        return {message = {content = '\nDraft the change\nextra text'}}
      end,
    }
    vim.cmd('CodeDiff scm')
  ]])
    h.wait(screen, function()
      return screen:exec([[
      local p = require('codediff.ui.lifecycle').get_panel_view(vim.api.nvim_get_current_tabpage())
      if not p or not p.tree then return false end
      for row = 1, vim.api.nvim_buf_line_count(p.bufnr) do
        local node = p.tree:get_node(row)
        if node and node.data and node.data.path == 'a.txt' then
          vim.api.nvim_set_current_win(p.winid)
          vim.api.nvim_win_set_cursor(p.winid, {row, 0})
          return true
        end
      end
      return false
    ]])
    end, "Git pane did not load")
    h.wait(screen, function()
      return screen:exec([[
      local lifecycle = require('codediff.ui.lifecycle')
      local tab = vim.api.nvim_get_current_tabpage()
      local s, p = lifecycle.get_session(tab), lifecycle.get_panel_view(tab)
      if not s or not s.stored_diff_result or not s.modified_bufnr then return false end
      if s.refresh and (s.refresh.loading or s.refresh.running) then return false end
      if not vim.api.nvim_buf_get_name(s.modified_bufnr):find('a.txt', 1, true) then return false end
      vim.api.nvim_set_current_win(p.winid)
      return true
    ]])
    end, "staged diff did not settle")
    screen:input("c")
    h.wait(screen, function()
      return h.find_on_screen(screen, "Draft (Ctrl+G)") ~= nil
        and screen:exec("return vim.bo.filetype == 'snacks_input' and vim.fn.mode() == 'i'")
    end, "normal commit prompt did not show the sparkle")
    local row, col = h.find_on_screen(screen, "Draft (Ctrl+G)")
    h.click(screen, row, col + 3)
    h.wait(screen, function()
      return screen:exec(
        "return _G.notes[#_G.notes] and _G.notes[#_G.notes]:find('HTTP 403', 1, true)"
      )
    end, "the asynchronous Copilot error was hidden")
    lib.eq("base", screen:exec("return vim.api.nvim_get_current_line()"))
    screen:input("<C-g>")
    h.wait(screen, function()
      return screen:exec("return vim.api.nvim_get_current_line() == 'Draft the change'")
    end, function()
      return "retrying the normal sparkle did not fill in the subject: "
        .. vim.inspect(screen:exec("return {vim.fn.getmousepos(), vim.fn.mode(), _G.drafts}"))
    end)
    screen:input("<C-c>")
    h.wait(screen, function()
      return screen:exec("return vim.bo.filetype == 'codediff-explorer'")
    end, "normal commit prompt did not close")

    screen:input("ggc")
    h.wait(screen, function()
      return h.find_on_screen(screen, "Draft (Ctrl+G)") ~= nil
        and screen:exec("return vim.bo.filetype == 'git_branch_commit' and vim.fn.mode() == 'i'")
    end, "ggc did not show the sparkle")
    screen:input("my-branch<C-g>")
    h.wait(screen, function()
      return screen:exec([[
      local s = require('core.git-branch-commit').state()
      return s and vim.api.nvim_buf_get_lines(s.message_buf, 0, 1, false)[1] == 'Draft the change'
    ]])
    end, "ggc sparkle did not fill in the subject")
    local diffs = screen:exec("return _G.drafts")
    lib.ok(
      diffs[1]:find("staged-example", 1, true) and not diffs[1]:find("+unstaged-example", 1, true)
    )
    lib.ok(diffs[2]:find("+unstaged-example", 1, true) and diffs[2]:find("new.txt", 1, true))
    lib.ok(not diffs[2]:find("do-not-send-this-content", 1, true))
    lib.eq("base", vim.trim(h.git(dir, "log", "-1", "--format=%s")), "drafting created a commit")
    screen:input("<C-c>")
    h.wait(screen, function()
      return screen:exec("return not require('core.git-branch-commit').state()")
    end, "ggc did not close")
    screen:exec("require('core.commit-sparkle').available = function() return false end")
    screen:input("ggc")
    h.wait(screen, function()
      return screen:exec("return require('core.git-branch-commit').state() ~= nil")
    end, "ggc did not open without Copilot")
    lib.ok(not h.find_on_screen(screen, "Draft (Ctrl+G)"), "sparkle was shown without Copilot")
    screen:close()
  end
)
