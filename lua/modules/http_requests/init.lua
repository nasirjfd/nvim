-- The HTTP Requests pane (<leader>h): a sidebar like the Explorer that lists the requests of the
-- project's .http / .rest files, grouped by folder and file, plus its Kulala environment files.
--
--   Enter / click   open the file or request                (folders fold / unfold)
--   Ctrl+Enter / r  run the request (and go to it)
--   a               add a request to the file under the cursor (a folder asks for a new file name)
--   P               add the curl command in the clipboard as a request (a message when it is not valid)
--   R               list again                    q  close
--
-- It is a Snacks picker source (sidebar layout) so the tree, the window and the mouse come for free; the
-- parsing (parse.lua), the curl conversion (curl.lua) and the file edits (edit.lua) know nothing of it.
local parse = require("modules.http_requests.parse")
local curl = require("modules.http_requests.curl")
local edit = require("modules.http_requests.edit")
local files = require("core.http-files")
local kit = require("modules.pane_kit")
local hidden = require("modules.http_requests.hidden")
local pinned = require("modules.http_requests.pinned")

local M = {}

local SOURCE = "http_requests"
local api = vim.api
local uv = vim.uv

local last_file -- the .http file last gone to from the pane
local collapsed = {} -- item key -> true while folded
local parsed = {} -- abs path -> { stamp, requests }
local previewing_request = false
local moving_from_pane = false
local opening = {} -- tab -> true while its initial file scan is pending

local function cwd()
  return uv.cwd() or vim.fn.getcwd()
end

-- ── highlights ──────────────────────────────────────────────────────────────────────────────────
local hidden_highlights = {}
local function set_highlights()
  hidden_highlights = {}
  local function hl(name, opts)
    opts.default = true
    api.nvim_set_hl(0, name, opts)
  end
  -- the method is only a coloured word (no badge): muted tones that do not shout next to the names
  for method, fg in pairs({
    GET = "#7fa585", POST = "#b59a72", PUT = "#7d9bbf", PATCH = "#9d8bb5", DELETE = "#b07a80",
    HEAD = "#8a949c", OPTIONS = "#8a949c",
  }) do
    hl("HttpPane" .. method, { fg = fg })
  end
  hl("HttpPaneOther", { fg = "#8a949c" })
  hl("HttpPaneIconNew", { fg = "#7fa585" })
  hl("HttpPaneIconCurl", { fg = "#7d9bbf" })
  hl("HttpPaneIconHidden", { fg = "#b59a72" })
  hl("HttpPaneIconHiddenOn", { fg = "#e0c08a", bold = true })
  hl("HttpPaneHiddenDir", { link = "Comment" })
  hl("HttpPaneDim", { link = "Comment" })
  hl("HttpPanePin", { fg = "#e0c08a" })
  hl("HttpPaneCount", { link = "NonText" })
  hl("HttpRequestSelectedName", { link = "IncSearch" })
end
set_highlights()
api.nvim_create_autocmd("ColorScheme", { callback = set_highlights })

-- Hidden rows retain their semantic colors; fade them only 18% toward the pane background.
local function hidden_highlight(group)
  group = group or "Normal"
  if hidden_highlights[group] then
    return hidden_highlights[group]
  end
  local normal = api.nvim_get_hl(0, { name = "Normal", link = false })
  local pane = api.nvim_get_hl(0, { name = "SnacksPickerList", link = false })
  local opts = api.nvim_get_hl(0, { name = group, link = false })
  local fg, bg = opts.fg or normal.fg or 0xc0c0c0, pane.bg or normal.bg or 0x202020
  local color = 0
  for _, shift in ipairs({ 16, 8, 0 }) do
    local a = math.floor(fg / 2 ^ shift) % 256
    local b = math.floor(bg / 2 ^ shift) % 256
    color = color + math.floor(a * 0.82 + b * 0.18 + 0.5) * 2 ^ shift
  end
  opts.fg = color
  local name = "HttpPaneHidden_" .. group:gsub("[^%w_]", "_")
  api.nvim_set_hl(0, name, opts)
  hidden_highlights[group] = name
  return name
end

-- ── the data ────────────────────────────────────────────────────────────────────────────────────
-- the requests of a file: from its buffer when it is loaded (unsaved edits count), else from disk
local function requests_of(path, loaded)
  local buf = loaded[path]
  local stamp, lines
  if buf then
    stamp = "b" .. api.nvim_buf_get_changedtick(buf)
  else
    local stat = uv.fs_stat(path)
    stamp = stat and (stat.mtime.sec .. "." .. stat.mtime.nsec .. ":" .. stat.size) or "none"
  end
  local entry = parsed[path]
  if entry and entry.stamp == stamp then
    return entry.requests
  end
  if buf then
    lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  elseif stamp ~= "none" then
    lines = vim.fn.readfile(path)
  else
    lines = {}
  end
  local requests = parse.parse(lines)
  parsed[path] = { stamp = stamp, requests = requests }
  return requests
end

local function loaded_buffers()
  local loaded = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) then
      local name = api.nvim_buf_get_name(buf)
      if name:find("%.http$") or name:find("%.rest$") then
        loaded[vim.fs.normalize(name)] = buf
      end
    end
  end
  return loaded
end

local function sorted_keys(t)
  local keys = vim.tbl_keys(t)
  table.sort(keys)
  return keys
end

-- The rows: two buttons, then folders -> files -> requests (folders that hold nothing but one folder are
-- shown as one row "a/b/c", like the Explorer of VS Code).
local function rows(opts)
  local searching = opts and opts.http_search_expanded
  local dir = cwd()
  local list = files.cached(dir) or {}
  local environment_files = files.cached_envs(dir) or {}
  local loaded = loaded_buffers()
  -- the toolbar: new request, request from the clipboard curl, the hidden items (their number)
  local toolbar = { text = "Toolbar", kind = "button", toolbar = true, hidden_count = 0, showing = hidden.showing(), key = "h:toolbar" }
  local items = { toolbar }
  local hidden_set = hidden.set(dir)
  local hidden_files = hidden.set(dir, "files")
  local hidden_requests = hidden.set(dir, "requests")
  local hidden_envs = hidden.set(dir, "envs")
  toolbar.hidden_count = vim.tbl_count(hidden_set)
    + vim.tbl_count(hidden_files)
    + vim.tbl_count(hidden_requests)
    + vim.tbl_count(hidden_envs)

  local function request_hidden(rel, req)
    return hidden_requests[hidden.request_key(rel, req)] == true
  end

  local function file_hidden(rel)
    if hidden_files[rel] then
      return true
    end
    local parent = vim.fs.dirname(rel)
    while parent and parent ~= "." and parent ~= "" do
      if hidden_set[parent] then
        return true
      end
      local next_parent = vim.fs.dirname(parent)
      if next_parent == parent then
        break
      end
      parent = next_parent
    end
    return false
  end

  local pins = pinned.list(dir)
  local visible_envs = {}
  for _, rel in ipairs(environment_files) do
    local is_hidden = hidden_envs[rel] == true
    if not is_hidden or toolbar.showing then
      visible_envs[#visible_envs + 1] = { rel = rel, hidden = is_hidden }
    end
  end
  if #visible_envs > 0 then
    local environment_header = {
      text = "Environments",
      kind = "section",
      key = "env:header",
      count = #visible_envs,
      environment = true,
      open = searching or not collapsed["env:header"],
    }
    items[#items + 1] = environment_header
    if environment_header.open then
      for index, env in ipairs(visible_envs) do
        items[#items + 1] = {
          text = env.rel,
          kind = "env",
          key = "e:" .. env.rel,
          file = dir .. "/" .. env.rel,
          parent = environment_header,
          last = index == #visible_envs,
          rel = env.rel,
          hidden = env.hidden,
          dim = env.hidden,
        }
      end
    end
  end
  local pin_header
  if #pins > 0 then
    pin_header = { text = "Pinned", kind = "section", key = "pin:header", last = false, open = true }
    items[#items + 1] = pin_header
  end

  local root = { dirs = {}, files = {}, path = "" }
  for _, rel in ipairs(list) do
    local parts = vim.split(rel, "/", { plain = true })
    local node = root
    for i = 1, #parts - 1 do
      local name = parts[i]
      node.dirs[name] = node.dirs[name] or { dirs = {}, files = {}, path = (node.path ~= "" and node.path .. "/" or "") .. name }
      node = node.dirs[name]
    end
    node.files[#node.files + 1] = { name = parts[#parts], rel = rel }
  end

  local function emit(node, parent, dim)
    local entries = {}
    for _, name in ipairs(sorted_keys(node.dirs)) do
      local child, label = node.dirs[name], name
      while next(child.files) == nil and vim.tbl_count(child.dirs) == 1 do
        local only = next(child.dirs)
        label = label .. "/" .. only
        child = child.dirs[only]
      end
      entries[#entries + 1] = { kind = "dir", node = child, label = label }
    end
    table.sort(node.files, function(a, b)
      return a.name < b.name
    end)
    for _, file in ipairs(node.files) do
      entries[#entries + 1] = { kind = "file", file = file }
    end
    -- Keep hidden-marked folders below normal siblings even while "show hidden" reveals them.
    -- Preserve the existing directory/file and alphabetical ordering within each group.
    for index, entry in ipairs(entries) do
      entry.order = index
      entry.hidden = entry.kind == "dir" and hidden_set[entry.node.path] == true
        or entry.kind == "file" and hidden_files[entry.file.rel] == true
    end
    table.sort(entries, function(a, b)
      if a.hidden ~= b.hidden then
        return not a.hidden
      end
      return a.order < b.order
    end)
    entries = vim.tbl_filter(function(entry)
      return not entry.hidden or toolbar.showing
    end, entries)
    for i, entry in ipairs(entries) do
      local last = i == #entries
      if entry.kind == "dir" then
        local key = "d:" .. entry.node.path
        local is_hidden = hidden_set[entry.node.path] == true
        if not is_hidden or toolbar.showing then
          local item = {
            text = entry.label, kind = "dir", key = key, parent = parent, last = last,
            open = searching or not collapsed[key], dirpath = dir .. "/" .. entry.node.path,
            relpath = entry.node.path, hidden = is_hidden, dim = dim or is_hidden,
          }
          items[#items + 1] = item
          if item.open then
            emit(entry.node, item, item.dim)
          end
        end
      else
        local abs = dir .. "/" .. entry.file.rel
        local requests = requests_of(abs, loaded) -- a pinned request stays here too (and is marked)
        local visible = {}
        for index, req in ipairs(requests) do
          local is_hidden = request_hidden(entry.file.rel, req)
          if not is_hidden or toolbar.showing then
            visible[#visible + 1] = { req = req, hidden = is_hidden, order = index }
          end
        end
        -- A hidden request keeps its place in the file (only grayed out when shown); hidden folders
        -- and files are the ones that sort to the bottom.
        local key = "f:" .. entry.file.rel
        local item = {
          text = entry.file.name, kind = "file", key = key, parent = parent, last = last, file = abs,
          open = searching or not collapsed[key], count = #visible, dim = dim or entry.hidden,
          rel = entry.file.rel, hidden = entry.hidden, pinned_file = pinned.is_file_pinned(dir, entry.file.rel),
        }
        items[#items + 1] = item
        if item.open then
          for j, request in ipairs(visible) do
            local req = request.req
            items[#items + 1] = {
              text = req.name .. " " .. req.method .. " " .. req.url, kind = "request", file = abs, req = req,
              parent = item, last = j == #visible, key = "r:" .. entry.file.rel .. ":" .. req.line,
              rel = entry.file.rel, dim = item.dim or request.hidden, hidden = request.hidden,
              pinned = pinned.is_pinned(dir, entry.file.rel, req),
            }
          end
        end
      end
    end
  end
  -- Pinned files and requests, resolved against the current contents of each file.
  if pin_header then
    local pin_groups, file_pins = {}, {}
    for _, pin in ipairs(pins) do
      if pin.kind == "file" then
        file_pins[pin.file] = true
      end
    end
    local request_count = 0
    for _, pin in ipairs(pins) do
      local abs = dir .. "/" .. pin.file
      if pin.kind == "file" then
        local is_hidden = file_hidden(pin.file)
        if (not is_hidden or toolbar.showing) and (loaded[abs] or uv.fs_stat(abs)) then
          local visible = {}
          for _, req in ipairs(requests_of(abs, loaded)) do
            if not request_hidden(pin.file, req) then
              visible[#visible + 1] = req
            end
          end
          local item = {
            text = vim.fs.basename(pin.file),
            kind = "file",
            file = abs,
            rel = pin.file,
            parent = pin_header,
            key = "pf:" .. pin.file,
            open = searching or not collapsed["pf:" .. pin.file],
            count = #visible,
            in_pins = true,
            pinned_file = true,
            dim = is_hidden,
            hidden = is_hidden,
          }
          local group = { item = item, children = {}, dim = is_hidden, order = #pin_groups + 1 }
          for _, req in ipairs(visible) do
            group.children[#group.children + 1] = {
              text = req.name .. " " .. req.method .. " " .. req.url,
              kind = "request",
              file = abs,
              req = req,
              parent = item,
              key = "pf:" .. pin.file .. ":" .. req.line,
              rel = pin.file,
              in_pins = true,
              pin_file_child = true,
              dim = is_hidden,
              pinned = pinned.is_pinned(dir, pin.file, req),
            }
            request_count = request_count + 1
          end
          pin_groups[#pin_groups + 1] = group
        end
      elseif not file_pins[pin.file] then
        for _, req in ipairs(requests_of(abs, loaded)) do
          if req.method == pin.method and req.url == pin.url and req.name == pin.name then
            local is_hidden = file_hidden(pin.file) or request_hidden(pin.file, req)
            if not is_hidden or toolbar.showing then
              pin_groups[#pin_groups + 1] = {
                item = {
                  text = req.name .. " " .. req.method .. " " .. req.url,
                  kind = "request",
                  file = abs,
                  req = req,
                  parent = pin_header,
                  key = "p:" .. pin.file .. ":" .. req.line,
                  rel = pin.file,
                  in_pins = true,
                  dim = is_hidden,
                  hidden = request_hidden(pin.file, req),
                },
                children = {},
                dim = is_hidden,
                order = #pin_groups + 1,
              }
              request_count = request_count + 1
            end
            break
          end
        end
      end
    end
    table.sort(pin_groups, function(a, b)
      if a.dim ~= b.dim then
        return not a.dim
      end
      return a.order < b.order
    end)
    pin_header.count = request_count
    if pin_header.open then
      for index, group in ipairs(pin_groups) do
        group.item.last = index == #pin_groups
        items[#items + 1] = group.item
        if group.item.open then
          for child_index, child in ipairs(group.children) do
            child.last = child_index == #group.children
            items[#items + 1] = child
          end
        end
      end
    end
  end
  emit(root, nil)
  return items
end

-- ── how a row looks ─────────────────────────────────────────────────────────────────────────────
local pad = kit.pad

-- The toolbar row is only icons: new request, request from the clipboard curl, the hidden folders (and how many).
-- The same table draws the row and tells what a click at a column hit.
function M.toolbar_parts(item)
  local count = item.hidden_count or 0
  local parts = {
    { text = "  ", hl = "HttpPaneCount" },
    { text = "󰐕 ", hl = "HttpPaneIconNew", zone = "new" },
    { text = "  ", hl = "HttpPaneCount" },
    { text = "󰅍 ", hl = "HttpPaneIconCurl", zone = "curl" },
    { text = "  ", hl = "HttpPaneCount" },
    { text = (item.showing and "󰈈 " or "󰈉 ") .. count, hl = item.showing and "HttpPaneIconHiddenOn" or "HttpPaneIconHidden", zone = "hidden" },
  }
  local col = 1
  for _, part in ipairs(parts) do
    part.from, part.to = col, col + vim.fn.strdisplaywidth(part.text) - 1
    col = part.to + 1
  end
  return parts
end

local function toolbar_zone(item, col)
  for _, part in ipairs(M.toolbar_parts(item)) do
    if part.zone and col >= part.from and col <= part.to then
      return part.zone
    end
  end
end

local function format(item, picker)
  local ret = {}
  if item.kind == "button" then
    for _, part in ipairs(M.toolbar_parts(item)) do
      ret[#ret + 1] = { part.text, part.hl }
    end
    return ret
  end
  if item.kind == "section" then
    if item.environment then
      return {
        { item.open and " 󰅀 " or " 󰅂 ", "SnacksPickerDirectory" },
        { item.text, "SnacksPickerDirectory" },
        { "  " .. (item.count or 0), "HttpPaneCount" },
      }
    else
      return {
        { " 󰐃 ", "HttpPanePin" },
        { item.text, "SnacksPickerDirectory" },
        { "  " .. (item.count or 0), "HttpPaneCount" },
      }
    end
  end
  vim.list_extend(ret, Snacks.picker.format.tree(item, picker))
  local icons = picker.opts.icons.files
  if item.kind == "dir" then
    ret[#ret + 1] = { (item.open and icons.dir_open or icons.dir) .. " ", item.dim and hidden_highlight("SnacksPickerDirectory") or "SnacksPickerDirectory" }
    -- a long chain of folders ("a/b/c/d") keeps its end, where the folder that matters is
    local label, room = item.text, 36
    local depth = 0
    local node = item.parent
    while node do
      depth, node = depth + 1, node.parent
    end
    room = room - 2 * depth
    if vim.fn.strchars(label) > room then
      label = "…" .. vim.fn.strcharpart(label, vim.fn.strchars(label) - room + 1)
    end
    ret[#ret + 1] = { label, item.dim and hidden_highlight("SnacksPickerDirectory") or "SnacksPickerDirectory" }
    if item.hidden then
      ret[#ret + 1] = { "  󰈉", "HttpPaneIconHidden" }
    end
  elseif item.kind == "file" then
    local icon, hl = Snacks.util.icon(item.text, "file")
    ret[#ret + 1] = { (icon or "") .. " ", item.dim and hidden_highlight(hl) or hl }
    ret[#ret + 1] = { item.text, item.dim and hidden_highlight("SnacksPickerFile") or "SnacksPickerFile" }
    ret[#ret + 1] = { "  " .. item.count, "HttpPaneCount" }
    if item.pinned_file then
      ret[#ret + 1] = { " 󰐃", "HttpPanePin" }
    end
  elseif item.kind == "env" then
    local icon, hl = Snacks.util.icon(item.text, "file")
    ret[#ret + 1] = { (icon or "") .. " ", item.dim and hidden_highlight(hl) or hl }
    ret[#ret + 1] = { item.text, item.dim and hidden_highlight("SnacksPickerFile") or "SnacksPickerFile" }
    if item.hidden then
      ret[#ret + 1] = { "  󰈉", "HttpPaneIconHidden" }
    end
  else
    local method = item.req.method
    local group = "HttpPane" .. (vim.fn.hlexists("HttpPane" .. method) == 1 and method or "Other")
    group = item.dim and hidden_highlight(group) or group
    ret[#ret + 1] = { " " .. method .. " ", group }
    -- only the name; a request without one is known by its URL
    ret[#ret + 1] = { item.req.name == method .. " " .. item.req.url and item.req.url or item.req.name, item.dim and hidden_highlight("Normal") or nil }
    if item.in_pins and not item.pin_file_child then
      ret[#ret + 1] = { "  " .. vim.fn.fnamemodify(item.rel, ":t"), "HttpPaneCount" }
    elseif item.pinned then
      ret[#ret + 1] = { " 󰐃", "HttpPanePin" }
    end
  end
  return ret
end

-- ── actions ─────────────────────────────────────────────────────────────────────────────────────
local refresh = kit.refresh

local function refresh_all(keep)
  for _, picker in ipairs(M.panes()) do
    refresh(picker, keep)
  end
end

-- go to `line` of `file` in the editing window (never over a diff)
local function goto_line(picker, file, line)
  last_file = vim.fs.normalize(file)
  moving_from_pane = true
  local ok = kit.goto_line(picker, file, line)
  if ok then
    require("core.http-highlight").ensure(api.nvim_get_current_buf())
  end
  moving_from_pane = false
  return ok
end

-- Reveal a request in the editing window without taking focus from the pane.
local function preview_line(picker, item)
  previewing_request = true
  local ok, err = pcall(require("modules.http_requests.preview").show, picker, item)
  previewing_request = false
  if not ok then
    error(err)
  end
end

-- Run the request under the cursor the same way <CR> in an .http file does (with its progress spinner).
local function run_here()
  local map = vim.fn.maparg("<CR>", "n", false, true)
  if map.callback then
    map.callback()
  else
    vim.notify("This buffer has no request runner (is it an .http file?)", vim.log.levels.WARN, { title = "HTTP Requests" })
  end
end

local function toggle(picker, item)
  if item.open then
    collapsed[item.key] = true
  else
    collapsed[item.key] = nil
  end
  refresh(picker, item.key)
end

local move_to = kit.move_to

-- l: open a closed folder/file; on an open one go to its first row
local function open_node(picker, item)
  if not item or (item.kind ~= "dir" and item.kind ~= "file" and not item.environment) then
    return
  end
  if not item.open then
    collapsed[item.key] = nil
    refresh(picker, item.key)
  else
    local items = picker:items()
    for index, candidate in ipairs(items) do
      if candidate.key == item.key and items[index + 1] and items[index + 1].parent == item then
        picker.list:move(index + 1, true)
        return
      end
    end
  end
end

-- h: close an open folder/file; on anything else go to the folder/file it is in
local function close_node(picker, item)
  if not item then
    return
  end
  if (item.kind == "dir" or item.kind == "file" or item.environment) and item.open then
    collapsed[item.key] = true
    refresh(picker, item.key)
  elseif item.parent and item.parent.key then
    move_to(picker, item.parent.key)
  end
end

local function is_http(name)
  return name:find("%.http$") ~= nil or name:find("%.rest$") ~= nil
end

-- The file new requests go to: the file under the cursor (a request counts as its file). For a button it is
-- the .http file shown in the editing window, else the last one gone to from the pane. For a folder (or
-- when there is no such file) a new file is asked for.
local function with_target(picker, item, fn, from_curl)
  if item and (item.kind == "request" or item.kind == "file") then
    return fn(item.file)
  end
  if not item or item.kind == "button" then
    local win = picker.main
    local shown = win
        and api.nvim_win_is_valid(win)
        and vim.fs.normalize(api.nvim_buf_get_name(api.nvim_win_get_buf(win)))
      or ""
    if shown ~= "" and is_http(shown) then
      return fn(shown)
    end
    if last_file and uv.fs_stat(last_file) then
      return fn(last_file)
    end
  end
  local base = item and item.kind == "dir" and item.dirpath or cwd()
  local shown = base == cwd() and "." or vim.fn.fnamemodify(base, ":~:.")
  local prompt = from_curl and "New .http file from copied cURL in " or "New .http file in "
  require("modules.http_requests.filename").input(
    prompt .. (shown == "" and "." or shown) .. "/ : ",
    function(name)
      fn(base .. "/" .. name)
    end
  )
end

local function add_request(picker, item)
  with_target(picker, item, function(file)
    local _, line = edit.append(file, edit.NEW_REQUEST)
    refresh_all()
    if goto_line(picker, file, line) then
      vim.cmd("startinsert!")
    end
  end)
end

--- The text of the system clipboard (a seam: the tests replace it, they must never read the real one).
function M.clipboard()
  return vim.fn.getreg("+")
end

local function add_from_curl(picker, item)
  local lines, err = curl.to_lines(M.clipboard())
  if not lines then
    vim.notify(err, vim.log.levels.WARN, { title = "HTTP Requests" })
    return
  end
  with_target(picker, item, function(file)
    local _, line = edit.append(file, lines)
    refresh_all()
    goto_line(picker, file, line)
  end, true)
end

local function request_at_cursor()
  local file = vim.fs.normalize(api.nvim_buf_get_name(0))
  local root = vim.fs.normalize(cwd())
  local rel = vim.fs.relpath(root, file)
  if not rel or rel == ".." or rel:sub(1, 3) == "../" or not is_http(file) then
    return
  end
  local line = api.nvim_win_get_cursor(0)[1]
  for _, req in ipairs(parse.parse(api.nvim_buf_get_lines(0, 0, -1, false))) do
    if line >= req.start_line and line <= req.end_line then
      return root, rel, req
    end
  end
end

-- Pin the request containing the cursor in the current .http / .rest buffer.
function M.pin_at_cursor()
  local root, rel, req = request_at_cursor()
  if not root then
    vim.notify("The current .http file is outside the project", vim.log.levels.WARN, { title = "HTTP Requests" })
    return
  end
  if req then
    pinned.toggle(root, rel, req)
    refresh_all()
  else
    vim.notify("No request under the cursor", vim.log.levels.WARN, { title = "HTTP Requests" })
  end
end

local preview_current
local actions = {
  http_noop = function() end,
  http_down = function(picker)
    picker.list:move(vim.v.count1)
    preview_current(picker)
  end,
  http_up = function(picker)
    picker.list:move(-vim.v.count1)
    preview_current(picker)
  end,
  -- Enter, double click, single click on a row
  http_confirm = function(picker, item)
    item = item or picker:current()
    if not item then
      return
    end
    if item.kind == "button" or (item.kind == "section" and not item.environment) then
      return -- the toolbar acts on clicks (http_click) and on its keys
    elseif item.environment then
      toggle(picker, item)
    elseif item.kind == "request" then
      goto_line(picker, item.file, item.req.line)
    elseif item.kind == "file" or item.kind == "env" then
      goto_line(picker, item.file, 1)
    else
      toggle(picker, item)
    end
  end,
  http_run = function(picker, item)
    item = item or picker:current()
    -- The request runs from its own line (its file's <CR>), then the cursor goes back to the pane, on
    -- the same row
    local list_win = picker.list and picker.list.win and picker.list.win.win
    if item and item.kind == "request" and goto_line(picker, item.file, item.req.line) then
      run_here()
      if list_win and vim.api.nvim_win_is_valid(list_win) then
        vim.api.nvim_set_current_win(list_win)
      end
    end
  end,
  http_new = function(picker, item)
    add_request(picker, item or picker:current())
  end,
  http_curl = function(picker, item)
    add_from_curl(picker, item or picker:current())
  end,
  http_open = function(picker, item)
    open_node(picker, item or picker:current())
  end,
  http_close = function(picker, item)
    close_node(picker, item or picker:current())
  end,
  http_refresh = function(picker)
    files.scan(cwd(), function()
      refresh(picker)
    end)
  end,
  http_press = kit.press,
  http_click = function(picker)
    local mouse = vim.fn.getmousepos()
    local list_win = picker.list and picker.list.win and picker.list.win.win
    if mouse.winid ~= list_win then
      return
    end
    vim.schedule(function()
      if picker.closed then
        return
      end
      local item = picker:current()
      if item and item.kind == "button" then
        local zone = toolbar_zone(item, mouse.wincol)
        if zone == "new" then
          picker:action("http_new")
        elseif zone == "curl" then
          picker:action("http_curl")
        elseif zone == "hidden" then
          picker:action("http_show_hidden")
        end
        return
      end
      picker:action("http_confirm")
    end)
  end,
  -- Hide/unhide the folder, file or request under the cursor; kept between sessions.
  http_hide = function(picker, item)
    item = item or picker:current()
    if item and item.kind == "dir" and item.relpath then
      hidden.toggle(cwd(), item.relpath)
    elseif item and item.kind == "file" and item.rel then
      -- Unhiding a file brings back everything in it, its hidden requests too.
      if not hidden.toggle(cwd(), item.rel, "files") then
        hidden.unhide_requests_of(cwd(), item.rel)
      end
    elseif item and item.kind == "request" and item.rel then
      local key = hidden.request_key(item.rel, item.req)
      if hidden.set(cwd(), "files")[item.rel] then
        -- A request of a hidden file: show just this one. The file comes back, and every other
        -- request in it stays hidden.
        local buf = vim.fn.bufnr(item.file)
        local lines = buf ~= -1 and api.nvim_buf_is_loaded(buf) and api.nvim_buf_get_lines(buf, 0, -1, false)
          or vim.fn.readfile(item.file)
        for _, req in ipairs(require("modules.http_requests.parse").parse(lines)) do
          hidden.set_hidden(cwd(), hidden.request_key(item.rel, req), "requests", true)
        end
        hidden.set_hidden(cwd(), key, "requests", false)
        hidden.set_hidden(cwd(), item.rel, "files", false)
      else
        hidden.toggle(cwd(), key, "requests")
      end
    elseif item and item.kind == "env" and item.rel then
      hidden.toggle(cwd(), item.rel, "envs")
    else
      return
    end
    refresh_all(false)
  end,
  -- Pin or unpin the file or request under the cursor.
  http_pin = function(picker, item)
    item = item or picker:current()
    if item and item.kind == "file" and item.rel then
      pinned.toggle_file(cwd(), item.rel)
      refresh(picker)
      return
    end
    -- A filtered folder row activates its own first matching request,
    -- never the first request in a different file at the top of the results.
    if
      picker.input
      and picker.input.filter
      and (picker.input.filter.pattern ~= "" or picker.input.filter.search ~= "")
      and (not item or item.kind ~= "request")
    then
      local ancestor = item
      for index = 1, picker.list:count() do
        local candidate = picker.list:get(index)
        local parent = candidate and candidate.parent
        while parent and ancestor and parent.key ~= ancestor.key do
          parent = parent.parent
        end
        if candidate and candidate.kind == "request" and parent and ancestor then
          item = candidate
          break
        end
      end
    end
    if item and item.kind == "request" and item.rel then
      pinned.toggle(cwd(), item.rel, item.req)
      refresh(picker)
    end
  end,
  -- a small window with the keys of the pane
  http_help = function()
    local lines = {
      " HTTP pane keys",
      "",
      " Enter / click   open file / request",
      " r  Ctrl+Enter   run request",
      " a               new request",
      " P               request from clipboard curl",
      " p               pin / unpin file or request",
      " x               hide / unhide item",
      " H               show hidden folders",
      " l / h           open / close",
      " R               refresh",
      " q               close",
      " ?               this help",
    }
    Snacks.win({
      text = lines,
      width = 40,
      height = #lines,
      border = "rounded",
      backdrop = false,
      wo = { wrap = false },
      bo = { filetype = "pane_shortcuts_help", modifiable = false },
      keys = { q = "close", ["<Esc>"] = "close", ["?"] = "close" },
    })
  end,
  -- show the hidden folders (dimmed) or not
  http_show_hidden = function(picker)
    hidden.toggle_show()
    refresh(picker, "h:toolbar")
  end,
  -- / shows search; Esc focuses its filtered results for immediate j/k preview.
  http_show_search = function(picker)
    local again = picker.opts.http_search_expanded and picker.input and picker.input.win:valid()
    picker.opts.http_search_expanded = true
    if again then
      -- A search is already there (Esc only moved to its results): go back into it with its text
      -- selected, so typing replaces it and an arrow key or Backspace edits it instead.
      picker:focus("input")
      vim.schedule(function()
        if not picker.closed and picker.input and picker.input.win:valid() then
          local buf = picker.input.win.buf
          -- Left/Home and Right/End leave the selection and edit the old text from its start / end
          for _, key in ipairs({ "<Left>", "<Home>" }) do
            vim.keymap.set("s", key, "<Esc>I", { buffer = buf, silent = true, desc = "Edit search from its start" })
          end
          for _, key in ipairs({ "<Right>", "<End>" }) do
            vim.keymap.set("s", key, "<Esc>A", { buffer = buf, silent = true, desc = "Edit search from its end" })
          end
          vim.keymap.set("s", "<Esc>", function()
            vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "n", false)
            vim.schedule(function()
              if not picker.closed then
                picker:action("http_stop_search_insert")
              end
            end)
          end, { buffer = buf, silent = true, desc = "Back to the results" })
          vim.cmd("stopinsert")
          vim.api.nvim_feedkeys(vim.keycode("0vg_<C-g>"), "n", false)
        end
      end)
      return
    end
    picker:find()
    picker:toggle("input", { enable = true, focus = true })
    vim.schedule(function()
      if not picker.closed then
        vim.keymap.set("n", "p", function()
          picker:action("http_pin")
        end, { buffer = picker.input.win.buf, silent = true, desc = "Pin filtered HTTP file or request" })
      end
    end)
  end,
  http_stop_search_insert = function(picker)
    vim.cmd("stopinsert")
    picker:focus("list")
    preview_current(picker)
  end,
  http_list_escape = function(picker)
    if require("core.modal-backdrop").close_shortcuts_help() then
      return
    elseif picker.opts.http_search_expanded then
      picker:action("http_clear_search")
    end
  end,
  -- A second Esc, now in normal mode, clears the search and restores the full list.
  http_clear_search = function(picker)
    picker.opts.http_search_expanded = nil
    picker.input:set("", "")
    picker:find()
    picker:toggle("input", { enable = false })
    picker:focus("list")
  end,
}

-- ── the pane ────────────────────────────────────────────────────────────────────────────────────
local TITLE = "HTTP Requests"
kit.register(SOURCE, TITLE)

local function set_title(picker)
  kit.set_title(picker, TITLE)
end

--- The open panes of a tab (the current one by default).
function M.panes(tab)
  return kit.panes(SOURCE, tab)
end

-- Moving through request rows previews the request in the editing window, but leaves focus in the pane.
preview_current = function(picker)
  local item = picker:current({ resolve = false })
  if not item or item.kind ~= "request" then
    require("modules.http_requests.preview").clear(picker)
    return
  end
  preview_line(picker, item)
end

local buffer_request = {}

local function select_request(picker, file, line)
  file = vim.fs.normalize(file)
  for index, item in ipairs(picker:items()) do
    if item.kind == "request" and vim.fs.normalize(item.file) == file and item.req.line == line then
      picker.list:move(index, true)
      return true
    end
  end
  return false
end

-- Keep an open HTTP pane on the request that contains the cursor in an .http / .rest file.
local function follow_editor_cursor()
  local buf = api.nvim_get_current_buf()
  local root, rel, req = request_at_cursor()
  if not root or not req then
    buffer_request[buf] = nil
    return
  end
  local key = rel .. ":" .. req.line
  if buffer_request[buf] == key then
    return
  end
  buffer_request[buf] = key
  for _, picker in ipairs(M.panes()) do
    local row_key = "r:" .. key
    local found = select_request(picker, root .. "/" .. rel, req.line)
    if not found then
      -- Reveal a request whose folders or file are folded, then select it once Snacks has rebuilt the tree.
      collapsed["f:" .. rel] = nil
      local path = ""
      for _, part in ipairs(vim.split(vim.fs.dirname(rel), "/", { plain = true })) do
        if part ~= "." and part ~= "" then
          path = path == "" and part or path .. "/" .. part
          collapsed["d:" .. path] = nil
        end
      end
      refresh(picker, row_key)
    end
  end
end

local function open()
  -- nothing else may be a sidebar while this one is created (see core/sidebars.lua)
  require("core.sidebars").make_room_for_http()
  local picker
  picker = Snacks.picker.pick({
    source = SOURCE,
    title = "", -- the title is the winbar (set_title); the search box must not repeat it
    finder = rows,
    format = format,
    tree = true,
    show_empty = true,
    focus = "list",
    auto_close = false,
    jump = { close = false },
    layout = { preset = "sidebar", preview = false, hidden = { "input" } },
    matcher = {
      sort_empty = false,
      fuzzy = false,
      -- Keep search context, but do not let Snacks' ancestor handling reset
      -- the normal tree cursor to the toolbar after every fold/refresh.
      on_match = function(matcher)
        matcher.opts.keep_parents = not matcher:empty()
      end,
      on_done = function(matcher)
        if picker then
          require("modules.http_requests.search").done(matcher, picker)
        end
      end,
    },
    sort = { fields = { "idx" } },
    confirm = "http_confirm",
    actions = actions,
    on_show = function(picker)
      set_title(picker)
      -- Snacks owns its list cursor, so subscribe through its window helper after its own cursor
      -- handler has been registered. A global CursorMoved autocmd runs too early to see the new row.
      picker.list.win:on("CursorMoved", function()
        if not picker.closed then
          preview_current(picker)
        end
      end, { buf = true })
    end,
    on_close = function(picker)
      require("modules.http_requests.preview").clear(picker)
    end,
    win = {
      list = {
        keys = vim.tbl_extend("error", kit.mouse_keys("http_press", "http_click"), {
          ["<CR>"] = "http_confirm",
          ["j"] = "http_down",
          ["k"] = "http_up",
          ["<Down>"] = "http_down",
          ["<Up>"] = "http_up",
          ["l"] = "http_open",
          ["h"] = "http_close",
          ["<C-CR>"] = "http_run",
          ["r"] = "http_run",
          ["a"] = "http_new",
          ["x"] = "http_hide",
          ["p"] = "http_pin",
          ["H"] = "http_show_hidden",
          ["P"] = "http_curl",
          ["R"] = "http_refresh",
          ["?"] = "http_help",
          ["/"] = "http_show_search",
          ["q"] = "close",
          ["<Esc>"] = "http_list_escape",
        }),
      },
      input = {
        keys = {
          ["<Esc>"] = { "http_stop_search_insert", mode = { "i", "n" } },
          ["p"] = { "http_pin", mode = { "n" } },
        },
      },
     },
  })
  return picker
end

--- <leader>h: show the pane and put the cursor in it; it never closes it (Cmd+B and q do).
local function focus_pane()
  -- The request list and its live editor must share a normal tab. Keeping the
  -- list in a Git tab made previews invisible in another tab, and Enter then
  -- exposed that tab's Explorer instead of the adjacent request editor.
  local editor = require("core.leave-codediff").editor_window(api.nvim_get_current_win())
  if editor then
    api.nvim_set_current_win(editor)
  end
  local tab = api.nvim_get_current_tabpage()
  if opening[tab] then
    return
  end
  local generation = require("core.sidebars").request(tab)
  local panes = M.panes()
  if #panes > 0 then
    local buf = api.nvim_get_current_buf()
    panes[1]:focus("list")
    if is_http(api.nvim_buf_get_name(buf)) then
      buffer_request[buf] = nil
      follow_editor_cursor()
    end
    return
  end
  if vim.fn.executable("fd") == 0 then
    vim.notify("fd is not installed (brew install fd)", vim.log.levels.WARN)
    return
  end
  local dir = cwd()
  if files.cached(dir) then
    open()
    -- bring the list up to date; the pane follows when a file was added, moved or removed
    files.scan(dir, function(changed)
      if changed then
        refresh_all()
      end
    end)
  else
    opening[tab] = true
    files.scan(dir, function()
      opening[tab] = nil
      if
        api.nvim_tabpage_is_valid(tab)
        and api.nvim_get_current_tabpage() == tab
        and require("core.sidebars").generation(tab) == generation
      then
        if #M.panes(tab) == 0 then
          open()
        end
      end
    end) -- never listed: list it first (a few tens of ms)
  end
end

function M.toggle()
  require("core.sidebars").switch(focus_pane)
end

--- Esc in an .http / .rest file: back to the tab's open HTTP pane, on the request at the cursor (like
--- Esc in a Git diff goes back to the Git pane). Returns false when the tab has no HTTP pane.
function M.back_to_pane()
  local panes = M.panes()
  if #panes == 0 then
    return false
  end
  local buf = api.nvim_get_current_buf()
  panes[1]:focus("list")
  buffer_request[buf] = nil
  local win = api.nvim_get_current_win()
  -- follow_editor_cursor reads the file's cursor: run it from the file's window, keep the pane focused
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if api.nvim_win_get_buf(w) == buf then
      api.nvim_win_call(w, follow_editor_cursor)
      break
    end
  end
  if api.nvim_win_is_valid(win) then
    api.nvim_set_current_win(win)
  end
  return true
end

--- Cmd+B: show the pane, or hide it whatever has the focus.
function M.show_hide()
  local panes = M.panes()
  if #panes > 0 then
    for _, picker in ipairs(panes) do
      picker:close()
    end
  else
    M.toggle()
  end
end

-- keep the pane current while .http files are edited
local group = api.nvim_create_augroup("HttpRequestsPane", { clear = true })
local timer
local function refresh_soon()
  if #M.panes() == 0 then
    return
  end
  timer = timer or assert(uv.new_timer())
  timer:stop()
  timer:start(150, 0, vim.schedule_wrap(function()
    refresh_all()
  end))
end
api.nvim_create_autocmd({ "BufWritePost", "TextChanged", "TextChangedI", "BufDelete", "DirChanged" }, {
  group = group,
  callback = function(args)
    local name = args.event == "DirChanged" and ".http" or (args.file or "")
    if name:find("%.http$") or name:find("%.rest$") then
      refresh_soon()
    end
  end,
})
api.nvim_create_autocmd("CursorMoved", {
  group = group,
  callback = function(args)
    if not previewing_request and not moving_from_pane and is_http(api.nvim_buf_get_name(args.buf)) then
      follow_editor_cursor()
    end
  end,
})
vim.keymap.set("n", "<leader>h", M.toggle, { desc = "HTTP requests pane" })
vim.keymap.set("n", "<D-S-h>", M.toggle, { desc = "HTTP requests pane" })

return M
