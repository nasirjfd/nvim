-- Send a Git or @file#Lstart-end reference to the herdr pane labelled "claude".
local M = {}
if not vim.env.NVIM_CONFIG_TESTS then
  require("core.herdr-open").setup()
end

local script = vim.fn.expand("~/.config/herdr/send-ref.sh")

local function branch_reference(name, branch)
  return string.format("%s->branch:%s", name, branch)
end

function M.graph_reference()
  local graphs = package.loaded["codediff.ui.graph"]
  local graph = graphs and graphs.get(vim.api.nvim_get_current_tabpage())
  if not graph then
    return nil
  end
  -- The branch of the selected row (the one the graph names in its branch column) first.
  local branch
  local format = package.loaded["codediff.ui.graph.format"]
  if format and graph.winid and vim.api.nvim_win_is_valid(graph.winid) then
    local line = vim.api.nvim_win_get_cursor(graph.winid)[1]
    branch = format.branch_names(graph.commits or {})[line]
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
  return branch_reference(graph.name or vim.fn.fnamemodify(graph.root, ":t"), branch)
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
  if panel and panel.data.kind == "scm" and panel.bufnr == vim.api.nvim_get_current_buf() then
    return git_pane_reference(panel, vim.fn.line("."))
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
  -- A merge request review shows a branch's file, which may differ from the checkout.
  local reviews = package.loaded["core.gitlab-review"]
  local branch = reviews and reviews.branch_of_buffer(vim.api.nvim_get_current_buf())
  if branch then
    ref = ref .. " (on branch " .. branch .. ")"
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
