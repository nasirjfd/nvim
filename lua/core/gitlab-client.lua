-- Host-scoped GitLab calls. glab owns OAuth and the credentials; never read the token here.
local M = {}
local signing_in = {}

function M.available()
  return vim.fn.executable("glab") == 1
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
    or ("projects/" .. vim.uri_encode(ctx.project, "rfc3986") .. "/" .. endpoint)
  local args = { "glab", "api", "--hostname", ctx.host }
  if options.body then
    vim.list_extend(args, { "--method", "POST", "--input", "-" })
  end
  args[#args + 1] = path
  run(args, {
    cwd = ctx.root,
    text = true,
    stdin = options.body and vim.json.encode(options.body) or nil,
    timeout = 30000,
  }, function(result)
    if result.code ~= 0 then
      local status = (result.stderr or ""):match("HTTP (%d%d%d)")
      local detail = status and ("HTTP " .. status) or ("exit " .. result.code)
      return done("GitLab request failed (" .. detail .. ")", nil, status)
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
    vim.notify("Finish signing in to " .. host .. " in your browser.", vim.log.levels.INFO, opts)
    return
  end
  local session = {}
  signing_in[host] = session
  local function cancel()
    if signing_in[host] == session then
      signing_in[host] = nil
      if session.process then
        session.process:kill(15)
      end
    end
  end
  local authenticate
  local function setup()
    if session.ui then
      session.ui.status("Check your public Application ID and application settings, then retry.")
      return
    end
    session.ui = require("core.gitlab-auth-setup").open(host, {
      cancel = cancel,
      retry = function()
        authenticate()
      end,
      save = function(id)
        session.ui.status("Saving the public Application ID for " .. host .. "…", true)
        session.process = run({ "glab", "config", "set", "client_id", id, "-g", "--host", host }, {
          cwd = ctx.root,
          text = true,
          timeout = 10000,
        }, function(result)
          session.process = nil
          if signing_in[host] ~= session then
            return
          elseif result.code ~= 0 then
            session.ui.status("Could not save the Application ID. Press Enter to try again.")
            return
          end
          authenticate()
        end)
      end,
    })
  end
  authenticate = function()
    if session.ui then
      session.ui.status(
        "Authorize in your browser. This dialog stays open until sign-in finishes.",
        true
      )
    end
    vim.notify("Opening " .. host .. " in your browser to sign in…", vim.log.levels.INFO, opts)
    -- No TTY: glab's --web mode goes straight through OAuth, not its setup wizard.
    -- This only sets glab's defaults. Do not change remotes or install a Git credential helper.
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
      "--web",
    }, {
      cwd = ctx.root,
      text = true,
      timeout = 300000,
      env = { GITLAB_HOST = host },
    }, function(result)
      session.process = nil
      if signing_in[host] ~= session then
        return
      end
      if result.code == 0 then
        signing_in[host] = nil
        if session.ui then
          session.ui.close()
        end
        vim.notify("Signed in to " .. host, vim.log.levels.INFO, opts)
        return done()
      end
      local stderr = result.stderr or ""
      local message
      if stderr:find("client_id", 1, true) or stderr:find("OAuth client ID", 1, true) then
        return setup()
      elseif result.code == 124 then
        message = "GitLab browser sign-in timed out."
      else
        -- glab may print an OAuth URL or other authentication details; do not echo its output.
        message = "GitLab browser sign-in did not finish. Check the browser or try again."
      end
      if session.ui then
        session.ui.status(message .. " Press r to retry or Esc to cancel.")
      else
        signing_in[host] = nil
        vim.notify(message .. " Press m to try again.", vim.log.levels.WARN, opts)
      end
    end)
  end
  authenticate()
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

-- Index only the changed lines GitLab actually returned (not context or omitted files).
function M.lines(patch)
  local old, new, before, after = {}, {}, nil, nil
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
        before, after = before + 1, after + 1
      end
    end
  end
  return { old = old, new = new }
end

return M
