-- Host-scoped GitLab calls. glab owns OAuth and the credentials; never read the token here.
local M = {}
local signing_in = {}

function M.available()
  return vim.fn.executable("glab") == 1
end

function M.token_login_supported()
  local output = vim.fn.system({ "glab", "--version" })
  local version = vim.version.parse(output:match("glab%s+([%d.]+)") or "")
  return vim.v.shell_error == 0 and version ~= nil and vim.version.ge(version, { 1, 135, 0 })
end

local function run(args, opts, done)
  return vim.system(args, opts, vim.schedule_wrap(done))
end

function M.context(root)
  local remote, err = require("core.git-merge-requests").remote(root)
  if not remote then
    return nil, err
  end
  local host, project = remote.url:match("^https://([%w.%-]+)/(.+/.+)$")
  if not host or host == "github.com" then
    return nil, "The selected repository does not have a supported GitLab remote"
  end
  return { root = root, remote = remote.name, host = host, project = project }
end

function M.api(ctx, endpoint, options, done)
  options = options or {}
  local path = options.user and endpoint
    -- Project paths are one API parameter. Neovim's rfc3986 encoder preserves
    -- '/', so use component encoding here rather than producing extra route segments.
    or ("projects/" .. vim.uri_encode(ctx.project, "rfc2396") .. "/" .. endpoint)
  local args = { "glab", "api", "--hostname", ctx.host }
  if options.method == "DELETE" then
    vim.list_extend(args, { "--method", "DELETE" })
  elseif options.body then
    vim.list_extend(
      args,
      { "--method", options.method == "PUT" and "PUT" or "POST", "--input", "-" }
    )
  elseif options.method == "POST" then
    vim.list_extend(args, { "--method", "POST" })
  end
  args[#args + 1] = path
  run(args, {
    cwd = ctx.root,
    text = true,
    stdin = options.method ~= "DELETE" and options.body and vim.json.encode(options.body) or nil,
    env = options.env,
    timeout = 30000,
  }, function(result)
    if result.code ~= 0 then
      local status = (result.stderr or ""):match("HTTP (%d%d%d)")
      local detail = status and ("HTTP " .. status) or ("exit " .. result.code)
      return done("GitLab request failed (" .. detail .. ")", nil, status)
    end
    if
      (options.method == "DELETE" or (options.method == "POST" and not options.body))
      and vim.trim(result.stdout or "") == ""
    then
      return done(nil, {})
    end
    local ok, data = pcall(vim.json.decode, result.stdout or "")
    if not ok or type(data) ~= "table" then
      return done("GitLab did not return JSON")
    end
    done(nil, data)
  end)
end

function M.pages(ctx, endpoint, done)
  local all = {}
  local function read(page)
    local separator = endpoint:find("?", 1, true) and "&" or "?"
    M.api(
      ctx,
      endpoint .. separator .. "per_page=100&page=" .. page,
      nil,
      function(err, items, status)
        if err then
          return done(err, nil, status)
        elseif not vim.islist(items) then
          return done("GitLab did not return a list")
        end
        vim.list_extend(all, items)
        if #items == 100 then
          read(page + 1)
        else
          done(nil, all)
        end
      end
    )
  end
  read(1)
end

function M.login(ctx, done)
  local host = ctx.host
  local opts = { title = "GitLab Review" }
  if signing_in[host] then
    if signing_in[host].ui then
      signing_in[host].ui.focus()
      return
    end
    return
  end
  local session = {}
  local auth_env = {
    GITLAB_HOST = host,
    GITLAB_API_HOST = host,
    GLAB_API_PROTOCOL = "https",
    GLAB_USE_KEYRING = "true",
    GLAB_DEBUG = "false",
  }
  signing_in[host] = session
  local function cancel()
    if signing_in[host] == session then
      signing_in[host] = nil
      if session.process then
        session.process:kill(15)
      end
    end
  end
  session.ui = require("core.gitlab-auth-setup").open(host, {
    cancel = cancel,
    save = function(token)
      if not M.token_login_supported() then
        session.ui.status(
          "Secure token sign-in needs glab 1.135 or newer. Run brew upgrade glab, then retry."
        )
        return
      end
      for _, name in ipairs({ "GITLAB_TOKEN", "GITLAB_ACCESS_TOKEN", "OAUTH_TOKEN" }) do
        if vim.env[name] and vim.env[name] ~= "" then
          session.ui.status(
            "An authentication environment variable overrides glab. Remove it and restart Neovim."
          )
          return
        end
      end
      session.ui.status("Validating your token and signing in to " .. host .. "…", true)
      -- stdin only: never expose the token in argv, an environment variable, a buffer,
      -- messages, or a Git credential helper. glab owns validation and credential storage.
      session.process = run({
        "glab",
        "auth",
        "login",
        "--hostname",
        host,
        "--api-host",
        host,
        "--api-protocol",
        "https",
        "--git-protocol",
        "https",
        "--stdin",
        "--use-keyring",
      }, {
        cwd = ctx.root,
        text = true,
        timeout = 300000,
        -- Unlike --use-keyring alone, this forces syncKeyring to store the secret
        -- in the keyring or fail, even if glab's availability probe would fall back.
        env = auth_env,
        stdin = token .. "\n",
      }, function(result)
        session.process = nil
        if signing_in[host] ~= session then
          return
        end
        if result.code == 0 then
          -- Persist secure storage even if glab's probe selected a fallback; the
          -- environment override above ensured the secret itself never fell back.
          session.process = run(
            { "glab", "config", "set", "use_keyring", "true", "-g", "--host", host },
            {
              cwd = ctx.root,
              text = true,
              timeout = 10000,
              env = { GLAB_USE_KEYRING = "true" },
            },
            function(storage)
              session.process = nil
              if signing_in[host] ~= session then
                return
              elseif storage.code ~= 0 then
                session.ui.status(
                  "Could not finish secure credential setup. Press Enter to try again."
                )
                return
              end
              -- --stdin stores credentials even when its best-effort user lookup fails.
              session.ui.status("Token saved in the OS keyring. Verifying GitLab access…", true)
              M.api(ctx, "user", { user = true, env = auth_env }, function(err, user)
                if signing_in[host] ~= session then
                  return
                elseif err or not user.id then
                  session.ui.status(
                    "Token verification failed. Check the token, expiry and api scope; press Enter to try again."
                  )
                  return
                end
                signing_in[host] = nil
                session.ui.close()
                vim.notify("Signed in to " .. host, vim.log.levels.INFO, opts)
                done()
              end)
            end
          )
          return
        end
        local message
        if result.code == 124 then
          message = "Token sign-in timed out. Press Enter to paste your token again."
        else
          -- Authentication output can contain credentials. Never echo stdout or stderr.
          message =
            "Sign-in failed. Check the token, expiry and api scope; press Enter to try again."
        end
        session.ui.status(message)
      end)
    end,
  })
  -- Open the creation page immediately; an existing token can be entered without creating one.
  session.ui.open_browser()
end

function M.valid_refs(refs)
  if type(refs) ~= "table" then
    return false
  end
  for _, key in ipairs({ "base_sha", "start_sha", "head_sha" }) do
    local sha = refs[key]
    if type(sha) ~= "string" or not sha:match("^%x+$") or (#sha ~= 40 and #sha ~= 64) then
      return false
    end
  end
  return true
end

function M.same_refs(a, b)
  return M.valid_refs(a)
    and M.valid_refs(b)
    and a.base_sha == b.base_sha
    and a.start_sha == b.start_sha
    and a.head_sha == b.head_sha
end

-- Fetch only missing snapshots. No checkout, tracking-ref updates, or FETCH_HEAD writes.
function M.ensure_objects(ctx, iid, refs, done)
  local function git(args, callback)
    run(vim.list_extend({ "git", "-C", ctx.root }, args), {
      text = true,
      timeout = 45000,
      env = { GIT_TERMINAL_PROMPT = "0" },
    }, callback)
  end
  local function ensure(sha, ref, next_step)
    local function check(callback)
      git({ "cat-file", "-e", sha .. "^{commit}" }, function(result)
        callback(result.code == 0)
      end)
    end
    check(function(exists)
      if exists then
        return next_step()
      end
      local function fetch(revision, callback)
        git({
          "fetch",
          "--no-tags",
          "--no-write-fetch-head",
          "--refmap=",
          "--",
          ctx.remote,
          revision,
        }, callback)
      end
      fetch(ref, function()
        check(function(found)
          if found then
            return next_step()
          elseif ref == sha then
            return done("Git could not fetch the MR snapshot " .. sha:sub(1, 8))
          end
          fetch(sha, function()
            check(function(has_sha)
              if has_sha then
                next_step()
              else
                done("Git could not fetch the MR snapshot " .. sha:sub(1, 8))
              end
            end)
          end)
        end)
      end)
    end)
  end
  ensure(refs.head_sha, ("refs/merge-requests/%d/head"):format(iid), function()
    ensure(refs.base_sha, refs.base_sha, done)
  end)
end

-- Index the changed lines and the explicit old/new pairs GitLab returned.
function M.lines(patch)
  local old, new, before, after = {}, {}, nil, nil
  local context = { old = {}, new = {} }
  for line in (patch or ""):gmatch("[^\n]+") do
    local a, b = line:match("^@@ %-(%d+)[^ ]* %+(%d+)[^ ]* @@")
    if a then
      before, after = tonumber(a), tonumber(b)
    elseif before then
      local marker = line:sub(1, 1)
      if marker == "+" then
        new[after], after = line:sub(2), after + 1
      elseif marker == "-" then
        old[before], before = line:sub(2), before + 1
      elseif marker == " " then
        context.old[before], context.new[after] = after, before
        before, after = before + 1, after + 1
      end
    end
  end
  return { old = old, new = new, context = context }
end

return M
