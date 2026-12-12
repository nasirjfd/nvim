import { test } from "node:test"
import assert from "node:assert/strict"
import { mkdtemp, mkdir, writeFile, readFile, chmod, rm } from "node:fs/promises"
import os from "node:os"
import path from "node:path"
import { createServer } from "node:net"
import { registerHooks } from "node:module"
import { references, parseReference, findPane, registryPath, resolveReference, sendToNeovim, targetPane, focusPane, installFileClicks } from "./references.mjs"

test("extracts full Markdown targets, code and plain file:line references", () => {
  assert.deepEqual(references([
    "[Short.php:3](src/Full%20Name.php#L869-L875)",
    "`src/a.php:12:4` and src/b.lua#L2-5",
    "`src/a.php:12:4` [site](https://example.org/a.php:4)",
    "`plain.txt` `@src/c.ts#L8`",
  ].join("\n")), [
    { path: "src/Full Name.php", line: 869, column: 1 },
    { path: "src/a.php", line: 12, column: 4 },
    { path: "plain.txt", line: 1, column: 1 },
    { path: "src/c.ts", line: 8, column: 1 },
    { path: "src/b.lua", line: 2, column: 1 },
  ])
  assert.equal(parseReference("https://example.org/foo.php"), undefined)
  assert.equal(parseReference("foo.php:0"), undefined)
  assert.equal(parseReference("foo.php:9007199254740992"), undefined)
  assert.equal(parseReference("bad%00.php"), undefined)
  assert.equal(parseReference("mailto:person@example.com"), undefined)
  assert.equal(parseReference("javascript:alert.php"), undefined)
  assert.deepEqual(parseReference("file:///a%20b.php#L3"), { path: "/a b.php", line: 3, column: 1 })
  assert.deepEqual(references("See File.php:12."), [{ path: "File.php", line: 12, column: 1 }])
})

test("requires exactly one nvim label in the caller's tab", async () => {
  const caller = { pane_id: "oc", tab_id: "a" }
  const wrong = { pane_id: "wrong", tab_id: "b", label: "nvim" }
  assert.throws(() => findPane([caller, wrong], "oc"), /Neovim pane not found.*Label your Neovim pane "nvim" in this herdr tab/)
  const right = { pane_id: "right", tab_id: "a", label: "nvim" }
  assert.equal(findPane([caller, wrong, right], "oc"), right)
  assert.throws(() => findPane([caller, right, { ...right, pane_id: "duplicate" }], "oc"), /More than one/)
  assert.throws(() => findPane([right], "absent"), /Cannot identify/)
  await assert.rejects(targetPane({}), /inside herdr/)
})

test("resolves exact paths and asks for ambiguous suffixes, never escapes root", async () => {
  const dir = await mkdtemp(path.join(os.tmpdir(), "nvim-ref-test-"))
  try {
    for (const pkg of ["one", "two"]) {
      await mkdir(path.join(dir, pkg))
      await writeFile(path.join(dir, pkg, "File.php"), "one\ntwo\n")
    }
    const ref = { path: "one/File.php", line: 2, column: 1 }
    assert.equal((await resolveReference(ref, dir))[0].path, await (await import("node:fs/promises")).realpath(path.join(dir, ref.path)))
    assert.equal((await resolveReference({ ...ref, path: "File.php" }, dir)).length, 2)
    await assert.rejects(resolveReference({ ...ref, path: "../missing.php" }, dir), /outside/)
    await assert.rejects(resolveReference({ ...ref, path: "Gone.php" }, dir), /File not found/)
  } finally { await rm(dir, { recursive: true, force: true }) }
})

test("RPC uses structured arguments and validates the pane connection", async () => {
  const env = { HERDR_SOCKET_PATH: `test-${process.pid}`, HERDR_PANE_ID: "oc" }
  const pane = { pane_id: "nvim" }
  const file = registryPath(env.HERDR_SOCKET_PATH, pane.pane_id)
  await mkdir(path.dirname(file), { recursive: true, mode: 0o700 })
  try {
    await assert.rejects(sendToNeovim({}, pane, env), /not connected/)
    await writeFile(file, JSON.stringify({ pane: "nvim", herdr: env.HERDR_SOCKET_PATH, server: "/socket" }), { mode: 0o600 })
    let args
    await sendToNeovim({ path: "/a' | quit.php", line: 2, column: 1 }, pane, env, async (program, argv) => {
      assert.equal(program, "nvim")
      args = argv
      return '{"ok":true}'
    })
    assert.deepEqual(args.slice(0, 3), ["--server", "/socket", "--remote-expr"])
    assert.match(args[3], /a'' \| quit\.php/)
    await assert.rejects(sendToNeovim({}, pane, env, async () => '{"ok":false,"error":"Neovim is busy"}'), /busy/)
    await chmod(file, 0o644)
    await assert.rejects(sendToNeovim({}, pane, env), /not connected/)
    await chmod(file, 0o600)
    await writeFile(file, JSON.stringify({ pane: "wrong" }))
    await assert.rejects(sendToNeovim({}, pane, env), /stale/)
  } finally { await rm(file, { force: true }) }
})

test("focus request uses herdr socket, not terminal text", async () => {
  const dir = await mkdtemp(path.join(os.tmpdir(), "ref-focus-"))
  const socket = path.join(dir, "s")
  let received
  const server = createServer((client) => client.on("data", (data) => {
    received = JSON.parse(data.toString())
    client.end('{"id":"nvim-reference","result":{}}\n')
  }))
  await new Promise((resolve) => server.listen(socket, resolve))
  try {
    await focusPane({ pane_id: "p1" }, { HERDR_SOCKET_PATH: socket })
    assert.deepEqual(received.params, { pane_id: "p1" })
    assert.equal(received.method, "pane.focus")
  } finally {
    await new Promise((resolve) => server.close(resolve))
    await rm(dir, { recursive: true, force: true })
  }
})

// Run the real TUI entrypoint with only the OpenCode host module substituted.
registerHooks({
  resolve(specifier, context, next) {
    if (specifier === "@opencode/plugin/tui") return {
      url: "data:text/javascript,export const Plugin = { define: x => x }", shortCircuit: true,
    }
    return next(specifier, context)
  },
})
const plugin = (await import("./tui.ts")).default
function mockRenderer(href = "File.php:2") {
  return {
    href, native: 0, selection: { isStart: true, behavior: "cell" },
    getLinkAt() { return this.href },
    getSelection() { return this.selection },
    sendMouseEvent() { this.native++ },
  }
}
function click(renderer, overrides = {}) {
  return renderer.sendMouseEvent({}, {
    type: "up", button: 0, isDragging: true, modifiers: {}, x: 10, y: 3,
    ...overrides,
  })
}
test("intercepts only actual plain file clicks; leaves web links and gestures native; cleans up", async () => {
  const renderer = mockRenderer()
  const original = renderer.sendMouseEvent
  const opened = []
  const errors = []
  const dispose = installFileClicks(renderer, (ref) => opened.push(ref), (error) => errors.push(error))
  await click(renderer)
  assert.deepEqual(opened, [{ path: "File.php", line: 2, column: 1 }])
  assert.equal(renderer.native, 0, "file must not reach the browser handler")
  for (const href of ["http://example.com/a.php", "https://example.com/a.php", "#section", "mailto:a@example.com"]) {
    renderer.href = href
    await click(renderer)
  }
  assert.equal(renderer.native, 4)
  renderer.href = "file:///project/File.php#L42"
  for (const event of [
    { type: "move" }, { type: "down" }, { type: "drag" },
    { isDragging: false }, { button: 2 },
    ...["ctrl", "alt", "shift", "meta"].map((key) => ({ modifiers: { [key]: true } })),
  ]) await click(renderer, event)
  renderer.selection = { isStart: false, behavior: "cell" }
  await click(renderer)
  renderer.selection = { isStart: true, behavior: "word" }
  await click(renderer)
  assert.equal(opened.length, 1, "drag, hover and modified clicks must not open files")
  renderer.selection = { isStart: true, behavior: "cell" }
  await click(renderer)
  assert.equal(opened[1].line, 42)
  assert.deepEqual(errors, [])
  dispose()
  assert.equal(renderer.sendMouseEvent, original)
  await click(renderer)
  assert.equal(opened.length, 2, "reload cleanup must restore the original dispatch")
  assert.throws(() => installFileClicks({}, () => {}, () => {}), /does not support/)
})

test("file click reports errors without registering any shortcuts", async () => {
  let toast
  const renderer = mockRenderer()
  plugin.setup({
    renderer,
    keymap: { layer: () => { throw new Error("Must not register shortcuts") } },
    ui: {
      router: { current: () => ({ type: "session", sessionID: "test" }) },
      toast: { show: (value) => { toast = value } },
    },
  })
  // No actual terminal operations: removing the inherited environment fails safely.
  const old = process.env.HERDR_PANE_ID
  delete process.env.HERDR_PANE_ID
  try {
    await click(renderer)
    assert.equal(toast.variant, "error")
    assert.match(toast.message, /inside herdr/)
  } finally {
    if (old !== undefined) process.env.HERDR_PANE_ID = old
  }
})

test("clicked file resolves directly, sends RPC and focuses only same-tab nvim", async () => {
  const dir = await mkdtemp(path.join(os.tmpdir(), "ref-command-"))
  const envKeys = ["PATH", "HERDR_PANE_ID", "HERDR_SOCKET_PATH"]
  const previous = Object.fromEntries(envKeys.map((key) => [key, process.env[key]]))
  const socket = path.join(dir, "herdr.sock")
  const pane = { pane_id: "nv", label: "nvim", tab_id: "same" }
  const panes = [{ pane_id: "oc", tab_id: "same" }, pane, { ...pane, pane_id: "wrong", tab_id: "other" }]
  const registry = registryPath(socket, "nv")
  let focused, toast, picks = 0, allowLocal = false, confirmations = 0
  const renderer = mockRenderer()
  const server = createServer((client) => client.on("data", (data) => {
    focused = JSON.parse(data.toString()).params.pane_id
    client.end('{"result":{}}\n')
  }))
  await new Promise((resolve) => server.listen(socket, resolve))
  try {
    await writeFile(path.join(dir, "File.php"), "first\nsecond\n")
    await writeFile(path.join(dir, "herdr"), `#!${process.execPath}\nconsole.log(${JSON.stringify(JSON.stringify({ result: { panes } }))})`, { mode: 0o700 })
    await writeFile(path.join(dir, "nvim"), `#!${process.execPath}\nrequire("fs").writeFileSync(${JSON.stringify(path.join(dir, "rpc.json"))},JSON.stringify(process.argv.slice(2)));console.log('{"ok":true}')`, { mode: 0o700 })
    process.env.PATH = `${dir}:${previous.PATH}`
    process.env.HERDR_PANE_ID = "oc"
    process.env.HERDR_SOCKET_PATH = socket
    await mkdir(path.dirname(registry), { recursive: true, mode: 0o700 })
    await writeFile(registry, JSON.stringify({ pane: "nv", herdr: socket, server: "/test-nvim" }), { mode: 0o600 })
    const session = { location: { directory: dir } }
    plugin.setup({
      renderer,
      data: { session: {
        get: () => session,
      } },
      ui: {
        router: { current: () => ({ type: "session", sessionID: "test" }) },
        dialog: {
          select: async ({ options }) => { picks++; return options[0].value },
          confirm: async () => { confirmations++; return allowLocal },
        },
        toast: { show: (value) => { toast = value } },
      },
    })
    await click(renderer)
    assert.equal(focused, undefined)
    await assert.rejects(readFile(path.join(dir, "rpc.json")))
    allowLocal = true
    await click(renderer)
    assert.equal(toast, undefined)
    assert.equal(picks, 0, "an unambiguous file click must not show a picker")
    assert.equal(confirmations, 2)
    assert.equal(focused, "nv")
    const argv = JSON.parse(await readFile(path.join(dir, "rpc.json"), "utf8"))
    assert.match(argv[3], /File\.php.*"line":2/)
    await click(renderer)
    assert.equal(confirmations, 2, "local opt-in is remembered for this session only")
    session.location.workspaceID = "remote"
    focused = undefined
    await click(renderer)
    assert.match(toast.message, /Remote workspace/)
    assert.equal(focused, undefined)
    // No same-tab label: show the promised actionable error before opening any picker.
    panes[1].label = "editor"
    await writeFile(path.join(dir, "herdr"), `#!${process.execPath}\nconsole.log(${JSON.stringify(JSON.stringify({ result: { panes } }))})`, { mode: 0o700 })
    const before = picks
    await click(renderer)
    assert.match(toast.message, /Neovim pane not found.*Label your Neovim pane "nvim" in this herdr tab/)
    assert.equal(picks, before)
  } finally {
    for (const [key, value] of Object.entries(previous)) {
      if (value === undefined) delete process.env[key]
      else process.env[key] = value
    }
    await new Promise((resolve) => server.close(resolve))
    await rm(registry, { force: true })
    await rm(dir, { recursive: true, force: true })
  }
})
