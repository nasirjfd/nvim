local lib = require("lib")

lib.test("OpenCode say routes background Siri synthesis through Aqua and cleans up jobs", function()
  local result = vim
    .system({ "/usr/bin/python3", "-B", "opencode/spoken-replies/say-aqua.test.py" }, { text = true })
    :wait(10000)
  lib.eq(0, result.code, (result.stdout or "") .. (result.stderr or ""))
end)
