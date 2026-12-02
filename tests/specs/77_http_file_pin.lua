local lib = require("lib")
local h = require("support")

lib.test(
  "HTTP p pins a file with only non-hidden requests and suppresses overlapping request pins",
  function()
    local dir = h.tmpdir()
    h.write(dir .. "/api.http", {
      "### First",
      "GET https://example.test/first",
      "### Secret",
      "GET https://example.test/secret",
      "### Last",
      "POST https://example.test/last",
    })
    local screen = h.nvim(dir)
    screen:exec(
      [[
    local pin = require("modules.http_requests.pinned")
    local hidden = require("modules.http_requests.hidden")
    pin.set_file(...)
    hidden.set_file(...)
    local req = require("modules.http_requests.parse").parse(vim.fn.readfile("api.http"))
    pin.toggle(vim.uv.cwd(), "api.http", req[1])
    hidden.set_hidden(vim.uv.cwd(), hidden.request_key("api.http", req[2]), "requests", true)
  ]],
      { dir .. "/pins.json", dir .. "/hidden.json" }
    )
    screen:input("<Space>h")
    h.wait(screen, function()
      return screen:exec("return #require('modules.http_requests').panes() == 1")
    end, "HTTP pane did not open")
    screen:exec([[
    local p = require("modules.http_requests").panes()[1]
    for i, item in ipairs(p:items()) do
      if item.kind == "file" and item.rel == "api.http" then p.list:move(i, true); break end
    end
  ]])
    screen:input("p")
    h.wait(screen, function()
      return screen:exec(
        [[
        local pin = require("modules.http_requests.pinned")
        pin.set_file(...)
        return pin.is_file_pinned(vim.uv.cwd(), "api.http")
      ]],
        { dir .. "/pins.json" }
      )
    end, "p did not pin the selected file")
    screen:exec("require('modules.http_requests').panes()[1]:action('http_show_hidden')")
    h.wait(screen, function()
      return screen:exec("return require('modules.http_requests.hidden').showing()")
    end, "Show Hidden did not turn on")
    lib.eq(
      { "First", "Last" },
      screen:exec([[
    local names = {}
    for _, item in ipairs(require("modules.http_requests").panes()[1]:items()) do
      if item.kind == "request" and item.pin_file_child then names[#names + 1] = item.req.name end
    end
    return names
  ]]),
      "hidden requests must not join a pinned file, even when shown elsewhere"
    )
    lib.eq(
      2,
      screen:exec([[
    local p = require("modules.http_requests").panes()[1]
    for _, item in ipairs(p:items()) do
      if item.key == "pin:header" then return item.count end
    end
    return -1
  ]]),
      "the individually pinned request must not duplicate the file's pinned request"
    )
    screen:exec([[
    local p = require("modules.http_requests").panes()[1]
    for i, item in ipairs(p:items()) do
      if item.kind == "file" and item.in_pins then p.list:move(i, true); break end
    end
  ]])
    screen:input("p")
    h.wait(screen, function()
      return not screen:exec(
        "return require('modules.http_requests.pinned').is_file_pinned(vim.uv.cwd(), 'api.http')"
      )
    end, "p on the pinned file did not unpin it")
    lib.eq(
      1,
      screen:exec("return #require('modules.http_requests.pinned').list(vim.uv.cwd())"),
      "unpinning the file must preserve its independent request pin"
    )
    lib.eq(
      1,
      screen:exec([[
    local p = require("modules.http_requests").panes()[1]
    for _, item in ipairs(p:items()) do
      if item.key == "pin:header" then return item.count end
    end
    return -1
  ]]),
      "the independent request pin should reappear"
    )
    screen:close()
  end
)
