local client = require("core.gitlab-client")
local picker = require("core.gitlab-picker")
local editor = require("core.gitlab-inline-editor")
local M = {}
local api = vim.api
local reviews = {}
local comment_ns = api.nvim_create_namespace("GitLabReviewComments")
local function review_highlights()
  api.nvim_set_hl(0, "GitLabReviewApprove", { link = "DiagnosticOk" })
  api.nvim_set_hl(0, "GitLabReviewClose", { fg = "#d08770", bold = true })
end
review_highlights()
api.nvim_create_autocmd("ColorScheme", { callback = review_highlights })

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

local function choose(items, title, label, done, snacks)
  vim.ui.select(items, { prompt = title, format_item = label, snacks = snacks }, function(item)
    if item then
      vim.schedule(function()
        done(item)
      end)
    end
  end)
end

local function loading(message)
  local notifier = Snacks.notifier
  local id =
    notifier.notify(message, nil, { title = "GitLab Review", timeout = false, history = false })
  return function()
    notifier.hide(id)
  end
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

local function valid_iid(iid)
  return type(iid) == "number" and iid >= 1 and iid % 1 == 0
end

local function open_in_browser(review)
  local ctx, mr = review.ctx, review.mr
  local suffix = ("/-/merge_requests/%d"):format(mr.iid)
  local url = text(mr.web_url)
  -- Prefer GitLab's canonical project path (it may have been renamed), but
  -- don't hand the opener an arbitrary scheme or a different host.
  if url:match("^https://([%w.%-]+)/[^%s?#]+$") ~= ctx.host or url:sub(-#suffix) ~= suffix then
    local project = vim.tbl_map(function(part)
      return vim.uri_encode(part, "rfc2396")
    end, vim.split(ctx.project, "/", { plain = true }))
    url = "https://" .. ctx.host .. "/" .. table.concat(project, "/") .. suffix
  end
  local _, err = vim.ui.open(url)
  if err then
    notify("Could not open the merge request in the browser", vim.log.levels.WARN)
  end
end

-- The branch the Git graph's gr reviews against: origin/HEAD, else master, else main.
local review_bases = {
  "refs/remotes/origin/HEAD",
  "refs/heads/master",
  "refs/remotes/origin/master",
  "refs/heads/main",
  "refs/remotes/origin/main",
}

local function project_head(root)
  if not root then
    return nil
  end
  local result = vim
    .system(
      vim.list_extend(
        { "git", "-C", root, "for-each-ref", "--format=%(refname) %(objecttype) %(symref)" },
        vim.deepcopy(review_bases)
      ),
      { text = true }
    )
    :wait()
  if result.code ~= 0 then
    return nil
  end
  local refs = {}
  for ref, kind, target in result.stdout:gmatch("(%S+) (%S+) ?([^\n]*)") do
    if kind == "commit" and (ref ~= review_bases[1] or target ~= "") then
      refs[ref] = target ~= "" and target or ref
    end
  end
  for _, ref in ipairs(review_bases) do
    if refs[ref] then
      return (refs[ref]:gsub("^refs/heads/", ""):gsub("^refs/remotes/", ""))
    end
  end
end

local function send_merge_review(review)
  local mr, ctx = review.mr, review.ctx
  local source = one_line(mr.source_branch)
  local head = project_head(ctx.root)
  if source == "" or not head then
    return notify(
      "Cannot find this merge request's branch or the project's head",
      vim.log.levels.WARN
    )
  end
  require("core.herdr-ref").send_text(
    ("Review merging %q into %q, the head of project %q (merge request !%d)."):format(
      source,
      head,
      one_line(ctx.project),
      mr.iid
    )
  )
end

--- The branch whose file the buffer shows in this tab's merge request review: the source branch
--- on the changed side and in the file list, the target branch on the other. nil outside a review.
function M.branch_of_buffer(buf)
  local tab = api.nvim_get_current_tabpage()
  local review = reviews[tab]
  local s = review and lifecycle().get_session(tab)
  if not s then
    return nil
  end
  local branch
  local panel = lifecycle().get_panel_view(tab)
  if buf == s.modified_bufnr or (panel and buf == panel.bufnr) then
    branch = one_line(review.mr.source_branch)
  elseif buf == s.original_bufnr then
    branch = one_line(review.mr.target_branch)
  end
  return branch ~= "" and branch or nil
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
  local button = review.approval_pending or (review.approved and "Approved" or "Approve")
  local room = math.max(6, width - vim.fn.strdisplaywidth(button) - 5)
  while vim.fn.strdisplaywidth(title) > room do
    title = vim.fn.strcharpart(title, 0, vim.fn.strchars(title) - 1)
  end
  vim.wo[panel.winid].winbar = " "
    .. title:gsub("%%", "%%%%")
    .. "%=%#GitLabReviewApprove#%@v:lua.GitLabReviewApprove@ "
    .. button
    .. " %X%*"
end

local function index_threads(review)
  local markers = { old = {}, new = {} }
  for _, thread in ipairs(review.threads) do
    local note = type(thread.notes) == "table" and thread.notes[1]
    local pos = note and note.position
    if client.same_refs(review.refs, pos) then
      -- For a context line shared by both sides, show the thread once, on the new side.
      local side = type(pos.new_line) == "number" and "new" or "old"
      local file, line = pos[side .. "_path"], pos[side .. "_line"]
      if type(file) == "string" and type(line) == "number" and line >= 1 and line % 1 == 0 then
        markers[side][file] = markers[side][file] or {}
        local at_line = markers[side][file]
        at_line[line] = at_line[line] or {}
        at_line[line][#at_line[line] + 1] = thread
      end
    end
  end
  review.markers = markers
end

local function comment_box(threads, width, draft)
  local limit = math.max(8, math.min(width - 5, 94))
  local rows = {}
  local body_offset
  local function edit(heading)
    local hint = draft.saving and " · " .. draft.saving
      or " · Ctrl+Enter to submit · Esc to cancel"
    rows[#rows + 1] = { heading .. hint, "Title" }
    -- The box's top border occupies the first virtual row.
    body_offset = #rows + 2
    for _ = 1, draft.height do
      rows[#rows + 1] = { "", "NormalFloat" }
    end
  end
  for _, thread in ipairs(threads) do
    for index, note in ipairs(thread.notes) do
      if not note.system then
        local heading = author(note.author)
          .. (index == 1 and note.resolved and " (resolved)" or "")
        if draft and draft.note and note.id == draft.note.id then
          edit(heading .. " (editing)")
        else
          rows[#rows + 1] = { heading, "Title" }
          for _, line in ipairs(vim.split(text(note.body), "\n", { plain = true })) do
            line = line:gsub("\t", "    "):gsub("%c", "")
            while vim.fn.strdisplaywidth(line) > limit do
              local n = math.min(limit, vim.fn.strchars(line))
              while vim.fn.strdisplaywidth(vim.fn.strcharpart(line, 0, n)) > limit do
                n = n - 1
              end
              rows[#rows + 1] = { vim.fn.strcharpart(line, 0, n), "NormalFloat" }
              line = vim.fn.strcharpart(line, n)
            end
            rows[#rows + 1] = { line, "NormalFloat" }
          end
        end
      end
    end
  end
  if draft and not body_offset then
    edit(draft.note and "Edit comment" or "New comment")
  end
  if #rows == 0 then
    return {}
  end
  local cell_width = draft and limit or 1
  for _, row in ipairs(rows) do
    row[1] = picker.clip(row[1], limit)
    cell_width = math.max(cell_width, vim.fn.strdisplaywidth(row[1]))
  end
  local lines = { { { "┌" .. ("─"):rep(cell_width + 2) .. "┐", "FloatBorder" } } }
  for _, row in ipairs(rows) do
    lines[#lines + 1] = {
      { "│ ", "FloatBorder" },
      row,
      { (" "):rep(cell_width - vim.fn.strdisplaywidth(row[1])) .. " │", "FloatBorder" },
    }
  end
  lines[#lines + 1] = { { "└" .. ("─"):rep(cell_width + 2) .. "┘", "FloatBorder" } }
  return lines, body_offset, cell_width
end

local function diff_side(s, win, buf, file)
  if not file or (win ~= s.original_win and win ~= s.modified_win) then
    return nil
  end
  local original = s.original_bufnr == buf and s.layout ~= "inline"
  return (original or file.deleted_file) and "old" or "new"
end

-- Attach boxes only to the immutable snapshot buffers, never to a working file.
local function draw_comments(review)
  local s = lifecycle().get_session(review.tab)
  local selection = s and s.panel.data.current_selection
  local file = selection and review.files[selection.path]
  local draft = review.draft
  if draft then
    draft.anchor = nil
  end
  if not file or not review.markers or (s.refresh and s.refresh.loading) then
    if draft then
      editor.place(draft)
    end
    return
  end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(review.tab)) do
    local buf = api.nvim_win_get_buf(win)
    local side = diff_side(s, win, buf, file)
    local kind = vim.bo[buf].buftype
    if side and (kind == "nofile" or kind == "nowrite") then
      api.nvim_buf_clear_namespace(buf, comment_ns, 0, -1)
      local width = api.nvim_win_get_width(win) - vim.fn.getwininfo(win)[1].textoff
      local function boxes_for(box_side)
        local threads = review.markers[box_side][file[box_side .. "_path"]] or {}
        local here = draft and draft.file == file and draft.side == box_side
        if here and not threads[draft.line] then
          threads = vim.tbl_extend("keep", threads, { [draft.line] = {} })
        end
        local boxes, offset, box_width = {}, nil, nil
        for line, at_line in pairs(threads) do
          local selected = here and draft.line == line and draft or nil
          local box, body, cells = comment_box(at_line, width, selected)
          boxes[line] = box
          if selected then
            offset, box_width = body, cells
          end
        end
        return boxes, offset, box_width
      end
      local boxes, offset, box_width = boxes_for(side)
      for line, box in pairs(boxes) do
        if line <= api.nvim_buf_line_count(buf) then
          if #box > 0 then
            api.nvim_buf_set_extmark(buf, comment_ns, line - 1, 0, { virt_lines = box })
          end
        end
      end
      if offset then
        draft.anchor = { win = win, line = draft.line, offset = offset, width = box_width }
      end
      if s.layout == "inline" and side == "new" then
        local old, old_offset, old_width = boxes_for("old")
        require("codediff.ui.inline").annotate_deleted_lines(buf, old)
        if old_offset then
          -- CodeDiff draws each deleted block as virtual rows immediately above
          -- its modified anchor. Count the deletion and comment rows after this
          -- box to place the editor within that same block.
          for _, change in ipairs(s.stored_diff_result and s.stored_diff_result.changes or {}) do
            if
              draft.line >= change.original.start_line and draft.line < change.original.end_line
            then
              local remaining = change.original.end_line - draft.line + #old[draft.line]
              for line = draft.line + 1, change.original.end_line - 1 do
                remaining = remaining + #(old[line] or {})
              end
              draft.anchor = {
                win = win,
                line = math.min(
                  math.max(1, change.modified.start_line),
                  api.nvim_buf_line_count(buf)
                ),
                offset = old_offset - remaining,
                width = old_width,
              }
              break
            end
          end
        end
      end
    end
  end
  if draft and draft.win and not draft.placing then
    draft.placing = true
    vim.schedule(function()
      draft.placing = false
      if review.draft == draft then
        editor.place(draft)
      end
    end)
  end
end

local function load_threads(review, done, finished)
  client.pages(review.ctx, review.endpoint .. "/discussions", function(err, threads)
    if err then
      notify(err, vim.log.levels.WARN)
    elseif reviews[review.tab] == review then
      review.threads = threads
      index_threads(review)
      draw_comments(review)
    end
    if finished then
      finished()
    end
    if not err and done and active(review) then
      done()
    end
  end)
end

local function post(review, suffix, body, done, editing)
  local method = editing and "PUT" or nil
  local loaded = loading(editing and "Saving comment changes…" or "Submitting comment…")
  latest(review, function()
    client.api(
      review.ctx,
      review.endpoint .. suffix,
      { body = body, method = method },
      function(err)
        if err then
          loaded()
          done(false)
          notify(err, vim.log.levels.WARN)
        else
          load_threads(review, nil, function()
            loaded()
            done(true)
            notify(editing and "Comment updated" or "Comment posted")
          end)
        end
      end
    )
  end, function()
    loaded()
    done(false)
  end)
end

local function float(lines, title, editable, fit)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = editable
  local width = math.max(1, math.min(88, vim.o.columns - 6))
  if fit then
    local content = vim.fn.strdisplaywidth(title)
    for _, line in ipairs(lines) do
      content = math.max(content, vim.fn.strdisplaywidth(line))
    end
    width = math.min(width, content + 2)
  end
  local height = math.max(1, math.min(fit and #lines or 16, vim.o.lines - 6))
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

local function shortcut_help(actions, comment_action)
  local rows = { ("  %-6s %s"):format("c", comment_action[2] .. " (diff)") }
  for _, key in ipairs({ "C", "r", "gD", "gA", "gr", "gl", "gR", "<D-S-j>", "<Esc>" }) do
    rows[#rows + 1] = ("  %-6s %s"):format(key, actions[key][2])
  end
  local origin = api.nvim_get_current_win()
  local buf, win = float(rows, " Merge request shortcuts ", false, true)
  local function close()
    api.nvim_win_close(win, true)
    if api.nvim_win_is_valid(origin) then
      api.nvim_set_current_win(origin)
    end
  end
  for _, key in ipairs({ "?", "q", "<Esc>" }) do
    vim.keymap.set("n", key, close, { buffer = buf, nowait = true })
  end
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
      posting = true
      post(review, suffix, { body = body, position = position }, function(sent)
        posting = false
        if sent and api.nvim_win_is_valid(win) then
          api.nvim_win_close(win, true)
        end
      end)
    end)
  end, { buffer = buf, desc = "Post GitLab comment" })
  vim.cmd.startinsert()
end

local function thread_notes(thread)
  return type(thread.notes) == "table" and thread.notes or {}
end

local function own_notes(review, threads)
  local items = {}
  for _, thread in ipairs(threads) do
    if type(thread.id) == "string" and thread.id ~= "" then
      for _, note in ipairs(thread_notes(thread)) do
        local id = note.id
        if
          not note.system
          and review.user_id
          and type(note.author) == "table"
          and note.author.id == review.user_id
          and type(id) == "number"
          and id > 0
          and id % 1 == 0
        then
          items[#items + 1] = { thread = thread, note = note }
        end
      end
    end
  end
  return items
end

local function note_route(item)
  return ("/discussions/%s/notes/%d"):format(
    vim.uri_encode(item.thread.id, "rfc2396"),
    item.note.id
  )
end

local function remove_comment(review, threads, closed)
  if not review.user_id then
    return notify("Could not verify your GitLab identity", vim.log.levels.WARN)
  end
  local items = own_notes(review, threads)
  if #items == 0 then
    return notify("No comments of yours to remove here")
  end
  local function confirm(item)
    if not active(review) then
      return
    end
    require("codediff.ui.graph.confirm").ask({
      title = "Remove GitLab comment",
      lines = {
        ("Remove your comment #%d from !%d?"):format(item.note.id, review.mr.iid),
        picker.clip(one_line(item.note.body), math.max(1, math.min(72, vim.o.columns - 10))),
      },
      yes = "Remove",
      no = "Cancel",
      danger = true,
    }, function()
      if not active(review) or review.removing then
        return
      end
      review.removing = true
      local loaded = loading("Removing comment…")
      local route = review.endpoint .. note_route(item)
      client.api(review.ctx, route, { method = "DELETE" }, function(err)
        if err then
          loaded()
          review.removing = false
          return notify(err, vim.log.levels.WARN)
        end
        if closed then
          closed()
        end
        load_threads(review, nil, function()
          loaded()
          review.removing = false
          notify("Comment removed")
        end)
      end)
    end)
  end
  if #items == 1 then
    return confirm(items[1])
  end
  choose(items, "Remove one of your GitLab comments", function(item)
    return ("#%d · %s"):format(item.note.id, picker.clip(one_line(item.note.body), 100))
  end, confirm)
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
      local buf, win = float(lines, "GitLab discussion · R reply · r remove", false)
      vim.keymap.set("n", "R", function()
        api.nvim_win_close(win, true)
        compose(
          review,
          "Reply",
          "/discussions/" .. vim.uri_encode(thread.id, "rfc3986") .. "/notes"
        )
      end, { buffer = buf })
      vim.keymap.set("n", "r", function()
        remove_comment(review, { thread }, function()
          if api.nvim_win_is_valid(win) then
            api.nvim_win_close(win, true)
          end
        end)
      end, { buffer = buf, nowait = true })
    end)
  end
  load_threads(review, show)
end

local function position(review, s, file, side, line)
  local other = side == "old" and "new" or "old"
  local paired = file.lines.context[side][line]
  if not paired and not (file.new_file or file.deleted_file or file.lines[side][line]) then
    -- GitLab only sends a few context rows per hunk. Translate the rest using
    -- the full base/head diff already loaded by CodeDiff. Its ranges are
    -- one-based and half-open, including empty ranges for insertions/deletions.
    local from, to =
      side == "old" and "original" or "modified", side == "old" and "modified" or "original"
    local offset = 0
    local changed = false
    for _, hunk in ipairs(s.stored_diff_result and s.stored_diff_result.changes or {}) do
      local a, b = hunk[from], hunk[to]
      if line < a.start_line then
        break
      elseif line < a.end_line then
        changed = true
        break
      end
      offset = b.end_line - a.end_line
    end
    if not changed then
      local own_buf, other_buf = s[from .. "_bufnr"], s[to .. "_bufnr"]
      local candidate = line + offset
      if
        own_buf
        and other_buf
        and candidate > 0
        and api.nvim_buf_is_loaded(own_buf)
        and api.nvim_buf_is_loaded(other_buf)
        and api.nvim_buf_get_lines(own_buf, line - 1, line, false)[1]
          == api.nvim_buf_get_lines(other_buf, candidate - 1, candidate, false)[1]
      then
        paired = candidate
      end
    end
  end
  return vim.tbl_extend("force", review.refs, {
    position_type = "text",
    old_path = file.old_path,
    new_path = file.new_path,
    [side .. "_line"] = line,
    [other .. "_line"] = paired,
  })
end

local function threads_at_line(review, file, side, line)
  return vim.tbl_filter(function(thread)
    local first = thread_notes(thread)[1]
    local pos = first and first.position
    return client.same_refs(review.refs, pos)
      and pos[side .. "_path"] == file[side .. "_path"]
      and pos[side .. "_line"] == line
  end, review.threads)
end

local function open_inline(review, file, side, line, pos, item)
  if not active(review) then
    return
  end
  if review.draft then
    local current = review.draft
    if current.win and api.nvim_win_is_valid(current.win) and editor.config(current) then
      api.nvim_set_current_win(current.win)
    else
      notify("Return to the line with your open comment draft")
    end
    return
  end
  if item then
    local root = thread_notes(item.thread)[1].position
    if root.new_line then
      side, line = "new", root.new_line
    end
  end
  local body = item and text(item.note.body) or ""
  local draft = {
    file = file,
    side = side,
    line = line,
    note = item and item.note,
    height = math.max(3, math.min(6, #vim.split(body, "\n", { plain = true }))),
  }
  review.draft = draft
  local function close()
    if review.draft ~= draft or draft.saving then
      return
    end
    review.draft = nil
    if draft.win and api.nvim_win_is_valid(draft.win) then
      if api.nvim_get_current_win() == draft.win then
        vim.cmd.stopinsert()
      end
      api.nvim_win_close(draft.win, true)
    end
    if api.nvim_tabpage_is_valid(review.tab) then
      draw_comments(review)
    end
  end
  local function submit(value)
    if draft.saving or not active(review) then
      return
    end
    if value == "" then
      return notify("Write a comment before submitting", vim.log.levels.WARN)
    end
    if item and value == vim.trim(body) then
      return close()
    end
    vim.cmd.stopinsert()
    draft.saving = item and "Saving…" or "Submitting…"
    vim.bo[draft.buf].modifiable = false
    draw_comments(review)
    vim.schedule(function()
      post(
        review,
        item and note_route(item) or "/discussions",
        { body = value, position = not item and pos or nil },
        function(sent)
          draft.saving = nil
          if sent then
            close()
          elseif api.nvim_buf_is_valid(draft.buf) then
            vim.bo[draft.buf].modifiable = true
            draw_comments(review)
          else
            close()
          end
        end,
        item ~= nil
      )
    end)
  end
  index_threads(review)
  draw_comments(review)
  local anchor = draft.anchor
  if anchor then
    api.nvim_win_call(anchor.win, function()
      api.nvim_win_set_cursor(anchor.win, { anchor.line, 0 })
      vim.cmd("normal! zvzz")
      if anchor.offset < 0 then
        -- Reveal the heading and the deleted text too, not just enough filler
        -- for the first editable row (notably for deletions above line one).
        local reveal =
          math.min(-anchor.offset + 5, math.max(1, api.nvim_win_get_height(anchor.win) - 5))
        vim.cmd.normal({
          args = { reveal .. vim.keycode("<C-y>") },
          bang = true,
        })
      end
    end)
    vim.cmd.redraw()
  end
  if not editor.open(draft, body, submit, close) then
    close()
    notify(
      side == "old" and "Show the removed line in the split diff to edit its comment"
        or "Scroll the selected line into view to edit its comment",
      vim.log.levels.WARN
    )
  end
end

local function edit_line(review, s, file, side, line)
  -- The review already loads discussions and the user's identity in the
  -- background. A new draft does not have to wait for either network request.
  local items = own_notes(review, threads_at_line(review, file, side, line))
  local pos = position(review, s, file, side, line)
  if #items > 1 then
    return choose(items, "Which of your comments do you want to edit?", function(item)
      return ("#%d · %s"):format(item.note.id, picker.clip(one_line(item.note.body), 100))
    end, function(item)
      open_inline(review, file, side, line, pos, item)
    end)
  end
  open_inline(review, file, side, line, pos, items[1])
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
  local line = api.nvim_win_get_cursor(win)[1]
  if removed then
    if side == "old" and file.lines.old[line] == api.nvim_get_current_line() then
      return edit_line(review, s, file, "old", line)
    end
    local lines = vim.tbl_keys(file.lines.old)
    table.sort(lines)
    if #lines == 0 then
      return notify("GitLab did not supply removed lines for this file")
    end
    if #lines == 1 then
      return edit_line(review, s, file, "old", lines[1])
    end
    return choose(lines, "Comment on a removed line", function(old_line)
      return ("%d  − %s"):format(old_line, file.lines.old[old_line])
    end, function(old_line)
      if active(review) then
        edit_line(review, s, file, "old", old_line)
      end
    end)
  end
  if not side then
    return notify("Put the cursor on a file line in the diff", vim.log.levels.WARN)
  end
  edit_line(review, s, file, side, line)
end

local function remove_at_cursor(review)
  local s = lifecycle().get_session(review.tab)
  local panel = lifecycle().get_panel_view(review.tab)
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  if panel and panel.bufnr == buf then
    local loaded = loading("Looking for comments you can remove…")
    return load_threads(review, function()
      remove_comment(review, review.threads)
    end, loaded)
  end
  local selection = s and s.panel.data.current_selection
  local file = selection and review.files[selection.path]
  local side = s and diff_side(s, win, buf, file)
  if not side or (s.refresh and (s.refresh.loading or s.refresh.running)) then
    return notify("Open a changed file first", vim.log.levels.WARN)
  end
  local line = api.nvim_win_get_cursor(win)[1]
  local loaded = loading("Looking for comments you can remove…")
  load_threads(review, function()
    remove_comment(review, threads_at_line(review, file, side, line))
  end, loaded)
end

function M.approve(review)
  if not review or not active(review) or review.approval_pending then
    return
  end
  if review.approval_window and api.nvim_win_is_valid(review.approval_window) then
    api.nvim_set_current_win(review.approval_window)
    return
  end
  local revoke = review.approved == true
  local win = require("codediff.ui.graph.confirm").ask({
    title = revoke and "Revoke GitLab approval" or "Approve GitLab merge request",
    lines = {
      revoke and ("Revoke your approval of GitLab MR !%d?"):format(review.mr.iid)
        or ("Approve GitLab MR !%d at %s?"):format(review.mr.iid, review.refs.head_sha:sub(1, 8)),
    },
    yes = revoke and "Revoke approval" or "Approve",
    no = "Cancel",
  }, function()
    if not active(review) or review.approval_pending then
      return
    end
    if (review.approved == true) ~= revoke then
      return notify("Approval status changed. Press gA to try again.", vim.log.levels.WARN)
    end
    review.approval_pending = revoke and "Revoking…" or "Approving…"
    local loaded = loading(revoke and "Revoking approval…" or "Approving merge request…")
    header(review)
    local function finish()
      loaded()
      review.approval_pending = nil
      header(review)
    end
    latest(review, function()
      client.api(
        review.ctx,
        review.endpoint .. (revoke and "/unapprove" or "/approve"),
        revoke and { method = "POST" } or { body = { sha = review.refs.head_sha } },
        function(err)
          if not err then
            review.approved = not revoke
            review.approval_changed = true
          end
          finish()
          if err then
            notify(err, vim.log.levels.WARN)
          else
            notify(revoke and "Approval revoked" or "Merge request approved")
          end
        end
      )
    end, finish)
  end)
  if win then
    review.approval_window = win
    vim.wo[win].winhighlight = revoke
        and "FloatBorder:DiagnosticWarn,FloatTitle:DiagnosticWarn,DiagnosticOk:DiagnosticWarn"
      or "FloatBorder:DiagnosticOk,FloatTitle:DiagnosticOk"
  end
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
      M.pick(review.ctx, review.origin, review.picker)
    end
  end
  local actions = {
    ["<Esc>"] = { back, "Back to the changed files or merge requests" },
    ["C"] = {
      function()
        comment(review, true)
      end,
      "Comment on a removed line (picker)",
    },
    ["r"] = {
      function()
        remove_at_cursor(review)
      end,
      "Remove one of your comments",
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
      "Approve or revoke approval for this merge request",
    },
    ["gr"] = {
      function()
        open_in_browser(review)
      end,
      "Open this merge request in the browser",
    },
    ["gl"] = {
      function()
        send_merge_review(review)
      end,
      "Ask the agent pane to review merging this branch into the project's head",
    },
    ["<D-S-j>"] = {
      function()
        require("core.review-search").search()
      end,
      "Search the text of the changed files",
    },
    ["gR"] = {
      function()
        M.open_mr(
          review.ctx,
          review.origin,
          review.mr,
          { replacement = tab, picker = review.picker }
        )
      end,
      "Refresh this merge request",
    },
  }
  local comment_action = {
    function()
      comment(review, false)
    end,
    "Comment on the current line",
  }
  local help = {
    function()
      shortcut_help(actions, comment_action)
    end,
    "Show merge request shortcuts",
  }
  s.back = { key = { "<Esc>" }, fn = back, desc = actions["<Esc>"][2] }
  local function apply()
    local current = life.get_session(tab)
    if reviews[tab] == review and current then
      local panel = life.get_panel_view(tab)
      local resolve = require("codediff.keymap.resolve")
      local normalize = require("codediff.keymap.normalize")
      local explorer = resolve.keymaps_for("explorer")
      local view = resolve.keymaps_for("view")
      local function map(buf, key, action)
        if buf and api.nvim_buf_is_valid(buf) then
          life.set_buf_keymap(
            tab,
            buf,
            "n",
            key,
            action[1],
            { silent = true, nowait = true, desc = action[2] },
            { priority = 10 }
          )
        end
      end
      if panel then
        -- The files pane represents a server snapshot, not a working-tree repository.
        local function remove(keys, names)
          for _, name in ipairs(names) do
            for _, key in ipairs(normalize.key_list(keys[name])) do
              if not actions[key] then
                life.del_buf_keymap(tab, panel.bufnr, "n", key)
              end
            end
          end
        end
        remove(explorer, {
          "stage_all",
          "unstage_all",
          "toggle_stage",
          "toggle_stage_all",
          "undo_commit",
          "commit",
          "stash",
          "stash_apply",
          "pull",
          "push",
          "fetch",
          "checkout_branch",
          "rename_branch",
          "open_repo",
          "skip_file",
          "restore",
          "toggle_inline_actions",
          "toggle_staged",
          "toggle_changes",
          "refresh",
        })
        remove(
          view,
          { "diff_get", "diff_put", "toggle_stage", "toggle_staged_view", "copy_reference" }
        )
        for _, key in ipairs(normalize.key_list(explorer.refresh)) do
          map(panel.bufnr, key, actions.gR)
        end
      end
      for _, buf in pairs({ current.original_bufnr, current.modified_bufnr, panel and panel.bufnr }) do
        for key, action in pairs(actions) do
          map(buf, key, action)
        end
        for _, key in ipairs(normalize.key_list(view.show_help)) do
          map(buf, key, help)
        end
        map(buf, "?", help)
      end
      for _, buf in pairs({ current.original_bufnr, current.modified_bufnr }) do
        if not panel or buf ~= panel.bufnr then
          map(buf, "c", comment_action)
        end
      end
      header(review)
      draw_comments(review)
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
  api.nvim_create_autocmd("WinScrolled", {
    group = group,
    callback = function()
      local draft = review.draft
      if draft and draft.anchor and api.nvim_get_current_tabpage() == tab then
        vim.schedule(function()
          if review.draft == draft then
            editor.place(draft)
          end
        end)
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

local function show_review(ctx, origin, mr, diffs, opts)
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
  if opts.replacement and not lifecycle().close(opts.replacement) then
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
    picker = opts.picker,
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
      review.user_id = user.id
      client.api(ctx, review.endpoint .. "/approvals", nil, function(approval_err, approvals)
        if not approval_err and reviews[tab] == review and not review.approval_changed then
          review.approved = vim.iter(approvals.approved_by or {}):any(function(entry)
            return entry.user and entry.user.id == user.id
          end)
          header(review)
        end
      end)
    end
  end)
end

function M.open_mr(ctx, origin, item, opts)
  if not valid_iid(item.iid) then
    return
  end
  opts = opts or {}
  local start = api.nvim_get_current_tabpage()
  local loaded = loading(("Loading merge request !%d…"):format(item.iid))
  local function current()
    return api.nvim_win_is_valid(origin)
      and api.nvim_get_current_tabpage() == start
      and (not opts.current or opts.current())
  end
  local path = endpoint(item.iid)
  client.api(ctx, path, nil, function(err, mr)
    if not current() then
      return loaded()
    elseif err then
      loaded()
      return notify(err, vim.log.levels.WARN)
    elseif not client.valid_refs(mr.diff_refs) then
      loaded()
      return notify("GitLab has not prepared the MR diff yet", vim.log.levels.WARN)
    end
    client.pages(ctx, path .. "/diffs", function(diff_err, diffs)
      if not current() then
        return loaded()
      elseif diff_err then
        loaded()
        return notify(diff_err, vim.log.levels.WARN)
      end
      -- The list endpoint follows the current version. Reject a push during pagination.
      client.api(ctx, path, nil, function(check_err, current_mr)
        if not current() then
          return loaded()
        elseif check_err then
          loaded()
          return notify(check_err, vim.log.levels.WARN)
        elseif not client.same_refs(mr.diff_refs, current_mr.diff_refs) then
          loaded()
          return notify(
            "The MR changed while loading; reopen it to review the new version",
            vim.log.levels.WARN
          )
        end
        client.ensure_objects(ctx, item.iid, mr.diff_refs, function(fetch_err)
          loaded()
          if not current() then
            return
          elseif fetch_err then
            notify(fetch_err, vim.log.levels.WARN)
          else
            show_review(ctx, origin, current_mr, diffs, opts)
          end
        end)
      end)
    end)
  end)
end

local function referenced_mr(ctx, reference)
  local project, iid = reference:match("^([%w_.%/-]+)!(%d+)$")
  if not iid then
    local host
    host, project, iid =
      reference:match("^https://([%w.%-]+)/([%w_.%/-]+)/%-/merge_requests/(%d+)$")
    if host and host:lower() ~= ctx.host:lower() then
      return
    end
  end
  if not iid then
    iid, project = reference:match("^!(%d+)$"), ctx.project
  end
  iid = tonumber(iid)
  if not iid or iid < 1 or not project or not project:find("/", 1, true) then
    return
  end
  for _, part in ipairs(vim.split(project, "/", { plain = true })) do
    if part == "" or part == "." or part == ".." then
      return
    end
  end
  return { iid = iid, project = project }
end

local function message_mr(ctx, message)
  -- The GitLab-generated merge/squash footer is more specific than commit
  -- membership: a commit can belong to several unrelated merge requests.
  for _, line in ipairs(vim.split(message, "\n", { plain = true })) do
    local reference = line:match("^%s*[Ss]ee merge request%s+(%S+)%s*$")
    if reference then
      local item = referenced_mr(ctx, reference)
      if item then
        return item
      end
    end
  end
  local subject = message:match("^[^\n]+") or ""
  local item = referenced_mr(ctx, subject:match("%((!%d+)%)%s*$") or "")
  if item then
    return item
  end
  for link in message:gmatch("https://[%w.%-]+/[%w_.%/-]+/%-/merge_requests/%d+%f[^%w/]") do
    local ref = referenced_mr(ctx, link)
    if ref then
      if item and (item.project ~= ref.project or item.iid ~= ref.iid) then
        return
      end
      item = ref
    end
  end
  return item
end

function M.from_graph()
  local graph_ui = require("codediff.ui.graph")
  local graph = graph_ui.get()
  if not graph or not api.nvim_win_is_valid(graph.winid) then
    return
  end
  local origin, root = api.nvim_get_current_win(), graph.root
  local function selected()
    if graph.details and origin == graph.details.winid and graph.details.commit then
      return graph.details.commit
    end
    return graph_ui.commit_at(graph, api.nvim_win_get_cursor(graph.winid)[1])
  end
  local commit = selected()
  local hash = commit and commit.hash
  if not hash or not hash:match("^%x+$") or (#hash ~= 40 and #hash ~= 64) then
    return notify("Select a commit in the Git Graph", vim.log.levels.WARN)
  end
  if not client.available() then
    return notify("Install the GitLab CLI: brew install glab", vim.log.levels.WARN)
  end
  local loaded = loading(("Finding the merge request branch for %s…"):format(hash:sub(1, 8)))
  local function current()
    if
      graph_ui.get() ~= graph
      or graph.root ~= root
      or not api.nvim_win_is_valid(graph.winid)
      or api.nvim_get_current_win() ~= origin
    then
      return false
    end
    local now = selected()
    return now and now.hash == hash
  end
  local ctx, err = client.context(root)
  if not ctx then
    loaded()
    return notify(err, vim.log.levels.WARN)
  end
  local function pick_branch(project, branch)
    loaded()
    if not current() then
      return
    elseif type(branch) ~= "string" or branch == "" then
      return notify(
        "Could not identify a branch for commit " .. hash:sub(1, 8),
        vim.log.levels.WARN
      )
    end
    M.pick(project, origin, { source_branch = branch, current = current })
  end
  local function graph_branch()
    for row, entry in ipairs(graph.commits) do
      if entry.hash == hash then
        return require("codediff.ui.graph.format").branch_names(graph.commits)[row]
      end
    end
  end
  local function lookup(message)
    if not current() then
      return loaded()
    end
    local item = message_mr(ctx, message)
    if not item then
      return pick_branch(ctx, graph_branch())
    end
    -- A merge commit is displayed on the target branch. Read the linked MR's
    -- source branch instead, even if that branch has since been deleted.
    local project = vim.tbl_extend("force", ctx, { project = item.project })
    client.api(project, endpoint(item.iid), nil, function(api_err, mr, status)
      if not current() then
        return loaded()
      elseif status == "401" then
        loaded()
        return choose(
          { "Sign in to " .. ctx.host .. " with a token" },
          api_err .. " · " .. project.project,
          tostring,
          function()
            client.login(project, function()
              if current() then
                M.from_graph()
              end
            end)
          end
        )
      elseif api_err then
        loaded()
        return notify(api_err, vim.log.levels.WARN)
      end
      pick_branch(project, mr.source_branch)
    end)
  end
  local cached = graph.details_cache and graph.details_cache[hash]
  if cached and type(cached.message) == "string" then
    return lookup(cached.message)
  end
  vim.system(
    { "git", "show", "-s", "--format=%B", "--no-show-signature", hash, "--" },
    { cwd = root, text = true, timeout = 10000 },
    vim.schedule_wrap(function(result)
      -- Without a local message, use the branch shown in the graph.
      lookup(result.code == 0 and text(result.stdout) or "")
    end)
  )
end

function M.pick(ctx, origin, opts)
  opts = opts or {}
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
  local branch = opts.source_branch
  local route = "merge_requests?state=opened&order_by=updated_at&sort=desc"
  if branch then
    route = route .. "&source_branch=" .. vim.uri_encode(branch, "rfc2396")
  end
  local loaded = loading("Loading merge requests…")
  client.pages(ctx, route, function(err, items, status)
    loaded()
    if
      not api.nvim_win_is_valid(origin)
      or api.nvim_get_current_win() ~= origin
      or (opts.current and not opts.current())
    then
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
            M.pick(ctx, origin, opts)
          elseif action == "Open project in browser" then
            local _, open_err =
              vim.ui.open("https://" .. ctx.host .. "/" .. vim.uri_encode(ctx.project, "rfc3986"))
            if open_err then
              notify("Could not open the project's browser page", vim.log.levels.WARN)
            end
          else
            client.login(ctx, function()
              M.pick(ctx, origin, opts)
            end)
          end
        end
      )
    end
    if branch then
      items = vim.tbl_filter(function(mr)
        return mr.source_branch == branch
      end, items)
    end
    if #items == 0 then
      return notify(
        "No open merge requests in "
          .. ctx.project
          .. (branch and " for " .. one_line(branch) or "")
      )
    end
    local function fields(mr)
      return {
        "!" .. mr.iid,
        (mr.draft and "[Draft] " or "") .. one_line(mr.title),
        author(mr.author),
        one_line(mr.source_branch) .. " → " .. one_line(mr.target_branch),
        picker.age(mr.created_at or mr.updated_at),
      }
    end
    local title = "Open merge requests · "
      .. ctx.project
      .. (branch and " · " .. one_line(branch) or "")
    local closing, confirmation
    local function close_mr(list, selection)
      if closing then
        return
      end
      if confirmation and api.nvim_win_is_valid(confirmation) then
        api.nvim_set_current_win(confirmation)
        return
      end
      local marked, targets = {}, {}
      for _, entry in ipairs(selection) do
        if entry.item and valid_iid(entry.item.iid) then
          marked[entry.item.iid] = true
        end
      end
      for _, item in ipairs(items) do
        if marked[item.iid] then
          targets[#targets + 1] = item
          marked[item.iid] = nil
        end
      end
      local count = #targets
      if count == 0 then
        return
      end
      local single = count == 1 and targets[1] or nil
      local lines = {
        single and ("Close GitLab MR !%d?"):format(single.iid)
          or ("Close %d GitLab merge requests?"):format(count),
      }
      local function preview(label)
        lines[#lines + 1] = picker.clip(label, math.max(1, math.min(72, vim.o.columns - 10)))
      end
      if single then
        preview(one_line(single.title))
      else
        for index = 1, math.min(count, 6) do
          local mr = targets[index]
          preview(("!%d · %s"):format(mr.iid, one_line(mr.title)))
        end
        if count > 6 then
          preview(("… and %d more"):format(count - 6))
        end
      end
      confirmation = require("codediff.ui.graph.confirm").ask({
        title = single and "Close GitLab merge request" or "Close GitLab merge requests",
        lines = lines,
        yes = single and "Close merge request" or ("Close %d merge requests"):format(count),
        no = "Cancel",
      }, function()
        if list.closed or closing or not api.nvim_win_is_valid(origin) then
          return
        end
        closing = true
        local finished = loading(
          single and ("Closing merge request !%d…"):format(single.iid)
            or ("Closing %d merge requests…"):format(count)
        )
        local succeeded, failed, first_error = {}, {}, nil
        local function complete()
          closing = false
          finished()
          for index = #items, 1, -1 do
            if succeeded[items[index].iid] then
              table.remove(items, index)
            end
          end
          local closed = count - #failed
          if closed > 0 and not list.closed then
            list.list:set_selected()
            list:find()
          end
          if #failed > 0 then
            local failures = picker.clip(table.concat(failed, ", "), 64)
            notify(
              ("Closed %d of %d merge requests. Failed: %s. %s"):format(
                closed,
                count,
                failures,
                first_error
              ),
              vim.log.levels.WARN
            )
          elseif single then
            notify(("Merge request !%d closed"):format(single.iid))
          else
            notify(("Closed %d merge requests"):format(count))
          end
        end
        local function close_next(index)
          local mr = targets[index]
          if not mr then
            return complete()
          end
          client.api(ctx, endpoint(mr.iid), {
            method = "PUT",
            body = { state_event = "close" },
          }, function(close_err)
            if close_err then
              failed[#failed + 1] = "!" .. mr.iid
              first_error = first_error or close_err
            else
              succeeded[mr.iid] = true
            end
            vim.schedule(function()
              close_next(index + 1)
            end)
          end)
        end
        close_next(1)
      end)
      if confirmation then
        vim.wo[confirmation].winhighlight =
          "FloatBorder:GitLabReviewClose,FloatTitle:GitLabReviewClose,DiagnosticOk:GitLabReviewClose"
      end
    end
    choose(
      items,
      title,
      function(mr)
        return table.concat(fields(mr), "   ")
      end,
      function(mr)
        if api.nvim_win_is_valid(origin) then
          M.open_mr(ctx, origin, mr, { current = opts.current, picker = opts })
        end
      end,
      picker.options(#items, fields, {
        close = close_mr,
        send_review = function(mr)
          local source, target = one_line(mr.source_branch), one_line(mr.target_branch)
          if not valid_iid(mr.iid) or source == "" or target == "" then
            return notify("This merge request is missing branch information", vim.log.levels.WARN)
          end
          require("core.herdr-ref").send_text(
            ("Review merging %q -> %q on project %q (merge request !%d)."):format(
              source,
              target,
              one_line(ctx.project),
              mr.iid
            )
          )
        end,
      })
    )
  end)
end

return M
