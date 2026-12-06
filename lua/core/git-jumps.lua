-- Keep whole Git layouts in history without loading virtual diff buffers in an editor.
-- An F4 departure adds a layout-level return point.
-- A gd/gr/… departure (leave_for_jump) opens the file elsewhere and then jumps: Ctrl+O from
-- where that jump landed goes straight back to the diff, not to the file the jump started from.
local M = {}
local api = vim.api
local returns = {}
local forward = {}
local origins = {}
local commit_origins = setmetatable({}, { __mode = "k" })
local navigating = false
local leaving_for_jump = false

local function focus(win)
  navigating = true
  local ok, err = pcall(api.nvim_set_current_win, win)
  navigating = false
  if not ok then
    error(err)
  end
end

local function position(win)
  return api.nvim_win_call(win, function()
    return {
      win = win,
      buf = api.nvim_get_current_buf(),
      cursor = api.nvim_win_get_cursor(0),
      index = vim.fn.getjumplist()[2],
    }
  end)
end

local function restore(state)
  if not api.nvim_buf_is_valid(state.buf) then
    return
  end
  local offset = vim.fn.getjumplist()[2] - state.index
  if offset ~= 0 then
    vim.cmd.normal({
      args = { math.abs(offset) .. vim.keycode(offset > 0 and "<C-o>" or "<C-i>") },
      bang = true,
    })
  end
  api.nvim_win_set_buf(state.win, state.buf)
  local cursor = { math.min(state.cursor[1], api.nvim_buf_line_count(state.buf)), state.cursor[2] }
  api.nvim_win_set_cursor(state.win, cursor)
end

local function remember_forward(origin, editor)
  local state = position(origin)
  state.origin, state.editor = origin, editor
  state.destination = position(editor)
  forward[#forward + 1] = state
end

local function in_git()
  local tab = api.nvim_get_current_tabpage()
  local lifecycle = package.loaded["codediff.ui.lifecycle"]
  local graph = package.loaded["codediff.ui.graph"]
  return (lifecycle and (lifecycle.get_session(tab) or lifecycle.get_panel(tab)))
    or (graph and graph.get(tab))
end

local function jump(direction)
  local win = api.nvim_get_current_win()
  local next_view = forward[#forward]
  if direction == "forward" and next_view and next_view.origin == win then
    if
      in_git()
      or api.nvim_get_current_buf() == next_view.buf
        and vim.fn.getjumplist()[2] >= next_view.index
    then
      table.remove(forward)
      if api.nvim_win_is_valid(next_view.editor) then
        local from_git = in_git()
        focus(next_view.editor)
        if not in_git() then
          restore(next_view.destination)
        end
        if from_git and not in_git() then
          returns[next_view.editor] =
            { origin = win, buf = api.nvim_get_current_buf(), index = vim.fn.getjumplist()[2] }
        end
        return
      end
    end
  end
  if in_git() then
    local origin = origins[api.nvim_get_current_tabpage()]
    if direction == "back" and origin and api.nvim_win_is_valid(origin.win) then
      focus(origin.win)
      if not in_git() then
        restore(origin)
        returns[origin.win] = nil
      end
      remember_forward(origin.win, win)
    end
    return
  end
  local mark = returns[win]
  if direction == "back" and mark then
    local index = vim.fn.getjumplist()[2]
    -- after a jump from the diff, the place it landed is one entry past the departure
    local back_home = mark.jump and index <= mark.index + 1
      or api.nvim_get_current_buf() == mark.buf and index <= mark.index
    if back_home then
      returns[win] = nil
      if api.nvim_win_is_valid(mark.origin) then
        remember_forward(mark.origin, win)
        focus(mark.origin)
        return
      end
    end
  end
  api.nvim_feedkeys(vim.keycode(direction == "back" and "<C-o>" or "<C-i>"), "nx", false)
end

local function return_to_graph()
  local graphs = package.loaded["codediff.ui.graph"]
  if not graphs then
    return
  end
  local tab = api.nvim_get_current_tabpage()
  local lifecycle = package.loaded["codediff.ui.lifecycle"]
  local session = lifecycle and lifecycle.get_session(tab)
  local origin = session and commit_origins[session]
  local graph = origin and origin.graph or graphs.get(tab)
  if not graph or graphs.get(graph.tabpage) ~= graph or not api.nvim_win_is_valid(graph.winid) then
    return
  end

  local mode = vim.fn.mode()
  if mode:sub(1, 1) == "i" then
    vim.cmd.stopinsert()
  elseif mode == "v" or mode == "V" or mode == "\22" then
    vim.cmd.normal({ args = { vim.keycode("<Esc>") }, bang = true })
  end
  if origin and not lifecycle.close(tab) then
    return
  end
  if not api.nvim_win_is_valid(graph.winid) then
    return
  end
  focus(graph.winid)
  if origin then
    for line, commit in ipairs(graph.commits) do
      if commit.hash == origin.hash then
        api.nvim_win_set_cursor(graph.winid, { line, 0 })
        -- Keep Enter from reopening the old details while the cursor-move debounce runs.
        require("codediff.ui.graph.details").show(graph, commit)
        break
      end
    end
  end
end

function M.setup()
  local previous
  local group = api.nvim_create_augroup("GitLayoutHistory", { clear = true })
  api.nvim_create_autocmd("TabLeave", {
    group = group,
    callback = function()
      if not navigating then
        previous = position(api.nvim_get_current_win())
      end
    end,
  })
  api.nvim_create_autocmd("TabEnter", {
    group = group,
    callback = function()
      if not navigating and previous then
        origins[api.nvim_get_current_tabpage()] = previous
        forward = {}
      end
    end,
  })
  vim.keymap.set("n", "<C-o>", function()
    for _ = 1, vim.v.count1 do
      jump("back")
    end
  end, { desc = "Jump back (whole Git view)" })
  vim.keymap.set("n", "<C-i>", function()
    for _ = 1, vim.v.count1 do
      jump("forward")
    end
  end, { desc = "Jump forward (whole Git view)" })
  vim.keymap.set("n", "<C-,>", function()
    for _ = 1, vim.v.count1 do
      jump("forward")
    end
  end, { desc = "Jump forward (whole Git view)" })
  vim.keymap.set(
    { "n", "i", "x" },
    "<C-Esc>",
    return_to_graph,
    { desc = "Return to the Git Graph commit" }
  )
end

--- In a diff pane: open the same file in an editor tab before a jump (gd, gr, …) so the jump
--- lands there; Ctrl+O from where it lands returns to the diff in one step.
function M.leave_for_jump()
  local lifecycle = package.loaded["codediff.ui.lifecycle"]
  if not (lifecycle and lifecycle.get_session(api.nvim_get_current_tabpage())) then
    return
  end
  leaving_for_jump = true
  local ok, err = pcall(require("codediff.ui.view.actions.panes").open_current_elsewhere)
  leaving_for_jump = false
  if not ok then
    error(err)
  end
  return err
end

-- A review shows GitLab's revision, not the checked-out file. Translate an unchanged
-- line into the working buffer before asking its language server about that symbol.
function M.definition_source(done)
  local lifecycle = package.loaded["codediff.ui.lifecycle"]
  local s = lifecycle and lifecycle.get_session(api.nvim_get_current_tabpage())
  if not (s and s.panel and s.panel.data and s.panel.data.snapshot) then
    M.leave_for_jump()
    return done()
  end
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  if win ~= s.original_win and win ~= s.modified_win then
    return
  end
  local cursor = api.nvim_win_get_cursor(win)
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local original, modified = lifecycle.get_paths(api.nvim_get_current_tabpage())
  local path = win == s.original_win and not s.single_side and s.layout ~= "inline" and original
    or modified
  if not path or path.absolute == "" or vim.fn.filereadable(path.absolute) ~= 1 then
    return vim.notify("This review file is not available in the working tree", vim.log.levels.WARN)
  end
  local work = vim.fn.bufadd(path.absolute)
  vim.fn.bufload(work)
  local working = api.nvim_buf_get_lines(work, 0, -1, false)
  local function join(contents)
    return table.concat(contents, "\n") .. "\n"
  end
  local line = cursor[1]
  local target = line
  for _, change in ipairs(vim.diff(join(lines), join(working), { result_type = "indices" })) do
    local start, count, _, replacement = unpack(change)
    if count == 0 then
      if line > start then
        target = target + replacement
      end
    elseif line >= start + count then
      target = target + replacement - count
    elseif line >= start then
      target = nil
      break
    end
  end
  if not target or lines[line] ~= working[target] then
    return vim.notify(
      "This review line differs from the working tree; open the MR revision to jump to its definition",
      vim.log.levels.WARN
    )
  end
  -- CodeDiff's navigation opens the *new* path for renames; do not query that path
  -- using coordinates derived from the old file.
  if
    path == original
    and modified
    and modified.absolute ~= ""
    and path.absolute ~= modified.absolute
  then
    return vim.notify("Jump from the new side of this renamed file", vim.log.levels.WARN)
  end
  if M.leave_for_jump() then
    local destination = api.nvim_get_current_win()
    vim.schedule(function()
      if api.nvim_get_current_win() == destination and api.nvim_get_current_buf() == work then
        api.nvim_win_set_cursor(destination, { target, cursor[2] })
        done()
      end
    end)
  end
end

function M.attach()
  local graph = require("codediff.ui.graph")
  if not graph._focus_commit_change then
    graph._focus_commit_change = true
    local bind_back = graph.bind_back
    graph.bind_back = function(source, commit, to_commits)
      bind_back(source, commit, to_commits)
      local session = require("codediff.ui.lifecycle").get_session(api.nvim_get_current_tabpage())
      if session and api.nvim_get_current_tabpage() ~= source.tabpage then
        commit_origins[session] = { graph = source, hash = commit.hash }
      end
      -- Focus the modified pane before its asynchronous diff finishes loading.
      -- CodeDiff's jump_to_first_change then positions it at the first hunk,
      -- and F4 uses that cursor instead of the file list's default line 1.
      -- A whole-branch review instead starts in its changed-files list.
      if
        not to_commits
        and session
        and session.back
        and session.modified_win
        and api.nvim_win_is_valid(session.modified_win)
      then
        api.nvim_set_current_win(session.modified_win)
      end
    end
  end
  local panes = require("codediff.ui.view.actions.panes")
  if panes._layout_jumps then
    return
  end
  panes._layout_jumps = true
  local open = panes.open_in_prev_tab
  panes.open_in_prev_tab = function(ctx)
    local origin = api.nvim_get_current_win()
    open(ctx)
    if api.nvim_win_is_valid(origin) and api.nvim_get_current_tabpage() ~= ctx.tabpage then
      returns[api.nvim_get_current_win()] = {
        origin = origin,
        buf = api.nvim_get_current_buf(),
        index = vim.fn.getjumplist()[2],
        jump = leaving_for_jump,
      }
      forward = {}
    end
  end
end

return M
