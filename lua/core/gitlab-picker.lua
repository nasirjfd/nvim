local M = {}

-- Convert GitLab's ISO 8601 dates without interpreting them in the machine's time zone.
local function timestamp(value)
  local y, m, d, h, min, s, zone = (type(value) == "string" and value or ""):match(
    "^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)[%.%d]*(.-)$"
  )
  if not y then
    return
  end
  y, m, d = tonumber(y), tonumber(m), tonumber(d)
  if m < 1 or m > 12 or d < 1 or d > 31 then
    return
  end
  local offset = 0
  if zone ~= "Z" then
    local sign, hours, minutes = zone:match("^([+-])(%d%d):?(%d%d)$")
    if not sign then
      return
    end
    offset = (hours * 60 + minutes) * 60 * (sign == "-" and -1 or 1)
  end
  local function leap_days(year)
    return math.floor(year / 4) - math.floor(year / 100) + math.floor(year / 400)
  end
  local starts = { 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 }
  local days = (y - 1970) * 365 + leap_days(y - 1) - leap_days(1969) + starts[m] + d - 1
  if m > 2 then
    days = days + leap_days(y) - leap_days(y - 1)
  end
  return days * 86400 + h * 3600 + min * 60 + s - offset
end

function M.age(value)
  local time = timestamp(value)
  if not time then
    return "—"
  end
  local days = math.floor((os.time() - time) / 86400)
  if days < 30 then
    return require("codediff.ui.lib.branch_list").ago(time)
  end
  local count, unit = math.floor(days / 30), "month"
  if days >= 365 then
    count, unit = math.floor(days / 365), "year"
  end
  return ("%d %s%s ago"):format(count, unit, count == 1 and "" or "s")
end

function M.clip(label, width)
  if vim.fn.strdisplaywidth(label) <= width then
    return label
  end
  local lo, hi = 0, math.min(width, vim.fn.strchars(label))
  while lo < hi do
    local mid = math.floor((lo + hi + 1) / 2)
    if vim.fn.strdisplaywidth(vim.fn.strcharpart(label, 0, mid) .. "…") <= width then
      lo = mid
    else
      hi = mid - 1
    end
  end
  return vim.fn.strcharpart(label, 0, lo) .. "…"
end

local function fit(label, width)
  local clipped = M.clip(label, width)
  return clipped .. (" "):rep(math.max(0, width - vim.fn.strdisplaywidth(clipped)))
end

function M.options(count, fields, actions)
  return {
    focus = "list",
    actions = {
      gitlab_leave_search = function(picker)
        vim.cmd.stopinsert()
        picker:focus("list")
      end,
      gitlab_close_mr = function(picker)
        actions.close(picker, picker:selected({ fallback = true }))
      end,
      gitlab_send_review = function(_, entry)
        if entry and entry.item then
          actions.send_review(entry.item)
        end
      end,
    },
    win = {
      input = {
        keys = {
          ["<Esc>"] = {
            "gitlab_leave_search",
            mode = { "i", "n" },
            desc = "Focus merge request list",
          },
          ["<D-l>"] = {
            "gitlab_send_review",
            mode = { "i", "n" },
            desc = "Send MR review to agent",
          },
        },
      },
      list = {
        keys = {
          ["/"] = { "focus_input", desc = "Search merge requests" },
          ["c"] = { "gitlab_close_mr", desc = "Close selected merge requests (Tab to mark rows)" },
          ["d"] = { "gitlab_close_mr", desc = "Close selected merge requests (Tab to mark rows)" },
          ["<D-l>"] = { "gitlab_send_review", desc = "Send MR review to agent" },
        },
      },
    },
    layout = {
      preset = "select",
      layout = { width = 0.94, min_width = 0, max_width = 190, height = 0.8 },
      config = function(layout)
        for _, box in ipairs(layout.layout) do
          if box.win == "list" then
            box.height = math.max(2, math.min(count, math.floor(vim.o.lines * 0.8) - 4))
          end
        end
      end,
    },
    format = function(entry, picker)
      local win = picker.list.win.win
      local width = (
        win and vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_width(win)
        or math.floor(vim.o.columns * 0.94)
      ) - 2
      local cells = fields(entry.item)
      local id = 9
      local age = 15
      if width < 32 then
        return { { fit(cells[1], id), "Number" }, { fit(cells[2], math.max(1, width - id)) } }
      end
      local person = width >= 65 and math.floor(width * 0.15) or 0
      local branches = width >= 65 and math.floor(width * 0.28) or 0
      return {
        { fit(cells[1], id), "Number" },
        { fit(cells[2], width - id - age - person - branches - 4) },
        { person > 0 and "  " .. fit(cells[3], person - 2) or "", "Comment" },
        { branches > 0 and "  " .. fit(cells[4], branches - 2) or "", "Comment" },
        { "    " .. fit(cells[5], age), "Comment" },
      }
    end,
  }
end

return M
