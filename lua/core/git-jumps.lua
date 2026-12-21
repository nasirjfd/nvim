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

-- gd in a diff pane that shows a Git revision (a commit, a branch or MR review, a codediff:// buffer).
-- The language server knows only the files on disk, so:
--   * when the cursor line is on disk unchanged, the server is asked there (the file opens in an editor
--     tab first) and its answer is used when it lands on the name;
--   * otherwise (the line, the file or the definition is not on disk, or the server lands elsewhere) the
--     declaration is looked up in the revision itself (git grep, `M.declares`) and opened: in the file on disk when that
--     line is there unchanged, else in the revision's version of the file (a read-only codediff:// buffer).

--- Lines of `from` -> line in `to`, or nil when the line is inside a change.
local function map_line(from, to, line)
  local function join(contents)
    return table.concat(contents, "\n") .. "\n"
  end
  local target = line
  for _, change in ipairs(vim.diff(join(from), join(to), { result_type = "indices" })) do
    local start, count, _, replacement = unpack(change)
    if count == 0 then
      if line > start then
        target = target + replacement
      end
    elseif line >= start + count then
      target = target + replacement - count
    elseif line >= start then
      return nil
    end
  end
  if from[line] ~= to[target] then
    return nil
  end
  return target
end

local function git(root, args)
  local result = vim.system(vim.list_extend({ "git", "-C", root }, args), { text = true }):wait()
  return result.code == 0 and result.stdout or nil
end

local function disk_lines(file)
  if vim.fn.filereadable(file) ~= 1 then
    return nil
  end
  local buf = vim.fn.bufnr(file)
  if buf ~= -1 and api.nvim_buf_is_loaded(buf) then
    return api.nvim_buf_get_lines(buf, 0, -1, false)
  end
  return vim.fn.readfile(file)
end

--- The Git revision the current window shows, or nil (a file on disk, no Git view).
local function revision_context()
  local tab, win, buf =
    api.nvim_get_current_tabpage(), api.nvim_get_current_win(), api.nvim_get_current_buf()
  local lifecycle = package.loaded["codediff.ui.lifecycle"]
  local s = lifecycle and lifecycle.get_session(tab)
  local ctx
  if s and (win == s.original_win or win == s.modified_win) then
    local original_side = buf == s.original_bufnr and buf ~= s.modified_bufnr
    local rev = original_side and s.original_revision or s.modified_revision
    if not rev or rev == "WORKING" or not s.git_root then
      return nil
    end
    local original, modified = lifecycle.get_paths(tab)
    local p = original_side and original or modified
    if not p or p.absolute == "" then
      return nil
    end
    local rel = p.relative ~= "" and p.relative or p.absolute:sub(#s.git_root + 2)
    ctx = { root = s.git_root, rev = rev, rel = rel, diff = true }
    -- the old side of a renamed file has no file of its own on disk
    local renamed = original_side
      and modified
      and modified.absolute ~= ""
      and modified.absolute ~= p.absolute
    ctx.work = not renamed and p.absolute or nil
  else
    local vf = package.loaded["codediff.core.virtual_file"]
    local root, rev, rel
    if vf then
      root, rev, rel = vf.parse_url(api.nvim_buf_get_name(buf))
    end
    if not root then
      return nil
    end
    ctx =
      { root = root, rev = rev == ":0" and "STAGED" or rev, rel = rel, work = root .. "/" .. rel }
  end
  ctx.win, ctx.buf, ctx.tab = win, buf, tab
  ctx.cursor = api.nvim_win_get_cursor(win)
  -- the name under the cursor (`$name` too) and what qualifies it (`Class::name`)
  local text = api.nvim_get_current_line()
  local col = ctx.cursor[2] + 1
  if text:sub(col, col) == "$" then
    col = col + 1
  end
  local from, to = col, col
  while from > 1 and text:sub(from - 1, from - 1):match("[%w_]") do
    from = from - 1
  end
  while to <= #text and text:sub(to, to):match("[%w_]") do
    to = to + 1
  end
  ctx.name = text:sub(from, to - 1)
  ctx.qualifier = text:sub(1, from - 1):match("([%w_]+)::%$?$")
  return ctx
end

local function blob(ctx, rel)
  return (ctx.rev == "STAGED" and ":0:" or ctx.rev .. ":") .. rel
end

local function revision_lines(ctx, rel)
  if rel == ctx.rel and api.nvim_buf_is_valid(ctx.buf) then
    return api.nvim_buf_get_lines(ctx.buf, 0, -1, false)
  end
  local out = git(ctx.root, { "show", blob(ctx, rel) })
  return out and vim.split(out:gsub("\n$", ""), "\n", { plain = true }) or nil
end

-- The window a file opens in from a diff: the previous tab's editor window, else a new first tab
-- (like CodeDiff's "open in previous tab").
local function editor_window()
  local lifecycle = package.loaded["codediff.ui.lifecycle"]
  local current = api.nvim_get_current_tabpage()
  if not (lifecycle and lifecycle.get_session(current)) then
    return api.nvim_get_current_win(), nil
  end
  local origin = api.nvim_get_current_win()
  local tabs = api.nvim_list_tabpages()
  for index, tab in ipairs(tabs) do
    if tab == current and index > 1 and not lifecycle.get_session(tabs[index - 1]) then
      for _, win in ipairs(api.nvim_tabpage_list_wins(tabs[index - 1])) do
        local b = api.nvim_win_get_buf(win)
        if
          api.nvim_win_get_config(win).relative == ""
          and vim.bo[b].buftype == ""
          and not vim.wo[win].winfixbuf
        then
          focus(win)
          return win, origin
        end
      end
    end
  end
  vim.cmd("tabnew")
  vim.cmd("tabmove 0")
  return api.nvim_get_current_win(), origin
end

local function place(win, line, col)
  if not api.nvim_win_is_valid(win) then
    return
  end
  local buf = api.nvim_win_get_buf(win)
  pcall(api.nvim_win_set_cursor, win, { math.min(line, api.nvim_buf_line_count(buf)), col })
  api.nvim_win_call(win, function()
    pcall(vim.cmd, "normal! zvzz")
  end)
end

--- Open a declaration found in the revision: on disk when that line is there unchanged, else in the
--- revision's version of the file.
local function open_declaration(ctx, match)
  local lines = revision_lines(ctx, match.path)
  local abs = ctx.root .. "/" .. match.path
  local on_disk = disk_lines(abs)
  local line = lines and on_disk and map_line(lines, on_disk, match.lnum)
  -- in the pane's own file, not on disk: move in the pane itself
  if
    not line
    and match.path == ctx.rel
    and api.nvim_win_is_valid(ctx.win)
    and api.nvim_win_get_buf(ctx.win) == ctx.buf
  then
    if api.nvim_get_current_win() ~= ctx.win then
      focus(ctx.win)
    end
    vim.cmd("normal! m'")
    return place(ctx.win, match.lnum, match.col)
  end
  local file = line and abs
    or require("codediff.core.virtual_file").create_url(
      ctx.root,
      ctx.rev == "STAGED" and ":0" or ctx.rev,
      match.path
    )
  line = line or match.lnum
  local win, origin = editor_window()
  vim.cmd("normal! m'")
  local existing = vim.fn.bufnr(file)
  if existing == -1 or api.nvim_win_get_buf(win) ~= existing then
    local ok, err = pcall(vim.cmd, "hide edit " .. vim.fn.fnameescape(file))
    if not ok then
      return vim.notify(tostring(err), vim.log.levels.ERROR)
    end
  end
  local buf = api.nvim_win_get_buf(win)
  if line > api.nvim_buf_line_count(buf) then
    -- a revision buffer fills in asynchronously
    api.nvim_create_autocmd("User", {
      pattern = "CodeDiffVirtualFileLoaded",
      callback = function(ev)
        if ev.data and ev.data.buf ~= buf then
          return
        end
        if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
          place(win, line, match.col)
        end
        return true
      end,
    })
  else
    place(win, line, match.col)
  end
  if origin and api.nvim_win_is_valid(origin) then
    returns[win] = { origin = origin, buf = buf, index = vim.fn.getjumplist()[2] }
    forward = {}
  end
end

local KEYWORDS =
  { "class", "interface", "trait", "enum", "struct", "type", "def", "fn", "func", "module" }
local MODIFIERS = { "public", "protected", "private", "var", "static", "readonly" }

--- Whether `text` declares `name` (an identifier), in the usual languages.
function M.declares(text, name)
  local n = "%f[%w_]" .. name .. "%f[^%w_]"
  local fn = "%f[%w_]function%s+"
  if
    text:find(fn .. "&?" .. n .. "%s*%(")
    or text:find(fn .. "[%w_.:]*[.:]" .. n .. "%s*%(")
    or text:find("%f[%w_]func%s*%b()%s*" .. n .. "%s*[%[(]")
    or text:find("%f[%w_]const%s+" .. n .. "%s*=")
    or text:find("%f[%w_]const%s+[%w_?\\]+%s+" .. n .. "%s*=")
    or text:find("%f[%w_]case%s+" .. n .. "%s*[=;]")
  then
    return true
  end
  for _, keyword in ipairs(KEYWORDS) do
    if text:find("%f[%w_]" .. keyword .. "%s+" .. n) then
      return true
    end
  end
  for _, modifier in ipairs(MODIFIERS) do
    if text:find("%f[%w_]" .. modifier .. "%f[^%w_][^=;(]*%$" .. n) then
      return true
    end
  end
  return false
end

--- Find where `ctx.name` is declared in the revision and open it (a list when there are several).
local function revision_declaration(ctx)
  local name = ctx.name
  if not name or not name:match("^[%a_][%w_]*$") then
    return vim.notify("No name under the cursor", vim.log.levels.WARN)
  end
  -- the name as a fixed word (a regular expression of every declaration form is 25x slower)
  local args = { "grep", "-n", "-I", "-F", "-w", "-e", name }
  if ctx.rev == "STAGED" then
    args[#args + 1] = "--cached"
  else
    args[#args + 1] = ctx.rev
  end
  args[#args + 1] = "--"
  local short = ctx.rev == "STAGED" and "the index" or ctx.rev:sub(1, 8)
  vim.system(vim.list_extend({ "git", "-C", ctx.root }, args), { text = true }, function(result)
    vim.schedule(function()
      local matches, here, qualified = {}, {}, {}
      local prefix = ctx.rev == "STAGED" and "" or ctx.rev .. ":"
      for _, row in ipairs(vim.split(result.stdout or "", "\n", { trimempty = true })) do
        if prefix == "" or vim.startswith(row, prefix) then
          local path, lnum, text = row:sub(#prefix + 1):match("^(.-):(%d+):(.*)$")
          if path and M.declares(text, name) then
            local col = text:find("%f[%w_]" .. name .. "%f[^%w_]") or 1
            local match = { path = path, lnum = tonumber(lnum), col = col - 1, text = text }
            matches[#matches + 1] = match
            if path == ctx.rel then
              here[#here + 1] = match
            end
            if ctx.qualifier and vim.fn.fnamemodify(path, ":t:r") == ctx.qualifier then
              qualified[#qualified + 1] = match
            end
          end
        end
      end
      local pick = #here > 0 and here or #qualified > 0 and qualified or matches
      if #pick == 0 then
        return vim.notify(
          "No declaration of " .. name .. " in " .. short,
          vim.log.levels.WARN,
          { title = "Go to definition" }
        )
      end
      if #pick == 1 or pick == here then
        return open_declaration(ctx, pick[1])
      end
      vim.ui.select(pick, {
        prompt = name .. " (" .. short .. ")",
        format_item = function(match)
          return match.path .. ":" .. match.lnum .. "  " .. vim.trim(match.text)
        end,
      }, function(match)
        if match then
          open_declaration(ctx, match)
        end
      end)
    end)
  end)
end

--- The definitions the language servers of `buf` give for the cursor (quickfix items), `done(items)`.
--- Separate so tests can stand in for a server.
function M.lsp_definitions(buf, done)
  local method = "textDocument/definition"
  if #vim.lsp.get_clients({ bufnr = buf, method = method }) == 0 then
    return done({})
  end
  local win = api.nvim_get_current_win()
  vim.lsp.buf_request_all(buf, method, function(client)
    return vim.lsp.util.make_position_params(win, client.offset_encoding)
  end, function(results)
    local items, seen = {}, {}
    for id, response in pairs(results) do
      local client = vim.lsp.get_client_by_id(id)
      local result = response.result
      if client and not response.err and result then
        result = vim.islist(result) and result or { result }
        for _, item in ipairs(vim.lsp.util.locations_to_items(result, client.offset_encoding)) do
          local key = item.filename .. ":" .. item.lnum
          if not seen[key] then
            seen[key], items[#items + 1] = true, item
          end
        end
      end
    end
    done(items)
  end)
end

local function line_of(item)
  if item.text then
    return item.text
  end
  local buf = vim.fn.bufnr(item.filename)
  if buf ~= -1 and api.nvim_buf_is_loaded(buf) then
    return api.nvim_buf_get_lines(buf, item.lnum - 1, item.lnum, false)[1] or ""
  end
  return vim.fn.readfile(item.filename, "", item.lnum)[item.lnum] or ""
end

--- gd. `done` is the ordinary definition jump, for a file on disk.
function M.definition_source(done)
  local ctx = revision_context()
  if not ctx then
    M.leave_for_jump()
    return done()
  end
  local lines = api.nvim_buf_get_lines(ctx.buf, 0, -1, false)
  local working = ctx.work and disk_lines(ctx.work)
  local target = working and map_line(lines, working, ctx.cursor[1])
  if not target then
    return revision_declaration(ctx)
  end
  -- the line is on disk: the language server knows it there
  local work = vim.fn.bufadd(ctx.work)
  if ctx.diff then
    if not M.leave_for_jump() then
      return
    end
  else
    vim.cmd("normal! m'")
    vim.cmd.edit(vim.fn.fnameescape(ctx.work))
  end
  local destination = api.nvim_get_current_win()
  local function still_there()
    return api.nvim_get_current_win() == destination and api.nvim_get_current_buf() == work
  end
  vim.schedule(function()
    if not still_there() then
      return
    end
    api.nvim_win_set_cursor(destination, { target, ctx.cursor[2] })
    M.lsp_definitions(work, function(items)
      if not still_there() then
        return
      end
      local item
      for _, candidate in ipairs(items) do
        if line_of(candidate):find(ctx.name, 1, true) then
          item = candidate
          break
        end
      end
      if not item then
        return revision_declaration(ctx)
      end
      local name = vim.fs.normalize(api.nvim_buf_get_name(0))
      if vim.fs.normalize(item.filename) == name and item.lnum == target then
        -- on the declaration itself: its usages
        return require("core.usages").show()
      end
      vim.cmd("normal! m'")
      if vim.fs.normalize(item.filename) ~= name then
        vim.cmd.edit(vim.fn.fnameescape(item.filename))
      end
      pcall(api.nvim_win_set_cursor, 0, { item.lnum, item.col - 1 })
      vim.cmd("normal! zz")
    end)
  end)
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
