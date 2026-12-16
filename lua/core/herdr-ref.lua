-- Send a Git or @file#Lstart-end reference to the herdr pane labelled "claude".
local M = {}
if not vim.env.NVIM_CONFIG_TESTS then
  require("core.herdr-open").setup()
end

local script = vim.fn.expand("~/.config/herdr/send-ref.sh")

local function branch_reference(name, branch)
  return string.format("%s->branch:%s", name, branch)
end

-- The Git Graph of this tab, and the branch of its selected row (the one the graph names in its
-- branch column, else the branch the commit's line belongs to).
local function graph_branch()
  local graphs = package.loaded["codediff.ui.graph"]
  local graph = graphs and graphs.get(vim.api.nvim_get_current_tabpage())
  if not graph or not graph.winid or not vim.api.nvim_win_is_valid(graph.winid) then
    return graph
  end
  local line = vim.api.nvim_win_get_cursor(graph.winid)[1]
  local format = package.loaded["codediff.ui.graph.format"]
  local branch = format and format.branch_names(graph.commits or {})[line]
  if not branch then
    local ok, names = pcall(function()
      return (require("codediff.ui.graph.actions").branch_of(graph, line))
    end)
    if ok and names then
      local list = vim.tbl_keys(names)
      table.sort(list)
      branch = #list > 0 and table.concat(list, ", ") or nil
    end
  end
  return graph, branch
end

local function project_name(graph)
  return graph.name or vim.fn.fnamemodify(graph.root, ":t")
end

function M.graph_reference()
  local graph, branch = graph_branch()
  if not graph then
    return nil
  end
  local branches = graph.filters and graph.filters.branch
  if not branch and branches and #branches > 0 then
    branch = table.concat(branches, ", ")
  end
  if not branch then
    local result = vim
      .system({ "git", "-C", graph.root, "rev-parse", "--abbrev-ref", "HEAD" }, { text = true })
      :wait()
    if result.code ~= 0 then
      return nil
    end
    branch = vim.trim(result.stdout)
    if branch == "HEAD" then
      local head = vim
        .system({ "git", "-C", graph.root, "rev-parse", "--short", "HEAD" }, { text = true })
        :wait()
      branch = head.code == 0 and ("detached HEAD " .. vim.trim(head.stdout)) or branch
    end
  end
  return branch_reference(project_name(graph), branch)
end

-- The branch the Git graph's gr reviews against: origin/HEAD (named by the branch it points
-- to, e.g. origin/master), else master, origin/master, main, origin/main.
local review_bases = {
  "refs/remotes/origin/HEAD",
  "refs/heads/master",
  "refs/remotes/origin/master",
  "refs/heads/main",
  "refs/remotes/origin/main",
}

function M.project_head(root)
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

--- The prompt asking the agent to review merging the selected graph row's branch into the
--- project's head.
function M.graph_review_prompt()
  local graph, branch = graph_branch()
  local head = graph and M.project_head(graph.root)
  if not branch or not head then
    return nil
  end
  return ("Review merging branch %q into %q (project %q)."):format(
    branch,
    head,
    project_name(graph)
  )
end

function M.send_graph_review()
  local prompt = M.graph_review_prompt()
  if not prompt then
    vim.notify(
      "No branch on the selected commit, or no origin/HEAD, master or main",
      vim.log.levels.WARN
    )
    return
  end
  M.send_text(prompt)
end

-- The repository of the Git pane row under the cursor (any row: repository, group, file).
local function git_pane_repository()
  local lifecycle = package.loaded["codediff.ui.lifecycle"]
  local tab = vim.api.nvim_get_current_tabpage()
  local panel = lifecycle and lifecycle.get_panel_view(tab)
  if not panel or not panel.tree or panel.bufnr ~= vim.api.nvim_get_current_buf() then
    return nil
  end
  local node = panel.tree:get_node(vim.fn.line("."))
  while node do
    local data = node.data or {}
    if data.type == "repository" then
      return data
    end
    if data.git_root then
      local root = data.git_root
      return { root = root, name = vim.fn.fnamemodify(root, ":t") }
    end
    local parent = node:get_parent_id()
    node = parent and panel.tree:get_node(parent)
  end
  local session = lifecycle.get_session(tab)
  local root = session and session.git_root
  return root and { root = root, name = vim.fn.fnamemodify(root, ":t") } or nil
end

--- The prompt asking the agent to fetch the project's head branch (origin/HEAD, else master,
--- else main) and merge it into the checked-out branch of the Git pane repository at the cursor.
function M.merge_head_prompt()
  local repo = git_pane_repository()
  local head = repo and M.project_head(repo.root)
  if not head then
    return nil
  end
  local result = vim
    .system({ "git", "-C", repo.root, "rev-parse", "--abbrev-ref", "HEAD" }, { text = true })
    :wait()
  local current = result.code == 0 and vim.trim(result.stdout) or nil
  if not current or current == "" or current == "HEAD" then
    return nil
  end
  local branch = head:gsub("^origin/", "")
  return ("Fetch branch %q from origin and merge it into the current branch %q (project %q, %s)."):format(
    branch,
    current,
    repo.name or vim.fn.fnamemodify(repo.root, ":t"),
    vim.fn.fnamemodify(repo.root, ":~")
  )
end

function M.send_merge_head()
  local prompt = M.merge_head_prompt()
  if not prompt then
    vim.notify(
      "No repository at the cursor, no checked-out branch, or no origin/HEAD, master or main",
      vim.log.levels.WARN
    )
    return
  end
  M.send_text(prompt)
end

local function git(root, args)
  local result = vim.system(vim.list_extend({ "git", "-C", root }, args), { text = true }):wait()
  return result.code == 0 and vim.trim(result.stdout) or nil
end

-- The branch a compared revision belongs to: one pointing at it (local first), else the nearest
-- one it is on; the short hash when no branch has it.
local function branch_at(root, revision)
  if not root or type(revision) ~= "string" or not revision:match("^%x+$") then
    return nil
  end
  local refs = git(root, {
    "for-each-ref",
    "--points-at=" .. revision,
    "--format=%(refname)",
    "refs/heads",
    "refs/remotes",
  }) or ""
  for ref in refs:gmatch("[^\n]+") do
    if not ref:match("/HEAD$") then
      return (ref:gsub("^refs/heads/", ""):gsub("^refs/remotes/", ""))
    end
  end
  local named = git(root, {
    "name-rev",
    "--name-only",
    "--no-undefined",
    "--exclude=*/HEAD",
    "--refs=refs/heads/*",
    "--refs=refs/remotes/*",
    revision,
  })
  if named and named ~= "" then
    return (named:gsub("^remotes/", ""):gsub("[~^].*$", ""))
  end
  return "commit " .. revision:sub(1, 7)
end

-- The branch whose version the current buffer of a review or commit diff tab shows: a merge
-- request review names its own branches, other comparisons are looked up from their revisions.
local function review_branch(session, panel)
  local buf = vim.api.nvim_get_current_buf()
  local reviews = package.loaded["core.gitlab-review"]
  local mr_branch = reviews and reviews.branch_of_buffer(buf)
  if mr_branch then
    return mr_branch
  end
  -- The Git pane's own diffs show the checkout: no branch to name.
  if not session or (panel and panel.data and panel.data.kind == "scm") then
    return nil
  end
  local sources = panel and panel.data and panel.data.source_revisions or {}
  local revision
  if buf == session.original_bufnr then
    revision = session.original_revision or sources.original
  elseif buf == session.modified_bufnr or (panel and buf == panel.bufnr) then
    revision = session.modified_revision or sources.modified
  end
  return branch_at(session.git_root, revision)
end

local function on_branch(ref, branch)
  return branch and (ref .. " (on branch " .. branch .. ")") or ref
end

local function git_pane_reference(panel, line)
  local node = panel.tree and panel.tree:get_node(line)
  local data = node and node.data
  if not data then
    return nil
  end
  if data.type == "repository" then
    local branch = data.branch
    if data.detached then
      branch = data.oid and ("detached HEAD " .. data.oid:sub(1, 7)) or "detached HEAD"
    end
    return branch and branch ~= "" and branch_reference(data.name, branch) or nil
  end
  -- The explorer's file nodes are untyped. Folders have a path too, but aren't files.
  if data.type == nil and data.path and data.git_root then
    return "@" .. vim.fn.fnamemodify(vim.fs.joinpath(data.git_root, data.path), ":.")
  end
end

function M.reference(l1, l2)
  local graph = M.graph_reference()
  if graph then
    return graph
  end
  local lifecycle = package.loaded["codediff.ui.lifecycle"]
  local panel = lifecycle and lifecycle.get_panel_view(vim.api.nvim_get_current_tabpage())
  if panel and panel.bufnr == vim.api.nvim_get_current_buf() then
    if panel.data.kind == "scm" then
      return git_pane_reference(panel, vim.fn.line("."))
    end
    -- The file list of a branch review, merge request review or commit diff.
    local node = panel.tree and panel.tree:get_node(vim.fn.line("."))
    local data = node and node.data
    local session = lifecycle.get_session(vim.api.nvim_get_current_tabpage())
    local root = data and (data.git_root or (session and session.git_root))
    if not data or data.type ~= nil or not data.path or not root then
      return nil
    end
    local path = vim.fn.fnamemodify(vim.fs.joinpath(root, data.path), ":.")
    return on_branch("@" .. path, review_branch(session, panel))
  end
  local name = vim.api.nvim_buf_get_name(0)
  if name == "" then
    return nil
  end
  -- The original/staged side is a virtual buffer, not a path Claude can open.
  local virtual_file = package.loaded["codediff.core.virtual_file"]
  if virtual_file and vim.startswith(name, "codediff://") then
    local root, _, file = virtual_file.parse_url(name)
    if not root or not file then
      return nil
    end
    name = vim.fs.joinpath(root, file)
  end
  local path = vim.fn.fnamemodify(name, ":.")
  local ref = "@" .. path .. "#L" .. l1
  if l2 ~= l1 then
    ref = ref .. "-" .. l2
  end
  -- A review or commit diff shows a branch's file, which may differ from the checkout.
  if virtual_file and vim.startswith(vim.api.nvim_buf_get_name(0), "codediff://") then
    local tab = vim.api.nvim_get_current_tabpage()
    local session = lifecycle and lifecycle.get_session(tab)
    return on_branch(ref, review_branch(session, lifecycle and lifecycle.get_panel_view(tab)))
  end
  return ref
end

function M.send_text(ref)
  if not vim.env.HERDR_PANE_ID then
    vim.notify("Not running inside herdr", vim.log.levels.WARN)
    return
  end
  vim.system({ script, ref .. " " }, { text = true }, function(res)
    vim.schedule(function()
      if res.code == 0 then
        vim.notify("Sent " .. ref, vim.log.levels.INFO)
      else
        vim.notify("herdr: " .. vim.trim(res.stderr or "failed"), vim.log.levels.ERROR)
      end
    end)
  end)
end

function M.send(visual)
  if not vim.env.HERDR_PANE_ID then
    vim.notify("Not running inside herdr", vim.log.levels.WARN)
    return
  end
  local l1, l2 = vim.fn.line("."), vim.fn.line(".")
  if visual then
    l1, l2 = vim.fn.line("v"), vim.fn.line(".")
    if l1 > l2 then
      l1, l2 = l2, l1
    end
  end
  local ref = M.reference(l1, l2)
  if not ref then
    vim.notify("No reference at the cursor", vim.log.levels.WARN)
    return
  end
  M.send_text(ref)
end

vim.keymap.set("n", "<leader>al", function()
  M.send(false)
end, { desc = "Send file#line ref to Claude (herdr)" })
vim.keymap.set("x", "<leader>al", function()
  M.send(true)
  vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "n", false)
end, { desc = "Send file#lines ref to Claude (herdr)" })

return M
