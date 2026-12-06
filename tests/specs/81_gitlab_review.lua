local lib = require("lib")
local h = require("support")

lib.test("GitLab sign-in launches noninteractive HTTPS OAuth and resumes after approval", function()
  local dir = h.tmpdir()
  local screen = h.nvim(dir)
  local command = screen:exec([[
    local client = require('core.gitlab-client')
    local ctx = { host = 'gitlab.invalid', root = vim.fn.getcwd() }
    _G.events = { launches = 0, done = 0, notices = {} }
    vim.notify = function(msg) table.insert(_G.events.notices, msg) end
    local system = vim.system
    vim.system = function(args, opts, cb)
      if args[1] ~= 'glab' then return system(args, opts, cb) end
      _G.events.launches = _G.events.launches + 1
      _G.complete = cb
      _G.command = { args = args, opts = opts }
      return {}
    end
    _G.login = function()
      client.login(ctx, function() _G.events.done = _G.events.done + 1 end)
    end
    local windows = #vim.api.nvim_list_wins()
    _G.login()
    _G.login()
    return { _G.command.args, _G.command.opts, _G.events.launches, #vim.api.nvim_list_wins() - windows }
  ]])
  lib.eq({
    "glab",
    "auth",
    "login",
    "--hostname",
    "gitlab.invalid",
    "--api-host",
    "gitlab.invalid",
    "--api-protocol",
    "https",
    "--git-protocol",
    "https",
    "--web",
  }, command[1])
  lib.eq("gitlab.invalid", command[2].env.GITLAB_HOST)
  lib.eq(nil, command[2].stdin)
  lib.eq({ 1, 0 }, { command[3], command[4] }, "one OAuth process, no terminal split")
  screen:exec("_G.complete({ code = 1, stderr = \"set 'client_id' first; private-details\" })")
  h.wait(screen, function()
    return h.find_on_screen(screen, "Create your own application") ~= nil
  end, "missing OAuth app must open lasting setup instructions, not a disappearing notification")
  lib.ok(
    not screen
      :exec("return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\\n')")
      :find("private-details", 1, true)
  )
  lib.eq(0, screen:exec("return _G.events.done"))
  screen:input("<Esc>")
  screen:exec("_G.login(); _G.complete({ code = 0 })")
  h.wait(screen, function()
    return screen:exec("return _G.events.done == 1")
  end, "the picker did not resume after browser sign-in")
  screen:close()
end)

lib.test(
  "GitLab guided setup opens the browser, saves a public ID and continues sign-in",
  function()
    local screen = h.nvim(h.tmpdir())
    screen:exec([[
    _G.calls, _G.callbacks, _G.finished, _G.killed = {}, {}, 0, 0
    local system = vim.system
    vim.system = function(args, opts, cb)
      if args[1] ~= 'glab' then return system(args, opts, cb) end
      table.insert(_G.calls, { args = args, opts = opts })
      table.insert(_G.callbacks, cb)
      return { kill = function() _G.killed = _G.killed + 1 end }
    end
    vim.ui.open = function(url) _G.url = url; return {} end
    vim.ui.input = function(_, cb) _G.input = cb end
      _G.login = function()
        require('core.gitlab-client').login({ host = 'gitlab.invalid', root = vim.fn.getcwd() },
          function() _G.finished = _G.finished + 1 end)
      end
      _G.login()
      vim.system({ 'git', '--version' }, { text = true }):wait()
      _G.callbacks[1]({ code = 1, stderr = 'missing client_id; private-details' })
  ]])
    h.wait(screen, function()
      return h.find_on_screen(screen, "Create your own application") ~= nil
    end, "setup dialog did not open")
    screen:input("o")
    h.wait(screen, function()
      return screen:exec("return _G.url ~= nil")
    end, "setup browser action did not run")
    lib.eq("https://gitlab.invalid/-/profile/applications", screen:exec("return _G.url"))
    screen:exec("_G.login()")
    lib.eq(1, screen:exec("return #_G.calls"), "duplicate login must focus existing setup")
    screen:input("<CR>")
    h.wait(screen, function()
      return screen:exec("return _G.input ~= nil")
    end, "Application ID prompt did not open")
    screen:exec("_G.input('glpat-not-a-public-app-id')")
    lib.eq(1, screen:exec("return #_G.calls"), "never save a personal token as a client ID")
    screen:exec("_G.input('  abcdef0123456789abcdef0123456789  ')")
    lib.eq({
      "glab",
      "config",
      "set",
      "client_id",
      "abcdef0123456789abcdef0123456789",
      "-g",
      "--host",
      "gitlab.invalid",
    }, screen:exec("return _G.calls[2].args"))
    screen:exec("_G.callbacks[2]({ code = 0 })")
    h.wait(screen, function()
      return screen:exec("return #_G.calls == 3")
    end, "saved ID did not automatically resume browser OAuth")
    lib.eq("login", screen:exec("return _G.calls[3].args[3]"))
    lib.ok(h.find_on_screen(screen, "Authorize in your browser") ~= nil)
    screen:input("oi<CR>r")
    screen:exec("return true")
    lib.eq(
      3,
      screen:exec("return #_G.calls"),
      "pending OAuth must not allow overlapping setup attempts"
    )
    screen:exec("_G.callbacks[3]({ code = 124, stderr = 'private-details' })")
    h.wait(screen, function()
      return h.find_on_screen(screen, "timed out") ~= nil
    end, "OAuth timeout must stay visible in the guide")
    screen:input("r")
    h.wait(screen, function()
      return screen:exec("return #_G.calls == 4")
    end, "retry action did not restart OAuth")
    screen:exec("_G.callbacks[4]({ code = 0 })")
    h.wait(screen, function()
      return screen:exec("return _G.finished == 1")
    end, "successful OAuth did not resume the original MR picker callback")
    lib.eq(0, screen:exec("return _G.killed"))
    lib.ok(h.find_on_screen(screen, "GitLab sign-in setup") == nil)
    screen:close()
  end
)

lib.test("GitLab guided setup keeps errors visible and cancels without retrying", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    _G.calls, _G.callbacks, _G.finished = {}, {}, 0
    local system = vim.system
    vim.system = function(args, opts, cb)
      if args[1] ~= 'glab' then return system(args, opts, cb) end
      table.insert(_G.calls, args)
      table.insert(_G.callbacks, cb)
      return { kill = function() end }
    end
    vim.ui.open = function() return nil, 'browser unavailable' end
    vim.ui.input = function(_, cb) _G.input = cb end
    require('core.gitlab-client').login({ host = 'gitlab.invalid', root = vim.fn.getcwd() },
      function() _G.finished = _G.finished + 1 end)
    _G.callbacks[1]({ code = 1, stderr = 'OAuth client ID required' })
  ]])
  h.wait(screen, function()
    return h.find_on_screen(screen, "Create your own application") ~= nil
  end, "setup dialog did not open")
  screen:input("o")
  h.wait(screen, function()
    return h.find_on_screen(screen, "Could not open the browser") ~= nil
  end, "browser error must remain visible")
  screen:input("i")
  h.wait(screen, function()
    return screen:exec("return _G.input ~= nil")
  end, "public ID prompt did not open")
  screen:exec("_G.input(nil); _G.input('  ')")
  lib.eq(1, screen:exec("return #_G.calls"))
  screen:exec(
    "_G.input('abcdef0123456789abcdef0123456789'); _G.callbacks[2]({code = 1, stderr = 'private-details'})"
  )
  h.wait(screen, function()
    return h.find_on_screen(screen, "Could not save the Application ID") ~= nil
  end, "config error must remain visible")
  lib.eq(2, screen:exec("return #_G.calls"), "config failure must not start OAuth")
  lib.ok(h.find_on_screen(screen, "private-details") == nil)
  screen:input("<Esc>")
  h.wait(screen, function()
    return h.find_on_screen(screen, "GitLab sign-in setup") == nil
  end, "Esc did not cancel setup")
  lib.eq(0, screen:exec("return _G.finished"))
  screen:close()
end)

lib.test("GitLab setup accepts the real ID prompt and cancels pending OAuth safely", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    _G.calls, _G.callbacks, _G.finished, _G.killed = {}, {}, 0, 0
    local system = vim.system
    vim.system = function(args, opts, cb)
      if args[1] ~= 'glab' then return system(args, opts, cb) end
      table.insert(_G.calls, args)
      table.insert(_G.callbacks, cb)
      return { kill = function() _G.killed = _G.killed + 1 end }
    end
    _G.login = function()
      require('core.gitlab-client').login({ host = 'gitlab.invalid', root = vim.fn.getcwd() },
        function() _G.finished = _G.finished + 1 end)
    end
    _G.login()
    _G.callbacks[1]({ code = 1, stderr = 'missing client_id' })
  ]])
  h.wait(screen, function()
    return h.find_on_screen(screen, "Create your own application") ~= nil
  end, "setup did not open")
  screen:input("<CR>")
  h.wait(screen, function()
    return screen:exec("return vim.bo.filetype == 'snacks_input' and vim.fn.mode() == 'i'")
  end, "real public ID prompt did not open")
  screen:input("abcdef0123456789abcdef0123456789<CR>")
  h.wait(screen, function()
    return screen:exec("return #_G.calls == 2")
  end, "real input did not submit the public ID")
  lib.eq("abcdef0123456789abcdef0123456789", screen:exec("return _G.calls[2][5]"))
  screen:exec("_G.callbacks[2]({ code = 0 })")
  h.wait(screen, function()
    return screen:exec("return #_G.calls == 3")
      and h.find_on_screen(screen, "Authorize in your browser") ~= nil
  end, "setup did not retain the browser authorization status")
  screen:input("<Esc>")
  h.wait(screen, function()
    return screen:exec("return _G.killed == 1")
  end, "cancel did not stop the pending OAuth process")
  screen:exec("_G.callbacks[3]({ code = 0 })")
  screen:exec("return true") -- drain the scheduled completion before checking cancellation
  lib.eq(0, screen:exec("return _G.finished"), "cancelled OAuth must not reopen the picker")
  screen:exec("_G.login()")
  lib.eq(4, screen:exec("return #_G.calls"), "cancel must allow a new sign-in attempt")
  screen:close()
end)

lib.test("GitLab guided sign-in reloads the MR picker in the original window", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    local client = require('core.gitlab-client')
    _G.callbacks = {}
    _G.origin = vim.api.nvim_get_current_win()
    client.available = function() return true end
    client.pages = function(_, _, done)
      if _G.authorized then
        done(nil, { { iid = 1, title = 'Read-only fixture', source_branch = 'feature', target_branch = 'main' } })
      else
        done('GitLab request failed (HTTP 401)')
      end
    end
    vim.ui.select = function(items, _, done)
      if type(items[1]) == 'string' then
        done(items[1])
      else
        _G.reloaded = vim.api.nvim_get_current_win() == _G.origin
        done(nil) -- never open or write to an actual MR
      end
    end
    local system = vim.system
    vim.system = function(args, opts, cb)
      if args[1] ~= 'glab' then return system(args, opts, cb) end
      table.insert(_G.callbacks, cb)
      return { kill = function() end }
    end
    require('core.gitlab-review').pick({host = 'gitlab.invalid', project = 'group/project', root = vim.fn.getcwd()}, _G.origin)
  ]])
  h.wait(screen, function()
    return screen:exec("return #_G.callbacks == 1")
  end, "picker did not launch browser sign-in")
  screen:exec("_G.callbacks[1]({ code = 1, stderr = 'missing client_id' })")
  h.wait(screen, function()
    return h.find_on_screen(screen, "Create your own application") ~= nil
  end, "picker did not open guided sign-in")
  screen:input("<CR>")
  h.wait(screen, function()
    return screen:exec("return vim.bo.filetype == 'snacks_input' and vim.fn.mode() == 'i'")
  end, "Application ID prompt did not open")
  screen:input("abcdef0123456789abcdef0123456789<CR>")
  h.wait(screen, function()
    return screen:exec("return #_G.callbacks == 2")
  end, "Application ID was not submitted")
  screen:exec("_G.callbacks[2]({ code = 0 })")
  h.wait(screen, function()
    return screen:exec("return #_G.callbacks == 3")
  end, "browser sign-in did not resume")
  screen:exec("_G.authorized = true; _G.callbacks[3]({ code = 0 })")
  h.wait(screen, function()
    return screen:exec("return _G.reloaded == true")
  end, "authorization did not reload the MR picker in its original window")
  screen:close()
end)

lib.test("GitLab MR review parses GitLab hunk coordinates, including empty changes", function()
  local screen = h.nvim(h.tmpdir())
  local result = screen:exec([=[
    local lines = require("core.gitlab-client").lines(table.concat({
      "@@ -11,3 +14,3 @@",
      " context",
      "-",
      "+",
      " more context",
      "@@ -40 +45,2 @@",
      "-before",
      "+after",
      "+extra",
      "\\ No newline at end of file",
    }, "\n"))
    return { lines.old[12], lines.old[40], lines.new[15], lines.new[45], lines.new[46],
      lines.old[11] == nil and lines.new[14] == nil }
  ]=])
  lib.eq({ "", "before", "", "after", "extra", true }, result)
  screen:close()
end)

lib.test("GitLab MR review uses the server file list and rejects a stale approval", function()
  local dir = h.repo({ ["a.txt"] = { "old", "context" } })
  local base = vim.trim(h.git(dir, "rev-parse", "HEAD"))
  h.git(dir, "checkout", "-qb", "feature")
  h.write(dir .. "/a.txt", { "new", "context" })
  h.write(dir .. "/not-in-server-diff.txt", { "not shown" })
  h.git(dir, "add", ".")
  h.git(dir, "commit", "-qm", "MR changes")
  local head = vim.trim(h.git(dir, "rev-parse", "HEAD"))
  h.git(dir, "checkout", "-q", "main")
  h.git(dir, "remote", "add", "origin", "git@gitlab.invalid:company/packages/project.git")
  local screen = h.nvim(dir)
  screen:exec(
    [[
    local base, head = ...
    local client = require('core.gitlab-client')
    client.available = function() return true end
    _G.sent, _G.choices = {}, {}
    _G.refs = { base_sha = base, start_sha = base, head_sha = head }
    _G.mr = { iid = 42, state = 'opened', title = 'Fix payment', source_branch = 'feature',
      target_branch = 'release', author = { name = 'Ada' }, diff_refs = _G.refs }
    client.api = function(ctx, path, opts, done)
      assert(ctx.host == 'gitlab.invalid' and ctx.project == 'company/packages/project')
      if opts and opts.body then
        table.insert(_G.sent, { path = path, body = opts.body })
        done(nil, {})
      elseif path == 'user' then
        done(nil, { id = 11 })
      elseif path:match('/approvals$') then
        done(nil, { approved_by = {} })
      else
        assert(path == 'merge_requests/42', path)
        done(nil, _G.mr)
      end
    end
    client.pages = function(_, path, done)
      if path:match('^merge_requests%?') then
        if not _G.signed_in then return done("GitLab request failed (HTTP 401)", nil, "401") end
        done(nil, { _G.mr })
      elseif path:match('/diffs$') then
        done(nil, { { old_path = 'a.txt', new_path = 'a.txt', diff = '@@ -1,2 +1,2 @@\n-old\n+new\n context\n' } })
      else
        assert(path:match('/discussions$'), path)
        done(nil, { { id = 'thread-42', notes = {
          { author = { name = 'Grace' }, body = 'Can you explain this?',
            position = vim.tbl_extend('force', _G.refs, { old_path = 'a.txt', new_path = 'a.txt', new_line = 1 }) },
          { author = { name = 'Me' }, body = 'My earlier reply' },
        } } })
      end
    end
    client.login = function(ctx, done)
      assert(ctx.host == 'gitlab.invalid')
      _G.signed_in = true
      done()
    end
    vim.ui.select = function(items, opts, done)
      _G.choices[#_G.choices + 1] = opts.format_item(items[1])
      done(not _G.cancel_picker and items[1] or nil)
    end
    vim.fn.confirm = function() return 1 end
    vim.cmd('CodeDiff scm')
  ]],
    { base, head }
  )
  h.wait(screen, function()
    return screen:exec([[
      local panel = require('codediff.ui.lifecycle').get_panel_view(vim.api.nvim_get_current_tabpage())
      if not panel or not panel.data or not panel.data.repositories or #panel.data.repositories == 0 then return false end
      _G.scm_tab = vim.api.nvim_get_current_tabpage()
      return vim.bo.filetype == 'codediff-explorer'
    ]])
  end, "Git pane did not load")
  screen:input("m")
  h.wait(screen, function()
    return screen:exec([[
      local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
      if not s or not s.back or not s.stored_diff_result or vim.fn.bufname():find('CodeDiff Explorer', 1, true) == nil then return false end
      local files = s.panel.data.status_result.unstaged
      return #files == 1 and files[1].path == 'a.txt' and vim.wo.winbar:find('Approve', 1, true) ~= nil
    ]])
  end, "m did not open the server's review with the changed-files list focused")
  lib.eq("Sign in to gitlab.invalid in browser", screen:exec("return _G.choices[1]"))
  lib.ok(screen:exec("return _G.choices[2]:find('feature → release', 1, true) ~= nil"))
  screen:exec([[
    require('codediff.ui.refresh').request(vim.api.nvim_get_current_tabpage(), { full = true },
      function() _G.snapshot_refreshed = true end)
  ]])
  h.wait(screen, function()
    return screen:exec("return _G.snapshot_refreshed == true")
  end, "review refresh did not settle")
  lib.eq(
    { "a.txt" },
    screen:exec([[
    local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
    return vim.tbl_map(function(file) return file.path end, s.panel.data.status_result.unstaged)
  ]]),
    "full refresh must not replace GitLab's file list with the local Git diff"
  )
  screen:input("<CR>")
  h.wait(screen, function()
    return screen:exec([[
      local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
      return s and vim.api.nvim_get_current_win() == s.modified_win and vim.api.nvim_get_current_line() == 'new'
    ]])
  end, "Enter did not open the changed line")
  screen:input("t")
  h.wait(screen, function()
    return screen:exec([[
      local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
      return s and s.layout == 'inline' and not s.refresh.loading and not s.refresh.running
        and vim.api.nvim_get_current_line() == 'new'
    ]])
  end, "t did not open the inline review")
  h.wait(screen, function()
    return h.find_on_screen(screen, "1 comment · gD") ~= nil
  end, "the existing comment was not marked on the changed line")
  screen:input("gc")
  h.wait(screen, function()
    return screen:exec("return vim.bo.buftype == 'nofile' and vim.fn.mode() == 'i'")
  end, "gc did not open the comment editor")
  screen:input("Looks good<C-CR>")
  h.wait(screen, function()
    return screen:exec("return #_G.sent == 1")
  end, "comment was not posted to the mocked API")
  lib.eq({
    body = "Looks good",
    position = {
      base_sha = base,
      start_sha = base,
      head_sha = head,
      position_type = "text",
      old_path = "a.txt",
      new_path = "a.txt",
      new_line = 1,
    },
  }, screen:exec("return _G.sent[1].body"))

  screen:input("gD")
  h.wait(screen, function()
    return screen:exec(
      "return vim.fn.search('My earlier reply', 'nw') > 0 and vim.bo.buftype == 'nofile'"
    )
  end, "existing comments were not shown")
  screen:input("r")
  h.wait(screen, function()
    return screen:exec("return vim.bo.buftype == 'nofile' and vim.fn.mode() == 'i'")
  end, "reply editor did not open")
  screen:input("Reply<C-CR>")
  h.wait(screen, function()
    return screen:exec(
      "return _G.sent[2] and _G.sent[2].path == 'merge_requests/42/discussions/thread-42/notes'"
    )
  end, "reply did not target the existing discussion")

  screen:exec([[
    _G.mr.diff_refs = vim.tbl_extend('force', _G.refs, { head_sha = string.rep('a', 40) })
    _G.notes = {}
    vim.notify = function(msg) _G.notes[#_G.notes + 1] = msg end
  ]])
  screen:input("gA")
  h.wait(screen, function()
    return screen:exec("return _G.notes[1] and _G.notes[1]:find('MR diff changed', 1, true) ~= nil")
  end, "approval did not detect a new MR revision")
  lib.eq(2, screen:exec("return #_G.sent"))
  screen:exec("_G.mr.diff_refs = _G.refs")
  screen:input("gA")
  h.wait(screen, function()
    return screen:exec("return _G.sent[3] and _G.sent[3].path == 'merge_requests/42/approve'")
  end, "approval did not reach the API")
  lib.eq({ sha = head }, screen:exec("return _G.sent[3].body"))
  screen:exec("_G.cancel_picker = true")
  screen:input("<Esc>")
  h.wait(screen, function()
    return screen:exec(
      "return vim.bo.filetype == 'codediff-explorer' and vim.api.nvim_get_current_tabpage() ~= _G.scm_tab"
    )
  end, "Esc inside the diff did not return to its file list")
  screen:input("<Esc>")
  h.wait(screen, function()
    return screen:exec(
      "return vim.api.nvim_get_current_tabpage() == _G.scm_tab and #_G.choices >= 4"
    )
  end, "Esc from the list did not reopen the MR picker at Source Control")
  lib.eq("main", vim.trim(h.git(dir, "branch", "--show-current")))
  screen:close()
end)
