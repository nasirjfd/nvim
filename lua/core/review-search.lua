-- Cmd+Shift+J in a branch review (graph gr) or merge request review (gm): search the text of
-- the review's changed files as the reviewed branch has them, and open a match inside the review:
-- the file is selected in its file list and the diff's cursor goes to the matching line.
local M = {}
local api = vim.api

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "Review search" })
end

-- The review of this tab: a diff tab with a file list that compares two revisions (not the Git
-- pane, which shows the checkout).
function M.review(tab)
  local ok, life = pcall(require, "codediff.ui.lifecycle")
  if not ok then
    return nil
  end
  tab = tab or api.nvim_get_current_tabpage()
  local session = life.get_session(tab)
  local panel = life.get_panel_view(tab)
  local data = panel and panel.data
  if not session or not data or data.kind == "scm" or not data.status_result then
    return nil
  end
  local sources = data.source_revisions or {}
  local original = sources.original or session.original_revision
  local modified = sources.modified or session.modified_revision
  if type(modified) ~= "string" or not modified:match("^%x+$") then
    return nil
  end
  return {
    tab = tab,
    session = session,
    panel = panel,
    root = session.git_root,
    original = original,
    modified = modified,
  }
end

local function changed_files(review)
  local files = {}
  local result = review.panel.data.status_result
  for _, group in ipairs({ "unstaged", "staged" }) do
    for _, file in ipairs(result[group] or {}) do
      files[#files + 1] = vim.tbl_extend("force", file, { group = group })
    end
  end
  return files
end

-- One item per non-blank line of every changed file, as the branch has it (a deleted file as it
-- was before).
function M.items(review)
  local items = {}
  for _, file in ipairs(changed_files(review)) do
    local deleted = file.status == "D"
    local revision = deleted and review.original or review.modified
    local path = deleted and (file.old_path or file.path) or file.path
    local shown = vim
      .system({ "git", "-C", review.root, "show", revision .. ":" .. path }, { text = true })
      :wait()
    if shown.code == 0 and not shown.stdout:find("\0", 1, true) then
      local preview = { text = shown.stdout, ft = vim.filetype.match({ filename = path }) }
      for lnum, line in ipairs(vim.split(shown.stdout, "\n", { plain = true })) do
        if line:find("%S") then
          items[#items + 1] = {
            text = line,
            path = path,
            file_info = file,
            deleted = deleted,
            line = line,
            pos = { lnum, 0 },
            preview = preview,
          }
        end
      end
    end
  end
  return items
end

local function node_line(panel, path)
  if not panel.tree or not panel.bufnr or not api.nvim_buf_is_valid(panel.bufnr) then
    return nil
  end
  for line = 1, api.nvim_buf_line_count(panel.bufnr) do
    local node = panel.tree:get_node(line)
    local data = node and node.data
    if data and data.type == nil and data.path == path then
      return line, data
    end
  end
end

-- The diff window showing `path` on the given side, once the review has loaded it.
local function shown_window(review, path, deleted)
  local session = require("codediff.ui.lifecycle").get_session(review.tab)
  if not session then
    return nil
  end
  local win = deleted and session.original_win or session.modified_win
  if not win or not api.nvim_win_is_valid(win) then
    return nil
  end
  local name = api.nvim_buf_get_name(api.nvim_win_get_buf(win))
  local virtual_file = require("codediff.core.virtual_file")
  local _, _, file = virtual_file.parse_url(name)
  if file == path or name:sub(-#path - 1) == "/" .. path then
    return win
  end
end

--- Open a search result inside the review: select its file, then put the cursor on its line.
function M.open(review, item)
  local file = item.file_info
  local line, data = node_line(review.panel, file.path)
  if line and review.panel.winid and api.nvim_win_is_valid(review.panel.winid) then
    api.nvim_win_set_cursor(review.panel.winid, { line, 0 })
  end
  data = data
    or {
      path = file.path,
      old_path = file.old_path,
      status = file.status,
      git_root = review.root,
      group = file.group,
    }
  local lnum = item.pos[1]
  local function place()
    local win = api.nvim_tabpage_is_valid(review.tab)
      and shown_window(review, item.path, item.deleted)
    if win then
      local buf = api.nvim_win_get_buf(win)
      api.nvim_set_current_win(win)
      api.nvim_win_set_cursor(win, { math.min(lnum, api.nvim_buf_line_count(buf)), 0 })
      vim.cmd("normal! zz")
    end
  end
  if shown_window(review, item.path, item.deleted) then
    return place()
  end
  -- The diff's render puts the cursor on the first hunk: place it only once the review is ready.
  local done = false
  local id = api.nvim_create_autocmd("User", {
    pattern = "CodeDiffReady",
    callback = function(event)
      if done or not (event.data and event.data.tabpage == review.tab) then
        return done
      end
      if shown_window(review, item.path, item.deleted) then
        done = true
        vim.schedule(place)
        return true
      end
    end,
  })
  review.panel.on_file_select(data)
  vim.defer_fn(function()
    if not done then
      done = true
      pcall(api.nvim_del_autocmd, id)
      place()
    end
  end, 5000)
end

function M.search()
  local review = M.review()
  if not review then
    return notify("Open a branch review (gr) or merge request review (gm) first")
  end
  local items = M.items(review)
  if #items == 0 then
    return notify("No text in the review's changed files")
  end
  Snacks.picker.pick({
    title = "Search review files",
    items = items,
    matcher = { fuzzy = false, smartcase = true },
    preview = "preview",
    format = function(item)
      return {
        { item.path, "SnacksPickerFile" },
        { ":", "SnacksPickerDelim" },
        { tostring(item.pos[1]), "SnacksPickerRow" },
        { "  " },
        { vim.trim(item.line) },
      }
    end,
    confirm = function(picker, item)
      picker:close()
      if item then
        vim.schedule(function()
          M.open(review, item)
        end)
      end
    end,
  })
end

vim.keymap.set("n", "<D-S-j>", M.search, { desc = "Search the text of the review's files" })

return M
