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
    vim.system = function(args, opts, cb)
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
    return screen:exec("return _G.events.notices[3] ~= nil")
  end, "sign-in error was not shown")
  local message = screen:exec("return _G.events.notices[3]")
  lib.ok(message:find("<APPLICATION_ID>", 1, true) ~= nil)
  lib.ok(not message:find("private-details", 1, true))
  lib.eq(0, screen:exec("return _G.events.done"))
  screen:exec("_G.login(); _G.complete({ code = 0 })")
  h.wait(screen, function()
    return screen:exec("return _G.events.done == 1")
  end, "the picker did not resume after browser sign-in")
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
      return s and s.layout == 'inline' and not s.refresh.loading and vim.api.nvim_get_current_line() == 'new'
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
