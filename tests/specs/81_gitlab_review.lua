local lib = require("lib")
local h = require("support")

local function token_fixture(screen, picker)
  screen:exec([[
    local client = require('core.gitlab-client')
    client.token_login_supported = function() return true end
    _G.calls, _G.callbacks, _G.notices, _G.finished, _G.killed = {}, {}, {}, 0, 0
    _G.origin = vim.api.nvim_get_current_win()
    for _, name in ipairs({'GITLAB_TOKEN', 'GITLAB_ACCESS_TOKEN', 'OAUTH_TOKEN'}) do vim.env[name] = nil end
    vim.notify = function(message) table.insert(_G.notices, message) end
    local system = vim.system
    vim.system = function(args, opts, cb)
      if args[1] ~= 'glab' then return system(args, opts, cb) end
      table.insert(_G.calls, { args = args, opts = opts })
      table.insert(_G.callbacks, cb)
      return { kill = function() _G.killed = _G.killed + 1 end }
    end
    vim.ui.open = function(url) _G.url = url; return {} end
    require('core.gitlab-auth-setup').input_token = function() return _G.token end
    _G.login = function()
      client.login({host = 'gitlab.invalid', root = vim.fn.getcwd()}, function() _G.finished = _G.finished + 1 end)
    end
  ]])
  if picker then
    screen:exec([[
      local client = require('core.gitlab-client')
      client.available = function() return true end
      client.pages = function(_, _, done)
        if _G.authorized then
          done(nil, { { iid = 1, title = 'Read-only fixture', source_branch = 'feature', target_branch = 'main' } })
        else
          done('GitLab request failed (HTTP 401)', nil, '401')
        end
      end
      vim.ui.select = function(items, _, done)
        if type(items[1]) == 'string' then done(items[1]) else
          _G.reloaded = vim.api.nvim_get_current_win() == _G.origin
          done(nil) -- never open or write to an actual MR
        end
      end
      require('core.gitlab-review').pick({host = 'gitlab.invalid', project = 'group/project', root = vim.fn.getcwd()}, _G.origin)
    ]])
  else
    screen:exec("_G.login()")
  end
  h.wait(screen, function()
    return h.find_on_screen(screen, "Create a personal access token") ~= nil
  end, "lasting token sign-in guide did not open")
end

local function submit_token(screen, count)
  screen:exec("_G.token = 'glpat-fixture-token-123456789'")
  screen:input("<CR>")
  h.wait(screen, function()
    return screen:exec("return #_G.calls") == count
  end, "token was not submitted")
end

local function verify_token(screen, start)
  screen:exec("_G.callbacks[" .. start .. "]({ code = 0 })")
  h.wait(screen, function()
    return screen:exec("return #_G.calls") == start + 1
  end, "secure storage preference was not saved")
  screen:exec("_G.callbacks[" .. (start + 1) .. "]({ code = 0 })")
  h.wait(screen, function()
    return screen:exec("return #_G.calls") == start + 2
  end, "read-only token verification did not start")
end

lib.test(
  "GitLab token sign-in opens the token page, uses private stdin and verifies access",
  function()
    local screen = h.nvim(h.tmpdir())
    token_fixture(screen)
    lib.eq(
      "https://gitlab.invalid/-/user_settings/personal_access_tokens?name=Neovim%20MR%20review&scopes=api",
      screen:exec("return _G.url")
    )
    lib.eq(0, screen:exec("return #_G.calls"), "no OAuth or config process before entering a token")
    screen:exec("_G.login(); vim.system({'git', '--version'}, {text=true}):wait()")
    lib.eq(0, screen:exec("return #_G.calls"), "duplicate login must focus the same guide")
    submit_token(screen, 1)
    local command = screen:exec("return _G.calls[1]")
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
      "--stdin",
      "--use-keyring",
    }, command.args)
    lib.eq("glpat-fixture-token-123456789\n", command.opts.stdin)
    lib.eq({
      GITLAB_HOST = "gitlab.invalid",
      GITLAB_API_HOST = "gitlab.invalid",
      GLAB_API_PROTOCOL = "https",
      GLAB_USE_KEYRING = "true",
      GLAB_DEBUG = "false",
    }, command.opts.env)
    lib.ok(not vim.inspect(command.args):find("glpat-", 1, true))
    lib.ok(not vim.inspect(command.opts.env):find("glpat-", 1, true))
    screen:input("oi<CR>")
    screen:exec("return true")
    lib.eq(1, screen:exec("return #_G.calls"), "pending sign-in must not overlap")
    verify_token(screen, 1)
    lib.eq(
      { "glab", "config", "set", "use_keyring", "true", "-g", "--host", "gitlab.invalid" },
      screen:exec("return _G.calls[2].args")
    )
    lib.eq(
      { "glab", "api", "--hostname", "gitlab.invalid", "user" },
      screen:exec("return _G.calls[3].args")
    )
    lib.eq(0, screen:exec("return _G.finished"), "storing a token is not proof that it works")
    screen:exec([[_G.callbacks[3]({code=0, stdout='{"id":11}', stderr=''})]])
    h.wait(screen, function()
      return screen:exec("return _G.finished == 1")
    end, "verified token did not resume the MR picker")
    lib.ok(h.find_on_screen(screen, "GitLab token sign-in") == nil)
    lib.ok(not screen:exec("return table.concat(_G.notices, '\\n')"):find("glpat-", 1, true))
    screen:close()
  end
)

lib.test("GitLab token guide keeps browser, login and verification failures visible", function()
  local screen = h.nvim(h.tmpdir())
  token_fixture(screen)
  screen:exec("vim.ui.open = function() return nil, 'private-details' end")
  screen:input("o")
  h.wait(screen, function()
    return h.find_on_screen(screen, "Could not open the browser") ~= nil
  end, "browser error disappeared")
  screen:exec("_G.token = nil")
  screen:input("<CR>")
  screen:exec("_G.token = '  '")
  screen:input("<CR>")
  screen:exec("return true")
  lib.eq(0, screen:exec("return #_G.calls"), "empty or cancelled input must not sign in")
  submit_token(screen, 1)
  screen:exec("_G.callbacks[1]({code=1, stderr='private-details glpat-fixture-token-123456789'})")
  h.wait(screen, function()
    return h.find_on_screen(screen, "Sign-in failed") ~= nil
  end, "login failure disappeared")
  lib.ok(h.find_on_screen(screen, "private-details") == nil)
  lib.ok(h.find_on_screen(screen, "glpat-fixture") == nil)
  submit_token(screen, 2)
  screen:exec("_G.callbacks[2]({code=124, stderr='private-details'})")
  h.wait(screen, function()
    return h.find_on_screen(screen, "timed out") ~= nil
  end, "login timeout disappeared")
  submit_token(screen, 3)
  verify_token(screen, 3)
  screen:exec("_G.callbacks[5]({code=1, stderr='HTTP 401 private-details'})")
  h.wait(screen, function()
    return h.find_on_screen(screen, "Token verification failed") ~= nil
  end, "invalid token was accepted or verification error disappeared")
  lib.eq(0, screen:exec("return _G.finished"))
  screen:input("<Esc>")
  h.wait(screen, function()
    return h.find_on_screen(screen, "GitLab token sign-in") == nil
  end, "Esc did not close the guide")
  screen:close()
end)

lib.test(
  "GitLab token entry is masked, absent from buffers and history, and safely cancelled",
  function()
    local screen = h.nvim(h.tmpdir())
    token_fixture(screen)
    -- Use the real native secret prompt, not Snacks input (which stores input history).
    screen:exec(
      "package.loaded['core.gitlab-auth-setup'] = nil; _G.history = vim.fn.histnr('input')"
    )
    screen:input("<Esc>")
    screen:exec("_G.login()")
    screen:input("<CR>")
    h.wait(screen, function()
      return h.find_on_screen(screen, "GitLab personal access token:") ~= nil
    end, "native secret prompt did not open")
    screen:input("glpat-masked-fixture")
    h.wait(screen, function()
      return h.find_on_screen(screen, "*****") ~= nil
    end, "token was not masked")
    lib.ok(h.find_on_screen(screen, "glpat-masked-fixture") == nil)
    lib.ok(screen:exec([[
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(buf) and table.concat(vim.api.nvim_buf_get_lines(buf,0,-1,false),'\n'):find('glpat-masked-fixture',1,true) then return false end
    end
    return true
  ]]))
    screen:input("<Esc>")
    h.wait(screen, function()
      return screen:exec("return vim.fn.getcmdtype() == ''")
    end, "Esc did not cancel the secret prompt")
    lib.eq(0, screen:exec("return #_G.calls"))
    screen:input("i")
    h.wait(screen, function()
      return h.find_on_screen(screen, "GitLab personal access token:") ~= nil
    end, "secret prompt did not reopen")
    screen:input("glpat-masked-fixture<CR>")
    h.wait(screen, function()
      return screen:exec("return #_G.calls == 1")
    end, "secret prompt did not submit")
    lib.eq("glpat-masked-fixture\n", screen:exec("return _G.calls[1].opts.stdin"))
    lib.eq(screen:exec("return _G.history"), screen:exec("return vim.fn.histnr('input')"))
    screen:input("<Esc>")
    h.wait(screen, function()
      return screen:exec("return _G.killed == 1")
    end, "cancel did not stop the pending sign-in")
    screen:exec("_G.callbacks[1]({code=0}); return true")
    screen:exec("return true")
    lib.eq(0, screen:exec("return _G.finished"))
    lib.eq(
      1,
      screen:exec("return #_G.calls"),
      "cancelled completion must not save config or verify"
    )
    screen:close()
  end
)

lib.test("GitLab token sign-in reloads the MR picker in its original window", function()
  local screen = h.nvim(h.tmpdir())
  token_fixture(screen, true)
  submit_token(screen, 1)
  verify_token(screen, 1)
  screen:exec([[_G.authorized = true; _G.callbacks[3]({code=0, stdout='{"id":11}'})]])
  h.wait(screen, function()
    return screen:exec("return _G.reloaded == true")
  end, "verified sign-in did not reload the original MR picker")
  screen:close()
end)

lib.test("GitLab token sign-in refuses environment credential overrides", function()
  local screen = h.nvim(h.tmpdir())
  token_fixture(screen)
  screen:exec("vim.env.GITLAB_TOKEN = 'fixture-env-secret'")
  screen:exec("_G.token = 'glpat-fixture-token-123456789'")
  screen:input("<CR>")
  h.wait(screen, function()
    return h.find_on_screen(screen, "environment variable overrides glab") ~= nil
  end, "credential override was not explained")
  lib.eq(0, screen:exec("return #_G.calls"))
  lib.ok(h.find_on_screen(screen, "fixture-env-secret") == nil)
  screen:close()
end)

lib.test(
  "GitLab token sign-in rejects an old CLI and keeps secure storage failures visible",
  function()
    local screen = h.nvim(h.tmpdir())
    token_fixture(screen)
    screen:exec([[
    require('core.gitlab-client').token_login_supported = function() return false end
    _G.token = 'glpat-fixture-token-123456789'
  ]])
    screen:input("<CR>")
    h.wait(screen, function()
      return h.find_on_screen(screen, "glab 1.135 or newer") ~= nil
    end, "old glab must not receive a token")
    lib.eq(0, screen:exec("return #_G.calls"))
    screen:exec("require('core.gitlab-client').token_login_supported = function() return true end")
    submit_token(screen, 1)
    screen:exec("_G.callbacks[1]({code=0})")
    h.wait(screen, function()
      return screen:exec("return #_G.calls == 2")
    end, "secure storage configuration did not start")
    screen:exec("_G.callbacks[2]({code=1, stderr='private-details glpat-fixture-token-123456789'})")
    h.wait(screen, function()
      return h.find_on_screen(screen, "Could not finish secure credential setup") ~= nil
    end, "secure storage failure disappeared")
    lib.eq(2, screen:exec("return #_G.calls"), "failed storage must not verify or resume MRs")
    lib.eq(0, screen:exec("return _G.finished"))
    lib.ok(h.find_on_screen(screen, "glpat-fixture") == nil)
    screen:close()
  end
)

lib.test("GitLab token verification ignores late success after cancellation", function()
  local screen = h.nvim(h.tmpdir())
  token_fixture(screen)
  submit_token(screen, 1)
  verify_token(screen, 1)
  screen:input("<Esc>")
  h.wait(screen, function()
    return h.find_on_screen(screen, "GitLab token sign-in") == nil
  end, "verification could not be cancelled")
  screen:exec([[_G.callbacks[3]({code=0, stdout='{"id":11}'})]])
  screen:exec("return true")
  lib.eq(0, screen:exec("return _G.finished"))
  screen:exec("_G.login()")
  h.wait(screen, function()
    return h.find_on_screen(screen, "Create a personal access token") ~= nil
  end, "cancellation did not allow a new sign-in attempt")
  screen:close()
end)

lib.test("GitLab project API encodes namespace slashes as a single project parameter", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    local system = vim.system
    _G.api_calls = {}
    vim.system = function(args, opts, cb)
      if args[1] ~= 'glab' then return system(args, opts, cb) end
      table.insert(_G.api_calls, args)
      cb({code=0, stdout='[]'})
      return {}
    end
    require('core.gitlab-client').pages({host='gitlab.invalid', project='company/packages/project', root=vim.fn.getcwd()},
      'merge_requests?state=opened', function(err, items)
        assert(not err and #items == 0)
        _G.api_done = true
      end)
  ]])
  h.wait(screen, function()
    return screen:exec("return _G.api_done == true")
  end, "project API did not finish")
  lib.eq({
    "glab",
    "api",
    "--hostname",
    "gitlab.invalid",
    "projects/company%2fpackages%2fproject/merge_requests?state=opened&per_page=100&page=1",
  }, screen:exec("return _G.api_calls[1]"))
  screen:close()
end)

lib.test("GitLab comment deletion sends DELETE and accepts a 204 without JSON", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.system = function(args, opts, cb)
      _G.deletion = { args = args, has_input = opts.stdin ~= nil }
      cb({ code = 0, stdout = "" })
    end
    require('core.gitlab-client').api({ host = 'gitlab.invalid', project = 'team/project' },
      'merge_requests/42/discussions/thread/notes/91', { method = 'DELETE' },
      function(err) _G.deleted = err or true end)
  ]])
  h.wait(screen, function()
    return screen:exec("return _G.deleted == true")
  end, "the empty response from DELETE was not treated as success")
  lib.eq({
    args = {
      "glab",
      "api",
      "--hostname",
      "gitlab.invalid",
      "--method",
      "DELETE",
      "projects/team%2fproject/merge_requests/42/discussions/thread/notes/91",
    },
    has_input = false,
  }, screen:exec("return _G.deletion"))
  screen:close()
end)

lib.test("GitLab comment edits send a PUT body to the exact note", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.system = function(args, opts, cb)
      _G.update = { args = args, input = vim.json.decode(opts.stdin) }
      cb({ code = 0, stdout = '{"id":91}' })
    end
    require('core.gitlab-client').api({ host = 'gitlab.invalid', project = 'team/project' },
      'merge_requests/42/discussions/thread/notes/91', { method = 'PUT', body = { body = 'Edited' } },
      function(err, note) _G.updated = err or note.id end)
  ]])
  h.wait(screen, function()
    return screen:exec("return _G.updated == 91")
  end, "the comment update did not finish")
  lib.eq({
    args = {
      "glab",
      "api",
      "--hostname",
      "gitlab.invalid",
      "--method",
      "PUT",
      "--input",
      "-",
      "projects/team%2fproject/merge_requests/42/discussions/thread/notes/91",
    },
    input = { body = "Edited" },
  }, screen:exec("return _G.update"))
  screen:close()
end)

lib.test("GitLab approval revocation uses a bodyless POST", function()
  local screen = h.nvim(h.tmpdir())
  screen:exec([[
    vim.system = function(args, opts, cb)
      _G.unapprove = { args = args, has_input = opts.stdin ~= nil }
      cb({ code = 0, stdout = "" })
    end
    require('core.gitlab-client').api({ host = 'gitlab.invalid', project = 'team/project' },
      'merge_requests/42/unapprove', { method = 'POST' }, function(err) _G.revoked = err or true end)
  ]])
  h.wait(screen, function()
    return screen:exec("return _G.revoked == true")
  end, "a successful revocation with no response body did not finish")
  lib.eq({
    args = {
      "glab",
      "api",
      "--hostname",
      "gitlab.invalid",
      "--method",
      "POST",
      "projects/team%2fproject/merge_requests/42/unapprove",
    },
    has_input = false,
  }, screen:exec("return _G.unapprove"))
  screen:close()
end)

for _, code in ipairs({ "401", "403", "404", "500", "network" }) do
  local status = code
  lib.test("GitLab MR picker distinguishes authentication from " .. status .. " errors", function()
    local screen = h.nvim(h.tmpdir())
    screen:exec(
      [[
      local status = ...
      local client = require('core.gitlab-client')
      _G.signins = 0
      client.available = function() return true end
      client.pages = function(_, _, done)
        done('GitLab request failed', nil, status ~= 'network' and status or nil)
      end
      client.login = function() _G.signins = _G.signins + 1 end
      vim.ui.select = function(items, opts, done)
        _G.error_choices, _G.error_title, _G.error_choose = items, opts.prompt, done
      end
      vim.ui.open = function(url) _G.project_url = url; return {} end
      require('core.gitlab-review').pick({ host='gitlab.invalid', project='company/packages/project', root=vim.fn.getcwd() }, vim.api.nvim_get_current_win())
    ]],
      { status }
    )
    h.wait(screen, function()
      return screen:exec("return _G.error_choices ~= nil")
    end, "error actions were not shown")
    local choices = screen:exec("return _G.error_choices")
    lib.eq(status == "401" and "Sign in to gitlab.invalid with a token" or "Retry", choices[1])
    lib.ok(
      screen:exec(
        "return _G.error_title:find('gitlab.invalid/company/packages/project',1,true) ~= nil"
      )
    )
    lib.eq(0, screen:exec("return _G.signins"), "an API failure must not start authentication")
    if status == "404" then
      lib.ok(
        screen:exec("return _G.error_title:find('repository path or project access',1,true) ~= nil")
      )
      screen:exec("_G.error_choose('Open project in browser')")
      h.wait(screen, function()
        return screen:exec("return _G.project_url ~= nil")
      end, "project access check did not open in the browser")
      lib.eq(
        "https://gitlab.invalid/company/packages/project",
        screen:exec("return _G.project_url")
      )
      lib.eq(0, screen:exec("return _G.signins"))
    end
    screen:close()
  end)
end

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
       lines.old[11] == nil and lines.new[14] == nil, lines.context.old[11], lines.context.new[16] }
  ]=])
  lib.eq({ "", "before", "", "after", "extra", true, 14, 13 }, result)
  screen:close()
end)

lib.test("GitLab MR picker keeps wide and short rows in aligned columns", function()
  local screen = h.nvim(h.repo({ ["a.txt"] = { "test" } }))
  screen:exec([[
    local client = require('core.gitlab-client')
    client.available = function() return true end
    client.pages = function(_, _, done)
      local now = os.date('!%Y-%m-%dT%H:%M:%SZ', os.time() - 86400 * 2)
      done(nil, {
        { iid = 7, title = ('漢字'):rep(90), author = { name = 'Long Title Author' },
          source_branch = 'feature', target_branch = 'release', created_at = now },
        { iid = 128, draft = true, title = 'Short title', author = { name = 'Short Title Author' },
          source_branch = 'example', target_branch = 'main', created_at = now },
      })
    end
    require('core.gitlab-review').pick({ host = 'gitlab.invalid', project = 'example/project' },
      vim.api.nvim_get_current_win())
  ]])
  h.wait(screen, function()
    return h.find_on_screen(screen, "Long Title Author") ~= nil
      and h.find_on_screen(screen, "Short Title Author") ~= nil
  end, "the real Snacks picker did not render both MR rows")
  lib.eq(
    { true, true, true },
    screen:exec([[
      local picker = Snacks.picker.get({ source = 'select' })[1]
      local function column(row, text)
        local start = assert(row:find(text, 1, true))
        return vim.fn.strdisplaywidth(row:sub(1, start - 1))
      end
      local lines = vim.api.nvim_buf_get_lines(picker.list.win.buf, 0, 2, false)
      local long, short = lines[1], lines[2]
      if short:find('Long Title Author', 1, true) then long, short = short, long end
      return { vim.api.nvim_win_get_width(picker.list.win.win) > vim.o.columns * 0.85,
        column(long, 'Long Title Author') == column(short, 'Short Title Author'),
        column(long, '2 days ago') == column(short, '2 days ago') }
    ]])
  )
end)

lib.test(
  "GitLab MR picker switches between search and selection and confirms closing in orange",
  function()
    local screen = h.nvim(h.repo({ ["a.txt"] = { "test" } }))
    screen:exec([[
    local client = require('core.gitlab-client')
    client.available = function() return true end
    client.pages = function(_, _, done)
      done(nil, {
        { iid = 1, title = 'Alpha request', source_branch = 'alpha', target_branch = 'main' },
        { iid = 2, title = 'Beta request', source_branch = 'beta', target_branch = 'main' },
      })
    end
    _G.requests = {}
    client.api = function(ctx, path, opts, done)
      assert(ctx.project == 'example/project')
      table.insert(_G.requests, { path = path, method = opts.method, body = opts.body })
      _G.release_close = function() done(nil, { iid = 2, state = 'closed' }) end
    end
    require('core.gitlab-review').pick({ host = 'gitlab.invalid', project = 'example/project' },
      vim.api.nvim_get_current_win())
  ]])
    local function at(window, mode)
      return screen:exec(
        [[
      local window, mode = ...
      local picker = Snacks.picker.get({ source = 'select' })[1]
      return picker and vim.api.nvim_get_current_win() == picker[window].win.win
        and vim.fn.mode() == mode
    ]],
        { window, mode }
      )
    end
    h.wait(screen, function()
      return at("list", "n") and h.find_on_screen(screen, "Beta request") ~= nil
    end, "the MR picker did not start in normal-mode selection")
    screen:input("/")
    h.wait(screen, function()
      return at("input", "i")
    end, "/ did not start searching")
    screen:input("Beta")
    h.wait(screen, function()
      return h.find_on_screen(screen, "Alpha request") == nil
    end, "search did not filter the MR list")
    screen:input("<Esc>")
    h.wait(screen, function()
      return at("list", "n")
    end, "Esc closed search instead of moving to the list")
    screen:input("/")
    h.wait(screen, function()
      return at("input", "i") and screen:exec("return vim.api.nvim_get_current_line() == 'Beta'")
    end, "/ did not return to the existing search")
    screen:input("<Esc>")
    h.wait(screen, function()
      return at("list", "n")
    end, "Esc did not return to selection")
    local function close_prompt()
      screen:input("c")
      h.wait(screen, function()
        return h.find_on_screen(screen, "Close GitLab MR !2?") ~= nil
          and screen:exec([[
          return vim.wo.winhighlight:find('FloatBorder:GitLabReviewClose', 1, true) ~= nil
            and vim.api.nvim_get_hl(0, { name = 'GitLabReviewClose' }).fg == 0xd08770
        ]])
      end, "c did not ask in orange about the selected MR")
    end
    close_prompt()
    screen:input("n")
    h.wait(screen, function()
      return at("list", "n")
    end, "cancel did not return to the MR list")
    lib.eq({}, screen:exec("return _G.requests"), "cancel must not close an MR")
    close_prompt()
    screen:input("y")
    h.wait(screen, function()
      return screen:exec("return _G.release_close ~= nil")
    end, "confirm did not send the close request")
    lib.eq({
      { path = "merge_requests/2", method = "PUT", body = { state_event = "close" } },
    }, screen:exec("return _G.requests"))
    screen:exec("_G.release_close()")
    h.wait(screen, function()
      return at("list", "n") and h.find_on_screen(screen, "Beta request") == nil
    end, "the closed MR was not removed from the list")
    screen:input("/")
    h.wait(screen, function()
      return at("input", "i")
    end, "search did not reopen after closing an MR")
    screen:input("<BS><BS><BS><BS>")
    h.wait(screen, function()
      return h.find_on_screen(screen, "Alpha request") ~= nil
        and h.find_on_screen(screen, "Beta request") == nil
    end, "refresh did not preserve the other open MR")
    screen:close()
  end
)

lib.test(
  "GitLab MR picker d confirms marked rows together and keeps failed closures visible",
  function()
    local screen = h.nvim(h.repo({ ["a.txt"] = { "test" } }))
    screen:exec([[
    local client = require('core.gitlab-client')
    client.available = function() return true end
    client.pages = function(_, _, done)
      done(nil, {
        { iid = 1, title = 'Alpha request', source_branch = 'alpha', target_branch = 'main' },
        { iid = 2, title = 'Beta request', source_branch = 'beta', target_branch = 'main' },
        { iid = 3, title = 'Gamma request', source_branch = 'gamma', target_branch = 'main' },
      })
    end
    _G.requests, _G.notes = {}, {}
    vim.notify = function(msg) table.insert(_G.notes, msg) end
    client.api = function(_, path, opts, done)
      assert(opts.method == 'PUT' and opts.body.state_event == 'close')
      table.insert(_G.requests, path)
      if path == 'merge_requests/2' then
        done('GitLab request failed (HTTP 403)')
      else
        done(nil, {})
      end
    end
    require('core.gitlab-review').pick({ host = 'gitlab.invalid', project = 'example/project' },
      vim.api.nvim_get_current_win())
  ]])
    h.wait(screen, function()
      return h.find_on_screen(screen, "Gamma request") ~= nil
    end, "the MR list did not load")
    h.wait(screen, function()
      return screen:exec([[
      local picker = Snacks.picker.get({ source = 'select' })[1]
      return picker and vim.api.nvim_get_current_win() == picker.list.win.win and vim.fn.mode() == 'n'
    ]])
    end, "the MR picker did not start in selection mode")
    screen:input("<Tab><Tab>d")
    h.wait(screen, function()
      return h.find_on_screen(screen, "Close 2 GitLab merge requests?") ~= nil
        and h.find_on_screen(screen, "!1 · Alpha request") ~= nil
        and h.find_on_screen(screen, "!2 · Beta request") ~= nil
    end, "d did not ask about the marked MRs")
    lib.eq({}, screen:exec("return _G.requests"), "no MR should close before confirmation")
    screen:input("y")
    h.wait(screen, function()
      return h.find_on_screen(screen, "Alpha request") == nil
        and h.find_on_screen(screen, "Beta request") ~= nil
        and h.find_on_screen(screen, "Gamma request") ~= nil
        and screen:exec(
          "return table.concat(_G.notes, '\\n'):find('Closed 1 of 2 merge requests. Failed: !2', 1, true) ~= nil"
        )
    end, "a partial failure did not keep the failed and unmarked MRs in the list")
    lib.eq({ "merge_requests/1", "merge_requests/2" }, screen:exec("return _G.requests"))
    screen:close()
  end
)

lib.test("GitLab MR picker Cmd+L hands the highlighted MR to the agent pane", function()
  local screen = h.nvim(h.repo({ ["a.txt"] = { "test" } }))
  screen:exec([[
    vim.env.HERDR_PANE_ID = 'test-pane'
    local system = vim.system
    _G.handoffs = {}
    vim.system = function(cmd, opts, callback)
      if cmd[1]:match('/send%-ref%.sh$') then
        table.insert(_G.handoffs, cmd[2])
        callback({ code = 0, stdout = '', stderr = '' })
        return {}
      end
      return system(cmd, opts, callback)
    end
    local client = require('core.gitlab-client')
    client.available = function() return true end
    client.pages = function(_, _, done)
      done(nil, {
        { iid = 10, title = 'Alpha request', source_branch = 'feat/alpha', target_branch = 'main' },
        { iid = 11, title = 'Beta request', source_branch = 'feat/beta', target_branch = 'release' },
      })
    end
    require('core.gitlab-review').pick({ host = 'gitlab.invalid', project = 'team/example' },
      vim.api.nvim_get_current_win())
  ]])
  h.wait(screen, function()
    return h.find_on_screen(screen, "Beta request") ~= nil
  end, "the MR list did not load")
  screen:input("j<D-l>")
  h.wait(screen, function()
    return screen:exec("return #_G.handoffs == 1")
  end, "Cmd+L did not send the highlighted MR to the agent")
  screen:input("/Alpha")
  h.wait(screen, function()
    return screen:exec([[
      local p = Snacks.picker.get({ source = 'select' })[1]
      local item = p and p:current()
      return item and item.item.iid == 10 and vim.fn.mode() == 'i'
    ]])
  end, "search did not highlight the other MR")
  screen:input("<D-l>")
  h.wait(screen, function()
    return screen:exec("return #_G.handoffs == 2")
  end, "Cmd+L did not use the search highlight")
  lib.eq({
    'Review merging "feat/beta" -> "release" on project "team/example" (merge request !11). ',
    'Review merging "feat/alpha" -> "main" on project "team/example" (merge request !10). ',
  }, screen:exec("return _G.handoffs"))
  screen:close()
end)

lib.test("GitLab MR review uses the server file list and rejects a stale approval", function()
  local dir = h.repo({ ["a.txt"] = { "old", "member()", "member definition", "outside the hunk" } })
  local base = vim.trim(h.git(dir, "rev-parse", "HEAD"))
  h.git(dir, "checkout", "-qb", "feature")
  h.write(
    dir .. "/a.txt",
    { "new", "inserted", "member()", "member definition", "outside the hunk" }
  )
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
    _G.sent, _G.choices, _G.deletes, _G.confirms, _G.edits = {}, {}, {}, {}, {}
    _G.progress, _G.hidden = {}, {}
    Snacks.notifier.notify = function(msg, _, opts)
      if opts and opts.timeout == false then
        table.insert(_G.progress, msg)
        return #_G.progress
      end
    end
    Snacks.notifier.hide = function(id)
      _G.hidden[id] = true
    end
    _G.refs = { base_sha = base, start_sha = base, head_sha = head }
    _G.mr = { iid = 42, state = 'opened', title = 'Fix payment', source_branch = 'feature',
      target_branch = 'release', author = { name = 'Ada' }, diff_refs = _G.refs,
      web_url = 'https://gitlab.invalid/canonical/project/-/merge_requests/42',
      created_at = os.date('!%Y-%m-%dT%H:%M:%SZ', os.time() - 7200) }
    client.api = function(ctx, path, opts, done)
      assert(ctx.host == 'gitlab.invalid' and ctx.project == 'company/packages/project')
      if opts and opts.method == 'DELETE' then
        assert(path == 'merge_requests/42/discussions/posted/notes/103', path)
        _G.deletes[#_G.deletes + 1] = path
        done(nil, {})
      elseif opts and opts.method == 'PUT' then
        assert(path == 'merge_requests/42/discussions/thread-42/notes/102'
          or path == 'merge_requests/42/discussions/own-old/notes/105', path)
        _G.edits[path] = opts.body
        if _G.hold_save then
          _G.release_save = function()
            _G.hold_save = nil
            done(nil, {})
          end
        else
          done(nil, {})
        end
      elseif opts and (opts.body or opts.method == 'POST') then
        table.insert(_G.sent, { path = path, body = opts.body, method = opts.method })
        if _G.hold_post then
          _G.release_post = function(err)
            _G.hold_post = nil
            done(err, {})
          end
        else
          done(nil, {})
        end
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
        done(nil, { { old_path = 'a.txt', new_path = 'a.txt', diff = '@@ -1,3 +1,4 @@\n-old\n+new\n+inserted\n member()\n member definition\n' } })
      else
        assert(path:match('/discussions$'), path)
        _G.discussion_reads = (_G.discussion_reads or 0) + 1
        local threads = { { id = 'thread-42', notes = {
          { id = 101, author = { id = 12, name = 'Grace' }, body = 'Can you explain this?',
            position = vim.tbl_extend('force', _G.refs, { old_path = 'a.txt', new_path = 'a.txt', new_line = 1 }) },
          { id = 102, author = { id = 11, name = 'Me' },
            body = (_G.edits['merge_requests/42/discussions/thread-42/notes/102'] or {}).body or 'My earlier reply' },
        } }, { id = 'old-thread', notes = {
          { id = 104, author = { id = 13, name = 'Another reviewer' }, body = 'Comment on the removed line',
            position = vim.tbl_extend('force', _G.refs, { old_path = 'a.txt', new_path = 'a.txt', old_line = 1 }) },
        } } }
        if _G.sent[1] and #_G.deletes == 0 then
          local posted = _G.sent[1].body
          threads[#threads + 1] = { id = 'posted', notes = {
            { id = 103, author = { id = 11, name = 'Me' }, body = posted.body, position = posted.position },
          } }
        end
        if _G.sent[3] then
          local posted = _G.sent[3].body
          threads[#threads + 1] = { id = 'own-old', notes = {
            { id = 105, author = { id = 11, name = 'Me' }, position = posted.position,
              body = (_G.edits['merge_requests/42/discussions/own-old/notes/105'] or {}).body or posted.body },
          } }
        end
        for i = 6, #_G.sent do
          local posted = _G.sent[i].body
          threads[#threads + 1] = { id = 'context-' .. i, notes = {
            { id = 100 + i, author = { id = 11, name = 'Me' }, position = posted.position, body = posted.body },
          } }
        end
        if _G.hold_lookup then
          _G.release_lookup = function()
            _G.hold_lookup = nil
            done(nil, threads)
          end
        else
          done(nil, threads)
        end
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
    vim.fn.confirm = function(prompt)
      table.insert(_G.confirms, prompt)
      return 1
    end
    vim.ui.open = function(url) _G.browser_url = url; return {} end
    vim.env.HERDR_PANE_ID = 'test-pane'
    _G.handoffs = {}
    local system = vim.system
    vim.system = function(cmd, opts, callback)
      if cmd[1]:match('/send%-ref%.sh$') then
        table.insert(_G.handoffs, cmd[2])
        callback({ code = 0, stdout = '', stderr = '' })
        return {}
      end
      return system(cmd, opts, callback)
    end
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
      if not s or not s.panel.data.snapshot or not s.back or not s.stored_diff_result then return false end
      if not s.refresh or s.refresh.loading or s.refresh.running then return false end
      if vim.fn.bufname():find('CodeDiff Explorer', 1, true) == nil then return false end
      local files = s.panel.data.status_result.unstaged
      return #files == 1 and files[1].path == 'a.txt' and vim.wo.winbar:find('Approve', 1, true) ~= nil
    ]])
  end, "m did not open the server's review with the changed-files list focused")
  screen:exec([[
    for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      if line:find('a.txt', 1, true) then vim.api.nvim_win_set_cursor(0, { i, 0 }) end
    end
  ]])
  screen:input("<D-l>")
  h.wait(screen, function()
    return screen:exec("return #_G.handoffs == 1")
  end, "Cmd+L on the review file list sent nothing")
  lib.eq("Sign in to gitlab.invalid with a token", screen:exec("return _G.choices[1]"))
  lib.ok(screen:exec("return _G.choices[2]:find('feature → release', 1, true) ~= nil"))
  lib.ok(screen:exec("return _G.choices[2]:find('2 hours ago', 1, true) ~= nil"))
  lib.eq(
    { "Loading merge requests…", "Loading merge requests…", "Loading merge request !42…" },
    screen:exec("return _G.progress")
  )
  lib.eq({ true, true, true }, screen:exec("return _G.hidden"))
  lib.ok(screen:exec("return vim.wo.winbar:find('%#GitLabReviewApprove#', 1, true) ~= nil"))
  screen:input("gr")
  h.wait(screen, function()
    return screen:exec("return _G.browser_url == _G.mr.web_url")
  end, "gr in the files pane did not open the canonical MR URL")
  screen:input("?")
  h.wait(screen, function()
    return screen:exec([[
      local lines = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
      return lines:find('Approve or revoke approval for this merge request', 1, true)
        and lines:find('Open this merge request in the browser', 1, true)
        and lines:find("review merging this branch into the project's head", 1, true)
        and lines:find('Search the text of the changed files', 1, true)
        and lines:find('Refresh this merge request', 1, true)
        and lines:find('Comment on the current line', 1, true)
        and lines:find('Comment on a removed line', 1, true)
        and lines:find('Remove one of your comments', 1, true)
        and not lines:find('Next hunk', 1, true)
        and not lines:find('Previous hunk', 1, true)
        and not lines:find('Toggle list/tree view', 1, true)
        and not lines:find('Stage all files', 1, true)
        and not lines:find('Check out or create a branch', 1, true)
    ]])
  end, "the files pane did not show review-specific shortcuts")
  lib.ok(
    screen:exec([[
    local search = require('core.review-search')
    for _, item in ipairs(search.items(search.review())) do
      if item.path == 'a.txt' and item.line == 'inserted' and item.pos[1] == 2 then return true end
    end
  ]]),
    "Cmd+Shift+J must search the merge request's version of its files"
  )
  screen:input("?")
  h.wait(screen, function()
    return screen:exec("return vim.bo.filetype == 'codediff-explorer'")
  end, "the shortcuts popup did not close")
  screen:exec([[
    require('codediff.ui.refresh').request(vim.api.nvim_get_current_tabpage(), { full = true },
      function() _G.snapshot_refreshed = true end)
  ]])
  h.wait(screen, function()
    return screen:exec([[
      local life = require('codediff.ui.lifecycle')
      local tab = vim.api.nvim_get_current_tabpage()
      local s = life.get_session(tab)
      if not _G.snapshot_refreshed or not s or not s.refresh or s.refresh.loading or s.refresh.running then return false end
      require('codediff.ui.view.actions.panes').focus_explorer({ tabpage = tab })
      return vim.api.nvim_get_current_win() == life.get_panel_view(tab).winid
    ]])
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
      return s and vim.api.nvim_get_current_win() == s.modified_win and not s.refresh.loading
    ]])
  end, "Enter did not open the changed file")
  screen:exec("vim.api.nvim_win_set_cursor(0, { 2, 0 })")
  screen:input("<D-l>")
  h.wait(screen, function()
    return screen:exec("return #_G.handoffs == 2")
  end, "Cmd+L in the review did not send a reference")
  screen:exec([[
    local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
    vim.api.nvim_set_current_win(s.original_win)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
  ]])
  screen:input("<D-l>")
  h.wait(screen, function()
    return screen:exec("return #_G.handoffs == 3")
  end, "Cmd+L on the target side did not send a reference")
  screen:exec([[
    local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
    vim.api.nvim_set_current_win(s.modified_win)
  ]])
  screen:input("gl")
  h.wait(screen, function()
    return screen:exec("return #_G.handoffs == 4")
  end, "gl did not ask the agent to review the merge")
  lib.eq({
    "@a.txt (on branch feature) ",
    "@a.txt#L2 (on branch feature) ",
    "@a.txt#L1 (on branch release) ",
    'Review merging "feature" into "main", the head of project "company/packages/project"'
      .. " (merge request !42). ",
  }, screen:exec("return _G.handoffs"))
  screen:exec("_G.mr.web_url = 'https://other.invalid/somewhere/-/merge_requests/42'")
  screen:input("gr")
  h.wait(screen, function()
    return screen:exec([[
      return _G.browser_url == 'https://gitlab.invalid/company/packages/project/-/merge_requests/42'
    ]])
  end, "gr in the diff did not fall back to the selected project's MR URL")
  h.wait(screen, function()
    return h.find_on_screen(screen, "Comment on the removed line") ~= nil
      and h.find_on_screen(screen, "My earlier reply") ~= nil
  end, "comments did not appear on both sides of the split diff")
  screen:input("t")
  h.wait(screen, function()
    return screen:exec([[
      local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
      return s and s.layout == 'inline' and not s.refresh.loading and not s.refresh.running
    ]])
  end, "t did not open the inline review")
  h.wait(screen, function()
    return h.find_on_screen(screen, "Can you explain this?") ~= nil
      and h.find_on_screen(screen, "My earlier reply") ~= nil
  end, "both authors' comments should appear below the changed line without gD")
  lib.ok(
    screen:exec([[
    local inline = require('codediff.ui.inline')
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, inline.ns_inline, 0, -1, { details = true })) do
      local rows = mark[4].virt_lines or {}
      if rows[1] and rows[1][1][1] == 'old' then
        for _, row in ipairs(rows) do
          for _, chunk in ipairs(row) do
            if chunk[1] == 'Comment on the removed line' then return true end
          end
        end
      end
    end
    return false
  ]]),
    "a deleted line should have its own box in inline mode"
  )
  screen:exec("vim.api.nvim_win_set_cursor(0, { 1, 0 })")
  screen:input("c")
  local in_draft = "return vim.bo.filetype == 'gitlab-review-comment' and vim.fn.mode() == 'i'"
  h.wait(screen, function()
    return screen:exec(in_draft)
  end, "c did not open the comment editor")
  lib.eq("My earlier reply", screen:exec("return vim.api.nvim_get_current_line()"))
  local heading_row = h.find_on_screen(screen, "Me (editing)")
  local draft_row = h.find_on_screen(screen, "My earlier reply")
  lib.ok(heading_row and draft_row, h.snapshot(screen))
  lib.eq(heading_row + 1, draft_row, "the editable text should be inside the existing comment box")
  screen:exec("_G.hold_save = true")
  screen:input(" updated<C-CR>")
  h.wait(screen, function()
    return screen:exec([[
      return _G.release_save ~= nil and vim.bo.filetype == 'gitlab-review-comment'
        and not vim.bo.modifiable and _G.progress[#_G.progress] == 'Saving comment changes…'
        and not _G.hidden[#_G.progress]
    ]])
  end, "editing did not show loading until the PUT finished")
  lib.eq(
    { body = "My earlier reply updated" },
    screen:exec([[
    return _G.edits['merge_requests/42/discussions/thread-42/notes/102']
  ]])
  )
  screen:exec("_G.release_save()")
  h.wait(screen, function()
    return h.find_on_screen(screen, "My earlier reply updated") ~= nil
      and screen:exec("return vim.bo.filetype ~= 'gitlab-review-comment'")
  end, "updated note did not replace the inline editor")
  screen:exec("vim.api.nvim_win_set_cursor(0, { 2, 0 })")
  screen:input("c")
  h.wait(screen, function()
    return screen:exec(in_draft)
  end, "c did not open an inline draft on a line without a comment")
  lib.eq("", screen:exec("return vim.api.nvim_get_current_line()"))
  screen:exec("_G.hold_post = true")
  screen:input("Looks good<C-CR>")
  h.wait(screen, function()
    return screen:exec([[
      return _G.release_post ~= nil and vim.bo.filetype == 'gitlab-review-comment'
        and not vim.bo.modifiable and _G.progress[#_G.progress] == 'Submitting comment…'
        and not _G.hidden[#_G.progress]
    ]])
  end, "the new inline draft did not show loading during submission")
  screen:exec("_G.release_post()")
  lib.eq({
    body = "Looks good",
    position = {
      base_sha = base,
      start_sha = base,
      head_sha = head,
      position_type = "text",
      old_path = "a.txt",
      new_path = "a.txt",
      new_line = 2,
    },
  }, screen:exec("return _G.sent[1].body"))
  h.wait(screen, function()
    return h.find_on_screen(screen, "Looks good") ~= nil
      and screen:exec("return vim.bo.buftype == 'nofile' and not vim.bo.modifiable")
  end, "the newly posted comment did not appear inline")
  lib.eq({}, screen:exec("return _G.confirms"), "adding a comment must not ask for confirmation")
  local function removal_prompt(delayed)
    screen:exec("vim.api.nvim_win_set_cursor(0, { 2, 0 })")
    if delayed then
      screen:exec("_G.hold_lookup = true")
    end
    screen:input("r")
    if delayed then
      h.wait(screen, function()
        return screen:exec([[
          return _G.release_lookup ~= nil and _G.progress[#_G.progress] == 'Looking for comments you can remove…'
            and not _G.hidden[#_G.progress]
        ]])
      end, "removal did not show loading while waiting for the discussion list")
      screen:exec("_G.release_lookup()")
    end
    h.wait(screen, function()
      return h.find_on_screen(screen, "Remove your comment #103 from !42?") ~= nil
        and screen:exec(
          "return vim.wo.winhighlight:find('FloatBorder:DiagnosticError', 1, true) ~= nil"
        )
    end, "r did not open the selected comment's removal popup")
  end
  removal_prompt(true)
  screen:input("n")
  h.wait(screen, function()
    return screen:exec([[
      local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
      return s and vim.api.nvim_get_current_win() == s.modified_win
    ]])
  end, "cancel did not return to the diff")
  lib.eq({}, screen:exec("return _G.deletes"), "cancel must not delete a comment")
  removal_prompt()
  screen:input("y")
  h.wait(screen, function()
    return screen:exec("return #_G.deletes == 1") and not h.find_on_screen(screen, "Looks good")
  end, "confirmed deletion did not remove the note from the diff")
  screen:input("gD")
  h.wait(screen, function()
    return screen:exec(
      "return vim.fn.search('My earlier reply', 'nw') > 0 and vim.bo.buftype == 'nofile'"
    )
  end, "existing comments were not shown")
  screen:input("R")
  h.wait(screen, function()
    return screen:exec("return vim.bo.buftype == 'nofile' and vim.fn.mode() == 'i'")
  end, "reply editor did not open")
  screen:input("Reply<C-CR>")
  h.wait(screen, function()
    return screen:exec(
      "return _G.sent[2] and _G.sent[2].path == 'merge_requests/42/discussions/thread-42/notes'"
    )
  end, "reply did not target the existing discussion")
  screen:input("C")
  h.wait(screen, function()
    return screen:exec(in_draft)
  end, "C did not open the editor for the removed line")
  screen:input("Removed line note<C-CR>")
  h.wait(screen, function()
    return screen:exec([[
      local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
      return _G.sent[3] and vim.api.nvim_get_current_win() == s.modified_win
    ]])
  end, "the removed-line comment did not post")
  lib.eq(1, screen:exec("return _G.sent[3].body.position.old_line"))
  screen:input("C")
  h.wait(screen, function()
    return screen:exec(in_draft)
  end, "C did not reopen the comment on the removed line")
  lib.eq("Removed line note", screen:exec("return vim.api.nvim_get_current_line()"))
  local removed_heading = h.find_on_screen(screen, "Me (editing)")
  local removed_body = h.find_on_screen(screen, "Removed line note")
  lib.ok(removed_heading and removed_body, h.snapshot(screen))
  lib.eq(removed_heading + 1, removed_body, "the removed-line editor must occupy the note's rows")
  screen:input(" updated<C-CR>")
  h.wait(screen, function()
    return screen:exec([[
      local edit = _G.edits['merge_requests/42/discussions/own-old/notes/105']
      return edit and edit.body == 'Removed line note updated' and vim.bo.filetype ~= 'gitlab-review-comment'
    ]])
  end, "C did not save the edit to the original removed-line comment")
  lib.eq(
    {},
    screen:exec("return _G.confirms"),
    "posting replies and removed-line comments must not ask"
  )
  screen:exec([[
    local s = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
    vim.api.nvim_set_current_win(s.modified_win)
    vim.api.nvim_win_set_cursor(s.modified_win, { 3, 2 })
    vim.lsp.buf.definition = function(opts)
      _G.definition_source = { cursor = vim.api.nvim_win_get_cursor(0), line = vim.api.nvim_get_current_line() }
      opts.on_list({ items = {{ filename = vim.api.nvim_buf_get_name(0), lnum = 3, col = 1 }} })
    end
  ]])
  screen:input("gd")
  h.wait(screen, function()
    return screen:exec("return vim.api.nvim_get_current_line() == 'member definition'")
  end, "gd did not reach the member definition")
  lib.eq({ cursor = { 2, 2 }, line = "member()" }, screen:exec("return _G.definition_source"))
  screen:input("<C-o>")
  h.wait(screen, function()
    return screen:exec(
      "return vim.api.nvim_get_current_line() == 'member()' and vim.bo.buftype == 'nofile'"
    )
  end, "Ctrl+O did not return to the review")
  local function approval_popup()
    h.wait(screen, function()
      return h.find_on_screen(screen, "Approve GitLab MR !42") ~= nil
        and h.find_on_screen(screen, "[y] Approve     [n] Cancel") ~= nil
        and screen:exec([[
          return vim.api.nvim_win_get_config(0).relative == 'editor'
            and vim.wo.winhighlight:find('FloatBorder:DiagnosticOk', 1, true) ~= nil
        ]])
    end, "approval did not open a centered green confirmation")
  end
  local prior_progress = screen:exec("return #_G.progress")
  screen:input("gA")
  approval_popup()
  screen:input("n")
  h.wait(screen, function()
    return screen:exec("return vim.api.nvim_win_get_config(0).relative == ''")
  end, "cancel did not close approval confirmation")
  lib.eq(3, screen:exec("return #_G.sent"), "cancel must not approve the merge request")
  lib.eq(prior_progress, screen:exec("return #_G.progress"), "cancel must not start loading")
  screen:exec([[
    _G.mr.diff_refs = vim.tbl_extend('force', _G.refs, { head_sha = string.rep('a', 40) })
    _G.notes = {}
    vim.notify = function(msg) _G.notes[#_G.notes + 1] = msg end
  ]])
  screen:input("gA")
  approval_popup()
  screen:input("y")
  h.wait(screen, function()
    return screen:exec("return _G.notes[1] and _G.notes[1]:find('MR diff changed', 1, true) ~= nil")
  end, "approval did not detect a new MR revision")
  lib.eq(3, screen:exec("return #_G.sent"))
  lib.ok(screen:exec("return _G.hidden[#_G.progress]"), "a stale diff must clear approval loading")
  screen:exec("_G.mr.diff_refs = _G.refs; _G.hold_post = true; _G.GitLabReviewApprove()")
  approval_popup()
  screen:input("y")
  h.wait(screen, function()
    return screen:exec([[
      return _G.sent[4] and _G.sent[4].path == 'merge_requests/42/approve'
        and _G.progress[#_G.progress] == 'Approving merge request…'
        and not _G.hidden[#_G.progress]
    ]]) and h.find_on_screen(screen, "Approving…") ~= nil
  end, "approval did not show its pending state while waiting for GitLab")
  lib.eq({ sha = head }, screen:exec("return _G.sent[4].body"))
  screen:exec("_G.release_post()")
  h.wait(screen, function()
    return screen:exec("return _G.hidden[#_G.progress]")
      and h.find_on_screen(screen, "Approved") ~= nil
  end, "successful approval did not clear loading and show Approved")
  screen:input("gA")
  h.wait(screen, function()
    return h.find_on_screen(screen, "[y] Revoke approval     [n] Cancel") ~= nil
      and screen:exec(
        "return vim.wo.winhighlight:find('FloatBorder:DiagnosticWarn', 1, true) ~= nil"
      )
  end, "gA on an approved MR did not offer to revoke approval")
  screen:exec("_G.hold_post = true")
  screen:input("y")
  h.wait(screen, function()
    return screen:exec([[
      return _G.sent[5] and _G.sent[5].path == 'merge_requests/42/unapprove'
        and _G.progress[#_G.progress] == 'Revoking approval…' and not _G.hidden[#_G.progress]
    ]]) and h.find_on_screen(screen, "Revoking…") ~= nil
  end, "revocation did not show loading while waiting for GitLab")
  lib.eq({
    path = "merge_requests/42/unapprove",
    method = "POST",
  }, screen:exec("return _G.sent[5]"))
  screen:exec("_G.release_post()")
  h.wait(screen, function()
    return screen:exec("return _G.hidden[#_G.progress]")
      and h.find_on_screen(screen, " Approve ") ~= nil
      and h.find_on_screen(screen, "Approved") == nil
  end, "successful revocation did not restore the Approve button")
  for i, example in ipairs({
    { line = 3, old = 2, text = "Context inside the hunk" },
    { line = 5, old = 4, text = "Context beyond the hunk" },
  }) do
    local reads = screen:exec("return _G.discussion_reads")
    screen:exec(
      "local line = ...; _G.hold_lookup = true; vim.api.nvim_win_set_cursor(0, { line, 0 })",
      { example.line }
    )
    screen:input("c")
    h.wait(screen, function()
      return screen:exec(in_draft)
    end, "c waited for a network request before opening an unchanged line")
    lib.eq(reads, screen:exec("return _G.discussion_reads"))
    screen:exec("_G.hold_lookup = nil")
    screen:input(example.text .. "<C-CR>")
    h.wait(screen, function()
      return screen:exec("return vim.bo.filetype ~= 'gitlab-review-comment'")
        and h.find_on_screen(screen, example.text) ~= nil
    end, "the context comment did not appear under its line")
    local pos = screen:exec("local i = ...; return _G.sent[i].body.position", { i + 5 })
    lib.eq(example.old, pos.old_line)
    lib.eq(example.line, pos.new_line)
  end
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
