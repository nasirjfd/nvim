local client = require("core.gitlab-client")
local M = {}
local api = vim.api
local reviews = {}
local comment_ns = api.nvim_create_namespace("GitLabReviewComments")

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "GitLab Review" })
end

local function text(value)
  return type(value) == "string" and value or ""
end

local function one_line(value)
  return vim.trim(text(value):gsub("[%c]+", " "))
end

local function author(user)
  return type(user) == "table" and one_line(user.name or user.username) or "Unknown"
end

local function choose(items, title, label, done)
  vim.ui.select(items, { prompt = title, format_item = label }, function(item)
    if item then
      vim.schedule(function()
        done(item)
      end)
    end
  end)
end

local function lifecycle()
  return require("codediff.ui.lifecycle")
end

local function active(review)
  return reviews[review.tab] == review and api.nvim_get_current_tabpage() == review.tab
end

local function endpoint(iid)
  return ("merge_requests/%d"):format(iid)
end

local function latest(review, done, canceled)
  client.api(review.ctx, review.endpoint, nil, function(err, mr)
    if err then
      notify(err, vim.log.levels.WARN)
    elseif not client.same_refs(review.refs, mr.diff_refs) then
      notify("The MR diff changed. Press gR to refresh before continuing.", vim.log.levels.WARN)
    elseif mr.state ~= "opened" then
      notify("This merge request is no longer open.", vim.log.levels.WARN)
    elseif active(review) then
      return done()
    end
    if canceled then
      canceled()
    end
  end)
end

local function header(review)
  local panel = lifecycle().get_panel_view(review.tab)
  if not panel or not panel.winid or not api.nvim_win_is_valid(panel.winid) then
    return
  end
  local mr = review.mr
  local title = ("!%d %s → %s"):format(
    mr.iid,
    one_line(mr.source_branch),
    one_line(mr.target_branch)
  )
  local width = api.nvim_win_get_width(panel.winid)
  local button = review.approved and "Approved" or "Approve"
  local room = math.max(6, width - #button - 5)
  while vim.fn.strdisplaywidth(title) > room do
    title = vim.fn.strcharpart(title, 0, vim.fn.strchars(title) - 1)
  end
  vim.wo[panel.winid].winbar = " "
    .. title:gsub("%%", "%%%%")
    .. "%=%@v:lua.GitLabReviewApprove@ "
    .. button
    .. " %X"
end

local function index_threads(review)
  local markers = { old = {}, new = {} }
  for _, thread in ipairs(review.threads) do
    local note = type(thread.notes) == "table" and thread.notes[1]
    local pos = note and note.position
    if client.same_refs(review.refs, pos) then
      for _, side in ipairs({ "old", "new" }) do
        local file, line = pos[side .. "_path"], pos[side .. "_line"]
        if type(file) == "string" and type(line) == "number" then
          markers[side][file] = markers[side][file] or {}
          markers[side][file][line] = (markers[side][file][line] or 0) + 1
        end
      end
    end
  end
  review.markers = markers
end

local function diff_side(s, win, buf, file)
  if not file or (win ~= s.original_win and win ~= s.modified_win) then
    return nil
  end
  local original = s.original_bufnr == buf and s.layout ~= "inline"
  return (original or file.deleted_file) and "old" or "new"
end

-- Ephemeral, window-local markers: the working file opened via gd never receives these.
api.nvim_set_decoration_provider(comment_ns, {
  on_win = function(_, win, buf, top, bottom)
    local tab = api.nvim_win_get_tabpage(win)
    local review = reviews[tab]
    local s = review and lifecycle().get_session(tab)
    local selection = s and s.panel.data.current_selection
    local file = selection and review.files[selection.path]
    local side = s and diff_side(s, win, buf, file)
    if not side or not review.markers or (s.refresh and s.refresh.loading) then
      return false
    end
    local lines = review.markers[side][file[side .. "_path"]] or {}
    for line, count in pairs(lines) do
      if line > top and line <= bottom and line <= api.nvim_buf_line_count(buf) then
        api.nvim_buf_set_extmark(buf, comment_ns, line - 1, 0, {
          ephemeral = true,
          virt_text = {
            { ("  %d comment%s · gD"):format(count, count == 1 and "" or "s"), "Comment" },
          },
        })
      end
    end
    return false
  end,
})

local function load_threads(review, done)
  client.pages(review.ctx, review.endpoint .. "/discussions", function(err, threads)
    if err then
      notify(err, vim.log.levels.WARN)
    elseif reviews[review.tab] == review then
      review.threads = threads
      index_threads(review)
      vim.cmd.redraw()
      if done and active(review) then
        done()
      end
    end
  end)
end

local function post(review, suffix, body, done)
  latest(review, function()
    client.api(review.ctx, review.endpoint .. suffix, { body = body }, function(err)
      done(not err)
      if err then
        notify(err, vim.log.levels.WARN)
      else
        notify("Comment posted")
        load_threads(review)
      end
    end)
  end, function()
    done(false)
  end)
end

local function float(lines, title, editable)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = editable
  local width = math.max(1, math.min(88, vim.o.columns - 6))
  local height = math.max(1, math.min(16, vim.o.lines - 6))
  local win = api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = title,
  })
  vim.wo[win].wrap = true
  for _, key in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", key, function()
      api.nvim_win_close(win, true)
    end, { buffer = buf })
  end
  return buf, win
end

local function compose(review, title, suffix, position)
  local buf, win = float({}, title .. " · Ctrl+Enter to post", true)
  local posting = false
  vim.keymap.set({ "n", "i" }, "<C-CR>", function()
    local body = vim.trim(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    if body == "" then
      return
    end
    vim.cmd.stopinsert()
    vim.schedule(function()
      if posting or not api.nvim_win_is_valid(win) or not active(review) then
        return
      end
      if vim.fn.confirm("Post this comment to GitLab?", "&Post\n&Cancel", 2) ~= 1 then
        return
      end
      posting = true
      post(review, suffix, { body = body, position = position }, function(sent)
        posting = false
        if sent and api.nvim_win_is_valid(win) then
          api.nvim_win_close(win, true)
        end
      end)
    end)
  end, { buffer = buf, desc = "Confirm and post GitLab comment" })
  vim.cmd.startinsert()
end

local function thread_notes(thread)
  return type(thread.notes) == "table" and thread.notes or {}
end

local function discussions(review)
  local function show()
    local items = {}
    for _, thread in ipairs(review.threads) do
      if #thread_notes(thread) > 0 then
        items[#items + 1] = thread
      end
    end
    if #items == 0 then
      return notify("No discussions on this merge request")
    end
    choose(items, "GitLab discussions", function(thread)
      local note = thread.notes[1]
      local pos = type(note.position) == "table" and note.position or {}
      local path = type(pos.new_path or pos.old_path) == "string"
          and (pos.new_path or pos.old_path) .. ":" .. (pos.new_line or pos.old_line or "?")
        or "General"
      return ("%s%s · %s · %s"):format(
        path,
        note.resolved and " (resolved)" or "",
        author(note.author),
        one_line(note.body):sub(1, 200)
      )
    end, function(thread)
      if not active(review) then
        return
      end
      local lines = {}
      for _, note in ipairs(thread.notes) do
        lines[#lines + 1] = author(note.author) .. " · " .. text(note.created_at):sub(1, 10)
        vim.list_extend(lines, vim.split(text(note.body), "\n", { plain = true }))
        lines[#lines + 1] = ""
      end
      local buf, win = float(lines, "GitLab discussion · r to reply", false)
      vim.keymap.set("n", "r", function()
        api.nvim_win_close(win, true)
        compose(
          review,
          "Reply",
          "/discussions/" .. vim.uri_encode(thread.id, "rfc3986") .. "/notes"
        )
      end, { buffer = buf })
    end)
  end
  load_threads(review, show)
end

local function position(review, file, side, line)
  return vim.tbl_extend("force", review.refs, {
    position_type = "text",
    old_path = file.old_path,
    new_path = file.new_path,
    [side .. "_line"] = line,
  })
end

local function comment(review, removed)
  local s = lifecycle().get_session(review.tab)
  local selection = s and s.panel.data.current_selection
  local file = selection and review.files[selection.path]
  if not file or (s.refresh and (s.refresh.loading or s.refresh.running)) then
    return notify("Open a changed file first", vim.log.levels.WARN)
  end
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  local side = diff_side(s, win, buf, file)
  if removed then
    local lines = vim.tbl_keys(file.lines.old)
    table.sort(lines)
    if #lines == 0 then
      return notify("GitLab did not supply removed lines for this file")
    end
    return choose(lines, "Comment on a removed line", function(line)
      return ("%d  − %s"):format(line, file.lines.old[line])
    end, function(line)
      if active(review) then
        compose(
          review,
          "Comment on removed line",
          "/discussions",
          position(review, file, "old", line)
        )
      end
    end)
  end
  if not side then
    return notify("Put the cursor on a changed line in the diff", vim.log.levels.WARN)
  end
  local line = api.nvim_win_get_cursor(win)[1]
  local expected = file.lines[side][line]
  if expected == nil or api.nvim_get_current_line() ~= expected then
    return notify("This line is not a changed line in GitLab’s diff", vim.log.levels.WARN)
  end
  compose(review, "Comment on line " .. line, "/discussions", position(review, file, side, line))
end

function M.approve(review)
  if not review or not active(review) or review.approving or review.approved then
    return
  end
  if
    vim.fn.confirm(
      ("Approve GitLab MR !%d at %s?"):format(review.mr.iid, review.refs.head_sha:sub(1, 8)),
      "&Approve\n&Cancel",
      2
    ) ~= 1
  then
    return
  end
  review.approving = true
  latest(review, function()
    client.api(
      review.ctx,
      review.endpoint .. "/approve",
      { body = { sha = review.refs.head_sha } },
      function(err)
        review.approving = false
        if err then
          notify(err, vim.log.levels.WARN)
        else
          review.approved = true
          header(review)
          notify("Merge request approved")
        end
      end
    )
  end, function()
    review.approving = false
  end)
end

_G.GitLabReviewApprove = function()
  vim.schedule(function()
    M.approve(reviews[api.nvim_get_current_tabpage()])
  end)
end

local function bind(review)
  local life = lifecycle()
  local tab = review.tab
  local s = life.get_session(tab)
  if not s then
    return
  end
  local function back()
    local panel = life.get_panel_view(tab)
    if panel and api.nvim_get_current_win() ~= panel.split.winid then
      require("codediff.ui.view.actions.panes").focus_explorer({ tabpage = tab })
    elseif life.close(tab) and api.nvim_win_is_valid(review.origin) then
      api.nvim_set_current_win(review.origin)
      M.pick(review.ctx, review.origin)
    end
  end
  local actions = {
    ["<Esc>"] = { back, "Back to the changed files or merge requests" },
    ["gc"] = {
      function()
        comment(review, false)
      end,
      "Comment on the changed line",
    },
    ["gC"] = {
      function()
        comment(review, true)
      end,
      "Comment on a removed line (picker)",
    },
    ["gD"] = {
      function()
        discussions(review)
      end,
      "Read and reply to GitLab discussions",
    },
    ["gA"] = {
      function()
        M.approve(review)
      end,
      "Approve this merge request",
    },
    ["gR"] = {
      function()
        M.open_mr(review.ctx, review.origin, review.mr, tab)
      end,
      "Refresh this merge request",
    },
  }
  s.back = { key = { "<Esc>" }, fn = back, desc = actions["<Esc>"][2] }
  local function apply()
    if reviews[tab] == review and life.get_session(tab) then
      for key, action in pairs(actions) do
        life.set_tab_keymap(tab, "n", key, action[1], { desc = action[2] })
      end
      header(review)
    end
  end
  local group = api.nvim_create_augroup("GitLabReview" .. tab, { clear = true })
  api.nvim_create_autocmd({ "BufWinEnter", "TabEnter", "WinResized" }, {
    group = group,
    callback = function()
      if api.nvim_get_current_tabpage() == tab then
        vim.schedule(apply)
      end
    end,
  })
  api.nvim_create_autocmd("User", {
    group = group,
    pattern = "CodeDiffReady",
    callback = function(event)
      if event.data and event.data.tabpage == tab then
        apply()
      end
    end,
  })
  api.nvim_create_autocmd("TabClosed", {
    group = group,
    callback = function()
      if not api.nvim_tabpage_is_valid(tab) then
        reviews[tab] = nil
        api.nvim_del_augroup_by_id(group)
      end
    end,
  })
  apply()
end

local function show_review(ctx, origin, mr, diffs, replacement)
  local changed, files = {}, {}
  for _, file in ipairs(diffs) do
    if type(file.old_path) == "string" and type(file.new_path) == "string" then
      local status = file.new_file and "A"
        or file.deleted_file and "D"
        or file.renamed_file and "R"
        or "M"
      local path = status == "D" and file.old_path or file.new_path
      file.lines = client.lines(text(file.diff))
      files[path] = file
      changed[#changed + 1] =
        { path = path, old_path = status == "R" and file.old_path or nil, status = status }
    end
  end
  if #changed == 0 then
    return notify("GitLab returned no changed files for this MR")
  end
  if replacement and not lifecycle().close(replacement) then
    return
  end
  local refs = mr.diff_refs
  local path = require("codediff.core.path")
  require("codediff.ui.view").create({
    panel = {
      name = "explorer",
      data = {
        snapshot = true,
        status_result = { unstaged = changed, staged = {}, conflicts = {} },
        source_revisions = { original = refs.base_sha, modified = refs.head_sha },
      },
    },
    git_root = ctx.root,
    original = path.empty(),
    modified = path.empty(),
    original_revision = refs.base_sha,
    modified_revision = refs.head_sha,
  }, "")
  local tab = api.nvim_get_current_tabpage()
  local review = {
    ctx = ctx,
    origin = origin,
    mr = mr,
    refs = refs,
    endpoint = endpoint(mr.iid),
    tab = tab,
    files = files,
    threads = {},
  }
  reviews[tab] = review
  bind(review)
  require("codediff.ui.view.actions.panes").focus_explorer({ tabpage = tab })
  load_threads(review)
  client.api(ctx, "user", { user = true }, function(err, user)
    if not err and reviews[tab] == review then
      client.api(ctx, review.endpoint .. "/approvals", nil, function(approval_err, approvals)
        if not approval_err and reviews[tab] == review then
          review.approved = vim.iter(approvals.approved_by or {}):any(function(entry)
            return entry.user and entry.user.id == user.id
          end)
          header(review)
        end
      end)
    end
  end)
end

function M.open_mr(ctx, origin, item, replacement)
  if type(item.iid) ~= "number" or item.iid < 1 or item.iid % 1 ~= 0 then
    return
  end
  local start = api.nvim_get_current_tabpage()
  local function current()
    return api.nvim_win_is_valid(origin) and api.nvim_get_current_tabpage() == start
  end
  local path = endpoint(item.iid)
  client.api(ctx, path, nil, function(err, mr)
    if err then
      return notify(err, vim.log.levels.WARN)
    elseif not client.valid_refs(mr.diff_refs) then
      return notify("GitLab has not prepared the MR diff yet", vim.log.levels.WARN)
    end
    client.pages(ctx, path .. "/diffs", function(diff_err, diffs)
      if diff_err then
        return notify(diff_err, vim.log.levels.WARN)
      end
      -- The list endpoint follows the current version. Reject a push during pagination.
      client.api(ctx, path, nil, function(check_err, current_mr)
        if check_err then
          return notify(check_err, vim.log.levels.WARN)
        elseif not client.same_refs(mr.diff_refs, current_mr.diff_refs) then
          return notify(
            "The MR changed while loading; reopen it to review the new version",
            vim.log.levels.WARN
          )
        end
        client.ensure_objects(ctx, item.iid, mr.diff_refs, function(fetch_err)
          if fetch_err then
            notify(fetch_err, vim.log.levels.WARN)
          elseif current() then
            show_review(ctx, origin, current_mr, diffs, replacement)
          end
        end)
      end)
    end)
  end)
end

function M.pick(ctx, origin)
  if not ctx then
    origin = api.nvim_get_current_win()
    local root = require("core.git-merge-requests").selected_root()
    if not root then
      return notify("Select a Git repository or file first", vim.log.levels.WARN)
    end
    local err
    ctx, err = client.context(root)
    if not ctx then
      return notify(err, vim.log.levels.WARN)
    end
  end
  if not client.available() then
    return notify("Install the GitLab CLI: brew install glab", vim.log.levels.WARN)
  end
  client.pages(
    ctx,
    "merge_requests?state=opened&order_by=updated_at&sort=desc",
    function(err, items, status)
      if not api.nvim_win_is_valid(origin) or api.nvim_get_current_win() ~= origin then
        return
      end
      if err then
        local signin = "Sign in to " .. ctx.host .. " with a token"
        local actions = { "Retry", "Open project in browser", signin }
        local reason = err
        if status == "401" then
          actions = { signin, "Retry" }
        elseif status == "403" then
          reason = "Access denied; check project permissions and api scope (HTTP 403)"
        elseif status == "404" then
          reason = "Check selected repository path or project access (HTTP 404)"
        end
        return choose(
          actions,
          reason .. " · " .. ctx.host .. "/" .. ctx.project,
          tostring,
          function(action)
            if action == "Retry" then
              M.pick(ctx, origin)
            elseif action == "Open project in browser" then
              local _, open_err =
                vim.ui.open("https://" .. ctx.host .. "/" .. vim.uri_encode(ctx.project, "rfc3986"))
              if open_err then
                notify("Could not open the project's browser page", vim.log.levels.WARN)
              end
            else
              client.login(ctx, function()
                M.pick(ctx, origin)
              end)
            end
          end
        )
      end
      if #items == 0 then
        return notify("No open merge requests in " .. ctx.project)
      end
      choose(items, "Open merge requests · " .. ctx.project, function(mr)
        local updated = text(mr.updated_at):sub(1, 16):gsub("T", " ")
        return ("!%d  %s%s   ·   %s   ·   %s → %s   ·   %s"):format(
          mr.iid,
          mr.draft and "[Draft] " or "",
          one_line(mr.title),
          author(mr.author),
          one_line(mr.source_branch),
          one_line(mr.target_branch),
          updated
        )
      end, function(mr)
        if api.nvim_win_is_valid(origin) then
          M.open_mr(ctx, origin, mr)
        end
      end)
    end
  )
end

return M
