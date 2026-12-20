-- ════════════════════════════════════════════════════════════════════════════
-- Multi-repo switcher — mirrors VSCode's git.scanRepositories for monorepos
-- with independent nested repos (e.g. Composer "path" packages checked out
-- under vendor/<vendor>/<package>, each with their own .git).
-- ════════════════════════════════════════════════════════════════════════════
local function has_git(path)
  return vim.uv.fs_stat(path .. "/.git") ~= nil
end

local function find_git_repos(root, max_depth)
  local repos = {}

  local function scan(dir, depth)
    if depth > max_depth then
      return
    end
    local handle = vim.uv.fs_scandir(dir)
    if not handle then
      return
    end
    while true do
      local name, typ = vim.uv.fs_scandir_next(handle)
      if not name then
        break
      end
      if name ~= "node_modules" and name ~= ".git" then
        local path = dir .. "/" .. name
        if typ ~= "directory" then
          local stat = vim.uv.fs_stat(path)
          typ = stat and stat.type
        end
        if typ == "directory" then
          if has_git(path) then
            table.insert(repos, path) -- don't descend further into found repos
          else
            scan(path, depth + 1)
          end
        end
      end
    end
  end

  if has_git(root) then
    table.insert(repos, root)
  end
  scan(root, 1)

  table.sort(repos)
  return repos
end

--- Open a picker of git repos nested under cwd; `action(path)` runs on selection.
local function pick_repo(action)
  local root = vim.fn.getcwd()
  local repos = find_git_repos(root, 4)
  if #repos == 0 then
    vim.notify("No git repositories found under " .. root, vim.log.levels.WARN)
    return
  end

  Snacks.picker({
    title = "Git Repos",
    items = vim.tbl_map(function(path)
      local rel = path == root and "." or path:sub(#root + 2)
      return { text = rel, file = path }
    end, repos),
    format = "file",
    confirm = function(picker, item)
      picker:close()
      if item then
        action(item.file)
      end
    end,
  })
end

return {
  {
    "lewis6991/gitsigns.nvim",
    lazy = true,
    event = { "BufReadPre", "BufNewFile" },
    config = function()
      require("gitsigns").setup({
        signs = {
          add = { text = "┃" },
          change = { text = "┃" },
          delete = { text = "_" },
          topdelete = { text = "‾" },
          changedelete = { text = "~" },
          untracked = { text = "┆" },
        },
        signs_staged = {
          add = { text = "┃" },
          change = { text = "┃" },
          delete = { text = "_" },
          topdelete = { text = "‾" },
          changedelete = { text = "~" },
          untracked = { text = "┆" },
        },
        signcolumn = true,
        numhl = false,
        linehl = false,
        word_diff = false,
        watch_gitdir = { interval = 1000, follow_files = true },
        attach_to_untracked = true,
        current_line_blame = true, -- feeds vim.b.gitsigns_blame_line_dict for the statusline
        current_line_blame_opts = {
          virt_text = false, -- shown in the statusline instead
          virt_text_pos = "eol",
          delay = 200,
          ignore_whitespace = false,
        },
        -- Called on every blame update, right before gitsigns stores the blame in
        -- vim.b.gitsigns_blame_line_dict: redraw afterwards so the blame in the ruler
        -- (see core/options.lua) follows the cursor.
        -- The returned text is only used as virtual text, which is off.
        current_line_blame_formatter = function(_, info)
          vim.schedule(function()
            vim.cmd("redrawstatus")
          end)
          local date = os.date("%Y-%m-%d", tonumber(info.author_time))
          return {
            {
              ("%s, %s - %s"):format(info.author, date, info.summary or ""),
              "GitSignsCurrentLineBlame",
            },
          }
        end,
        sign_priority = 6,
        status_formatter = nil,
        update_debounce = 200,
        max_file_length = 40000,
        preview_config = {
          border = "rounded",
          style = "minimal",
          relative = "cursor",
          row = 0,
          col = 1,
        },
        on_attach = function(bufnr)
          local gs = require("gitsigns")
          local map = function(mode, lhs, rhs, desc)
            vim.keymap.set(mode, lhs, rhs, { buffer = bufnr, desc = desc })
          end
          -- Navigation
          map("n", "]h", gs.next_hunk, "Next Hunk")
          map("n", "[h", gs.prev_hunk, "Prev Hunk")
          -- <F7> / <F19> are also the diff view's next/prev hunk keys. In a diff tab the real file's
          -- buffer is attached to gitsigns too, and this buffer-local map would win over the diff
          -- view's and move only the focused pane, so there they go to the diff view instead.
          local function hunk_key(direction)
            return function()
              local lifecycle = package.loaded["codediff.ui.lifecycle"]
              if lifecycle and lifecycle.get_session(vim.api.nvim_get_current_tabpage()) then
                return require("codediff")[direction .. "_hunk"]()
              end
              return gs[direction .. "_hunk"]()
            end
          end
          for _, lhs in ipairs({ "<F7>", "<D-j>" }) do
            map("n", lhs, hunk_key("next"), "Next Hunk")
          end
          for _, lhs in ipairs({ "<F19>", "<D-k>" }) do
            map("n", lhs, hunk_key("prev"), "Prev Hunk")
          end
        end,
      })
    end,
    keys = {
      -- Hunk operations under <leader>gh (git hunk)
      {
        "<leader>ghp",
        function()
          require("gitsigns").preview_hunk()
        end,
        desc = "Preview Hunk",
      },
      {
        "<leader>ghP",
        function()
          require("gitsigns").preview_hunk_inline()
        end,
        desc = "Preview Hunk Inline",
      },
      {
        "<leader>ghs",
        function()
          require("gitsigns").stage_hunk()
        end,
        desc = "Stage Hunk",
      },
      {
        "<leader>ghu",
        function()
          require("gitsigns").undo_stage_hunk()
        end,
        desc = "Undo Stage Hunk",
      },
      {
        "<leader>ghr",
        function()
          require("gitsigns").reset_hunk()
        end,
        desc = "Reset Hunk",
      },
      -- Buffer operations
      {
        "<leader>gR",
        function()
          require("gitsigns").reset_buffer()
        end,
        desc = "Reset Buffer",
      },
      {
        "<leader>gS",
        function()
          require("gitsigns").stage_buffer()
        end,
        desc = "Stage Buffer",
      },
      -- Blame
      {
        "<leader>gb",
        function()
          require("gitsigns").blame_line()
        end,
        desc = "Blame Line",
      },
      {
        "<leader>gB",
        function()
          require("gitsigns").blame()
        end,
        desc = "Blame Buffer",
      },
      -- Diff
      {
        "<leader>gD",
        function()
          vim.cmd("Gitsigns diffthis HEAD")
        end,
        desc = "Diff HEAD",
      },
      -- Switch repo (nested/vendor repos, see comment at top of file)
      {
        "<leader>gr",
        function()
          pick_repo(function(path)
            vim.cmd("cd " .. vim.fn.fnameescape(path))
            vim.cmd("CodeDiff scm")
          end)
        end,
        desc = "Switch Repo",
      },
    },
  },
  {
    -- Fork of esmuellert/codediff.nvim with a multi-repo Source Control pane
    -- (:CodeDiff scm) and a Git Graph (:CodeDiff graph). The native library is
    -- still downloaded from the upstream release matching its VERSION file.
    "nasirjfd/multi-repo-code-diff",
    cmd = { "CodeDiff", "Codediff" },
    opts = {
      diff = {
        -- ]c / [c (and <F7> / <F19>) hop into the next/prev file at a file's last/first hunk
        cycle_hunks_across_files = true,
        -- <leader>hr discards the hunk immediately, without the "Discard hunk N?" prompt
        confirm_discard_hunk = false,
        -- an added file is faintly green all over, a deleted one faintly red
        highlight_added_deleted_files = true,
        -- Inlay hints stay as the LSP setup left them. Turning them off for a diff switches them off
        -- for the whole buffer (the same file in every other window too), and putting the old value
        -- back afterwards went wrong whenever the server attached while the diff was open: the file
        -- then had no hints until a restart.
        disable_inlay_hints = false,
      },
      -- Source Control pane: with no change selected, the right side shows the file you were in
      -- (like VS Code) instead of the shortcuts page (g? shows those)
      -- Cursor visibility is owned by core.cursor-visibility, shared with the other sidebars.
      -- reconcile_interval: the file watcher reports every change at once; the timed re-check is only a safety
      -- net. Its default (2 s per repository) ran `git status` 4 times a second, nonstop, with 13 repositories.
      scm = {
        empty_view = "buffer",
        hide_cursor = false,
        reconcile_interval = 30000,
      },
      -- Enter opens the selected file at its first change and focuses the diff.
      explorer = { focus_on_select = true },
      keymaps = {
        view = {
          quit = { "q", "<leader>dc" },
          next_hunk = { "]c", "<F7>", "<D-j>" },
          prev_hunk = { "[c", "<F19>", "<D-k>" },
        },
      },
    },
    config = function(_, opts)
      require("codediff").setup(opts)
      require("core.git-jumps").attach()

      local group = vim.api.nvim_create_augroup("UserCodeDiff", { clear = true })

      -- The selected file in the git pane uses the file explorer's colors: its blue cursor line
      -- while the pane has the cursor, and a slightly dimmer blue once the cursor is in the diff
      -- (the editor's CursorLine there was barely distinguishable from the background).
      local function blend(fg, bg, alpha)
        local function channel(shift)
          local a, b = bit.band(bit.rshift(fg, shift), 0xff), bit.band(bit.rshift(bg, shift), 0xff)
          return bit.lshift(math.floor(a * alpha + b * (1 - alpha) + 0.5), shift)
        end
        return channel(16) + channel(8) + channel(0)
      end
      local function selection_colors()
        vim.api.nvim_set_hl(0, "CodeDiffExplorerSelected", { link = "SnacksPickerListCursorLine" })
        local sel = vim.api.nvim_get_hl(0, { name = "SnacksPickerListCursorLine", link = false }).bg
        local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false }).bg
        if sel and normal then
          vim.api.nvim_set_hl(0, "CodeDiffExplorerSelectedNC", { bg = blend(sel, normal, 0.7) })
        else
          vim.api.nvim_set_hl(0, "CodeDiffExplorerSelectedNC", { link = "Visual" })
        end
        -- a deleted file: a clear red wash (the theme's deleted-line colour is grey)
        vim.api.nvim_set_hl(0, "CodeDiffFileDelete", { bg = "#3a2124" })
      end
      selection_colors()
      vim.api.nvim_create_autocmd("ColorScheme", { group = group, callback = selection_colors })

      -- Commit files below the graph should select rows just like the graph above them.
      vim.api.nvim_create_autocmd("FileType", {
        group = group,
        pattern = "codediff-graph-details",
        callback = function()
          vim.opt_local.winhighlight:append({ CursorLine = "CodeDiffGraphCursorLine" })
        end,
      })

      -- Preview the file under the cursor as you move through the file list
      -- (no <CR> needed).
      local function preview_on_move(bufnr, panel)
        local last
        vim.api.nvim_create_autocmd("CursorMoved", {
          group = group,
          buffer = bufnr,
          callback = function()
            local view =
              require("codediff.ui.lifecycle").get_panel_view(vim.api.nvim_get_current_tabpage())
            local node = view and view.tree and view.tree:get_node()
            local data = node and node.data
            if not data or data == last then
              return
            end
            -- Explorer file rows carry no `type`; groups, folders and repositories do.
            local is_file = data.type == "file" or (panel == "explorer" and data.type == nil)
            if is_file then
              last = data
              view.on_file_select(data)
            end
          end,
        })
      end

      vim.api.nvim_create_autocmd("FileType", {
        group = group,
        pattern = { "codediff-graph", "codediff-graph-details" },
        callback = function(args)
          vim.keymap.set("n", "gm", function()
            require("core.gitlab-review").from_graph()
          end, {
            buffer = args.buf,
            desc = "List open GitLab merge requests for the selected branch",
            silent = true,
            nowait = true,
          })
          vim.keymap.set("n", "gl", function()
            require("core.herdr-ref").send_graph_review()
          end, {
            buffer = args.buf,
            desc = "Ask the agent pane to review merging the selected branch",
            silent = true,
            nowait = true,
          })
        end,
      })

      vim.api.nvim_create_autocmd("FileType", {
        group = group,
        pattern = { "codediff-explorer", "codediff-history" },
        callback = function(args)
          if args.match == "codediff-explorer" then
            vim.keymap.set("n", "m", function()
              local view =
                require("codediff.ui.lifecycle").get_panel_view(vim.api.nvim_get_current_tabpage())
              if view and view.data.kind == "scm" then
                return "<Cmd>lua require('core.gitlab-review').pick()<CR>"
              end
              return "m"
            end, {
              buffer = args.buf,
              expr = true,
              desc = "Review GitLab merge requests",
            })
            vim.keymap.set("n", "M", function()
              local view =
                require("codediff.ui.lifecycle").get_panel_view(vim.api.nvim_get_current_tabpage())
              if view and view.data.kind == "scm" then
                return "<Cmd>lua require('core.herdr-ref').send_merge_head()<CR>"
              end
              return "M"
            end, {
              buffer = args.buf,
              expr = true,
              desc = "Ask the agent pane to fetch the project head and merge it into the branch",
            })
          end
          vim.keymap.set("n", "ggm", function()
            require("core.git-merge-requests").open()
          end, {
            buffer = args.buf,
            desc = "Open Merge Requests in Browser",
            silent = true,
          })
          vim.keymap.set("n", "ggc", function()
            require("core.git-branch-commit").open()
          end, {
            buffer = args.buf,
            desc = "New branch, stage all, commit",
            silent = true,
          })
          -- <F7> / <F19> in the file list jumps back to the diff pane
          for _, lhs in ipairs({ "<F7>", "<F19>", "<D-j>", "<D-k>" }) do
            vim.keymap.set("n", lhs, "<cmd>wincmd p<cr>", { buffer = args.buf })
          end
          preview_on_move(args.buf, (args.match:gsub("^codediff%-", "")))
        end,
      })
    end,
    keys = {
      {
        "<leader>gg",
        function()
          require("core.sidebars").make_room_for_codediff()
          vim.cmd("CodeDiff scm")
        end,
        desc = "Git (All Repositories)",
      },
      { "<leader>gvv", "<cmd>CodeDiff<cr>", desc = "Working Tree" },
      {
        "<leader>gvr",
        function()
          require("core.sidebars").make_room_for_codediff()
          vim.cmd("CodeDiff scm")
        end,
        desc = "All Repositories",
      },
      { "<leader>gvg", "<cmd>CodeDiff graph<cr>", desc = "Commit Graph" },
      { "<leader>gvs", "<cmd>CodeDiff --staged<cr>", desc = "Staged" },
      { "<leader>gvm", "<cmd>CodeDiff main...<cr>", desc = "Branch vs main" },
      { "<leader>gvf", "<cmd>CodeDiff file HEAD<cr>", desc = "Current File vs HEAD" },
      { "<leader>gvh", "<cmd>CodeDiff history<cr>", desc = "History" },
      { "<leader>gvH", "<cmd>CodeDiff history %<cr>", desc = "File History" },
      { "<leader>gvh", ":CodeDiff history<cr>", mode = "x", desc = "Selection History" },
    },
  },
  "tpope/vim-fugitive",
  "tpope/vim-rhubarb",
}
