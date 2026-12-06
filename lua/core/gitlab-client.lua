-- Host-scoped GitLab calls. glab owns OAuth and the credentials; never read the token here.
local M = {}

function M.available()
  return vim.fn.executable("glab") == 1
end

local function run(args, opts, done)
  vim.system(args, opts, vim.schedule_wrap(done))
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
  vim.cmd("botright 12new")
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  vim.bo[buf].bufhidden = "wipe"
  local job = vim.fn.jobstart({ "glab", "auth", "login", "--hostname", ctx.host, "--web" }, {
    cwd = ctx.root,
    term = true,
    on_exit = function(_, code)
      vim.schedule(function()
        if code ~= 0 then
          vim.notify(
            "GitLab sign-in did not finish. See the terminal for details.",
            vim.log.levels.WARN
          )
          return
        end
        if vim.api.nvim_win_is_valid(win) then
          vim.api.nvim_win_close(win, true)
        end
        done()
      end)
    end,
  })
  if job > 0 then
    vim.cmd.startinsert()
  else
    vim.api.nvim_win_close(win, true)
    vim.notify("Could not start glab sign-in", vim.log.levels.ERROR)
  end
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
