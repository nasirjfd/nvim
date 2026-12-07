local lib = require("lib")
local h = require("support")

lib.test("gr opens the review file list and Esc returns to the selected commit", function()
  local dir = h.repo({ ["a.txt"] = { "base" } })
  h.git(dir, "branch", "master")
  h.git(dir, "checkout", "-qb", "feature")
  h.write(dir .. "/a.txt", { "first change" })
  h.git(dir, "commit", "-qam", "review from here")
  h.write(dir .. "/b.txt", { "second change" })
  h.git(dir, "add", ".")
  h.git(dir, "commit", "-qm", "later change")
  h.git(dir, "checkout", "-q", "master")

  local screen = h.nvim(dir)
  screen:exec("vim.cmd('CodeDiff graph')")
  h.wait(screen, function()
    return screen:exec([[
      local graph = require('codediff.ui.graph').get()
      if not graph or graph.loading then return false end
      for line, commit in ipairs(graph.commits) do
        if commit.subject == 'review from here' then
          _G.review_origin = graph.tabpage
          vim.api.nvim_set_current_win(graph.winid)
          vim.api.nvim_win_set_cursor(graph.winid, {line, 0})
          return true
        end
      end
      return false
    ]])
  end, "the older feature commit did not load")
  local function at_file_list()
    return screen:exec([[
      local tab = vim.api.nvim_get_current_tabpage()
      local session = require('codediff.ui.lifecycle').get_session(tab)
      return session and session.back and session.panel.view and session.stored_diff_result ~= nil
        and vim.api.nvim_get_current_win() == session.panel.view.winid
        and #session.panel.data.status_result.unstaged == 2
    ]])
  end
  local function check_commit()
    h.wait(screen, function()
      return screen:exec([[
      local graph = require('codediff.ui.graph').get(_G.review_origin)
      if not graph or vim.api.nvim_get_current_win() ~= graph.winid then return false end
      local line = vim.api.nvim_win_get_cursor(graph.winid)[1]
      return graph.commits[line].subject == 'review from here'
    ]])
    end, "Esc did not return to the older commit")
  end

  screen:input("gr")
  h.wait(screen, at_file_list, "gr did not focus the review file list with both changes")
  lib.eq("master", vim.trim(h.git(dir, "branch", "--show-current")))
  screen:input("<Esc>")
  check_commit()

  screen:input("gr")
  h.wait(screen, at_file_list, "gr did not reopen the review file list")
  screen:input("<CR>")
  h.wait(screen, function()
    return screen:exec([[
      local session = require('codediff.ui.lifecycle').get_session(vim.api.nvim_get_current_tabpage())
      return session and vim.api.nvim_get_current_win() == session.modified_win
    ]])
  end, "Enter did not focus the file diff")
  screen:input("<Esc>")
  h.wait(screen, at_file_list, "Esc from the file diff did not go to the list first")
  screen:input("<Esc>")
  check_commit()

  screen:input("gr")
  h.wait(screen, at_file_list, "gr did not reopen the review file list")
  screen:input("<C-Esc>")
  check_commit()
  screen:close()
end)

lib.test(
  "Git Graph gm shows the branch-filtered GitLab picker before opening the selected MR",
  function()
    local dir = h.repo({ ["a.txt"] = { "base" } })
    local base = vim.trim(h.git(dir, "rev-parse", "HEAD"))
    h.git(dir, "checkout", "-qb", "feature/plain")
    h.write(dir .. "/a.txt", { "feature" })
    h.git(dir, "commit", "-qam", "Plain feature commit")
    local plain = vim.trim(h.git(dir, "rev-parse", "HEAD"))
    h.git(dir, "checkout", "-q", "main")
    h.write(dir .. "/a.txt", { "merged feature" })
    h.git(dir, "commit", "-qam", "Merged feature", "-m", "See merge request team/project!42")
    local head = vim.trim(h.git(dir, "rev-parse", "HEAD"))
    h.git(dir, "remote", "add", "origin", "git@gitlab.invalid:team/project.git")
    local screen = h.nvim(dir)
    screen:exec(
      [[
    local base, head, plain = ...
    local client = require('core.gitlab-client')
    client.available = function() return true end
    _G.filters, _G.loading, _G.hidden = {}, {}, {}
    _G.diff_requests = 0
    Snacks.notifier.notify = function(msg, _, opts)
      if opts and opts.timeout == false then
        table.insert(_G.loading, msg)
        return #_G.loading
      end
    end
    Snacks.notifier.hide = function(id) _G.hidden[id] = true end
    client.api = function(ctx, path, _, done)
      assert(ctx.host == 'gitlab.invalid' and ctx.project == 'team/project')
      local iid = tonumber(path:match('^merge_requests/(%d+)$'))
      if iid then
        local branch = iid == 9 and 'feature/plain' or 'topic/review'
        done(nil, { iid = iid, state = iid == 42 and 'merged' or 'opened',
          source_branch = branch, target_branch = 'main',
          diff_refs = { base_sha = base, start_sha = base, head_sha = head } }
        )
      elseif path == 'user' then
        done(nil, { id = 12 })
      else
        assert(path:match('/approvals$'), path)
        done(nil, { approved_by = {} })
      end
    end
    client.pages = function(_, path, done)
      if path:match('^merge_requests%?') then
        local encoded = path:match('^merge_requests%?state=opened&order_by=updated_at&sort=desc&source_branch=(.+)$')
        assert(encoded == 'topic%2freview' or encoded == 'feature%2fplain', path)
        table.insert(_G.filters, encoded)
        local branch = encoded == 'topic%2freview' and 'topic/review' or 'feature/plain'
        local function send()
          done(nil, {
            { iid = 999, title = 'Unrelated request', source_branch = 'elsewhere', target_branch = 'main' },
            { iid = branch == 'topic/review' and 43 or 9, title = 'Expected request',
              source_branch = branch, target_branch = 'main', author = { name = 'Ada' } },
          })
        end
        if _G.hold_list then
          _G.hold_list, _G.release_list = nil, send
        else
          send()
        end
      elseif path:match('/diffs$') then
        _G.diff_requests = _G.diff_requests + 1
        done(nil, { { old_path = 'a.txt', new_path = 'a.txt', diff = '@@ -1 +1 @@\n-base\n+merged feature\n' } })
      else
        assert(path:match('/discussions$'), path)
        done(nil, {})
      end
    end
    vim.cmd('CodeDiff graph')
  ]],
      { base, head, plain }
    )
    local function picker_visible()
      return screen:exec("return #Snacks.picker.get({ source = 'select' }) == 1")
        and h.find_on_screen(screen, "Expected request") ~= nil
    end
    for i, case in ipairs({ { hash = head, iid = 43 }, { hash = plain, iid = 9 } }) do
      h.wait(screen, function()
        return screen:exec(
          [[
        local hash = ...
        local graph = require('codediff.ui.graph').get()
        if not graph or graph.loading then return false end
        for row, commit in ipairs(graph.commits) do
          if commit.hash == hash then
            vim.api.nvim_set_current_win(graph.winid)
            vim.api.nvim_win_set_cursor(graph.winid, { row, 0 })
            _G.hold_list, _G.release_list = true, nil
            return true
          end
        end
        return false
      ]],
          { case.hash }
        )
      end, "the Git Graph did not show the selected commit")
      screen:input("gm")
      h.wait(screen, function()
        return screen:exec(
          [[
        return _G.release_list ~= nil and not _G.hidden[#_G.loading]
          and _G.loading[#_G.loading] == 'Loading merge requests…'
      ]],
          {}
        )
      end, "gm did not show list loading while waiting for GitLab")
      screen:exec("_G.release_list()")
      h.wait(screen, picker_visible, "gm did not show the filtered MR picker")
      lib.ok(not h.find_on_screen(screen, "Unrelated request"), "the picker leaked another branch")
      lib.eq(i - 1, screen:exec("return _G.diff_requests"), "gm opened a diff before Enter")
      screen:input("<CR>")
      h.wait(screen, function()
        return screen:exec(
          [[
        local iid = ...
        local life = require('codediff.ui.lifecycle')
        local tab = vim.api.nvim_get_current_tabpage()
        local s, panel = life.get_session(tab), life.get_panel_view(tab)
        return s and s.refresh and not s.refresh.loading and panel and panel.data.snapshot
          and vim.api.nvim_get_current_win() == panel.winid
          and vim.wo.winbar:find('!' .. iid .. ' ', 1, true) ~= nil and _G.hidden[#_G.loading]
      ]],
          { case.iid }
        )
      end, "Enter did not open the selected MR in the review pane")
      screen:input("<Esc>")
      h.wait(screen, picker_visible, "Esc did not return to the same branch's MR picker")
      screen:input("<Esc>")
      h.wait(screen, function()
        return screen:exec([[
          local picker = Snacks.picker.get({ source = 'select' })[1]
          return picker and vim.api.nvim_get_current_win() == picker.list.win.win
            and vim.fn.mode() == 'n'
        ]])
      end, "Esc did not leave MR search for the list")
      screen:input("<Esc>")
      h.wait(screen, function()
        return screen:exec(
          [[
        local hash = ...
        local module = require('codediff.ui.graph')
        local graph = module.get()
        return graph and #Snacks.picker.get({ source = 'select' }) == 0
          and vim.api.nvim_get_current_win() == graph.winid
          and module.commit_at(graph, vim.api.nvim_win_get_cursor(graph.winid)[1]).hash == hash
      ]],
          { case.hash }
        )
      end, "Esc did not return to the commit that opened the MR")
    end
    lib.eq(
      { "topic%2freview", "topic%2freview", "feature%2fplain", "feature%2fplain" },
      screen:exec("return _G.filters")
    )
    lib.eq("main", vim.trim(h.git(dir, "branch", "--show-current")))
    screen:close()
  end
)
