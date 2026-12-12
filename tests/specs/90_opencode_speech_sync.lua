local lib = require("lib")

lib.test("OpenCode speech sync preserves settings, commands and continuous playback", function()
  local node = vim.fn.exepath("node")
  if node == "" then
    local installed = vim.fn.glob(vim.fn.expand("~/.nvm/versions/node/*/bin/node"), false, true)
    node = installed[#installed]
  end
  local result = vim
    .system({
      node,
      "--test",
      "opencode/spoken-replies/sync.test.mjs",
      "opencode/spoken-replies/say-helper.test.mjs",
    }, { text = true })
    :wait(30000)
  lib.eq(0, result.code, (result.stdout or "") .. (result.stderr or ""))
end)
