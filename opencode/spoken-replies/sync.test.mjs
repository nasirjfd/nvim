import assert from "node:assert/strict"
import { test } from "node:test"
import fs from "node:fs"
import os from "node:os"
import path from "node:path"
import { fileURLToPath } from "node:url"
import { spawnSync } from "node:child_process"
import { EventEmitter } from "node:events"
import { PassThrough, Writable } from "node:stream"
import { mergeConfig, options, packagePath } from "./manage.mjs"
import { patchTui, edits, build } from "./build.mjs"
import { ContinuousPlayer } from "./continuous-player.mjs"
import { parseVoices } from "./say-voices.mjs"
import { waitForVoiceState } from "./voice-ready.mjs"
import { registerCommands } from "../spoken-replies-commands/commands.mjs"

test("speech sync preserves models, agents, unrelated plugins and custom options", () => {
  const original = {
    model: "keep-model",
    agents: { build: { system: "keep-instructions" }, custom: { mode: "primary" } },
    providers: { example: { apiKey: "placeholder-not-a-real-key" } },
    plugins: [
      "other-plugin",
      { package: "@scotteza/opencode-spoken-replies@1.0.10",
        options: { voice: "am_adam", speed: 1.2, normalPauseMs: 999 } },
      packagePath,
      { package: "another-plugin", options: { keep: true } },
    ],
  }
  const before = structuredClone(original)
  const result = mergeConfig(original, "/config/local-packages/spoken-replies-continuous")
  assert.deepEqual(original, before, "merge mutated its input")
  assert.deepEqual(result.agents, before.agents)
  assert.deepEqual(result.providers, before.providers)
  assert.equal(result.model, before.model)
  assert.deepEqual(result.plugins, [
    "other-plugin",
    { package: packagePath, options: { voice: "am_adam", speed: 1.2, ...options } },
    before.plugins[3],
  ])
  assert.deepEqual(mergeConfig(result, "/unused"), result)
  assert.deepEqual(mergeConfig({}, "/unused").plugins, [{ package: packagePath, options }])
  assert.throws(() => mergeConfig({ plugins: "bad" }), /array/)
})

test("reload waits for the voice RPC instead of silently removing all speech shortcuts", async () => {
  const location = { directory: "/project" }
  let calls = 0
  let waits = 0
  const voice = {
    async getEnabled(input, scope) {
      assert.deepEqual(input, {})
      assert.deepEqual(scope, { location })
      if (++calls < 3) throw { name: "RpcError", message: "RPC not registered" }
      return { enabled: false }
    },
  }
  assert.deepEqual(await waitForVoiceState(voice, location, {
    sleep: async () => { waits++ },
  }), { enabled: false })
  assert.equal(calls, 3)
  assert.equal(waits, 2)
  const permanent = new Error("unavailable")
  await assert.rejects(waitForVoiceState({
    getEnabled: async () => { throw permanent },
  }, location, { attempts: 2, sleep: async () => {} }), (error) => error === permanent)
})

test("config writes are idempotent, preserve permissions and refuse invalid JSON/JSONC", (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "opencode-speech-sync-"))
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }))
  const base = path.join(dir, "opencode")
  fs.mkdirSync(base)
  const config = path.join(base, "opencode.json")
  const script = fileURLToPath(new URL("./manage.mjs", import.meta.url))
  const run = () => spawnSync(process.execPath, [script, "configure"], {
    env: { ...process.env, XDG_CONFIG_HOME: dir }, encoding: "utf8",
  })
  fs.writeFileSync(config, '{"model":"keep","plugins":["other"]}', { mode: 0o640 })
  assert.equal(run().status, 0)
  assert.equal(fs.statSync(config).mode & 0o777, 0o640)
  const before = fs.readFileSync(config, "utf8")
  const mtime = fs.statSync(config).mtimeMs
  assert.equal(run().status, 0)
  assert.equal(fs.readFileSync(config, "utf8"), before)
  assert.equal(fs.statSync(config).mtimeMs, mtime, "idempotent sync rewrote config")
  fs.writeFileSync(config, "invalid-SECRET-sentinel")
  const failed = run()
  assert.equal(failed.status, 1)
  assert.doesNotMatch(failed.stderr, /SECRET/)
  assert.equal(fs.readFileSync(config, "utf8"), "invalid-SECRET-sentinel")
  fs.writeFileSync(config, before)
  fs.writeFileSync(path.join(base, "opencode.jsonc"), "// keep my comments\n{}")
  assert.equal(run().status, 1)
  assert.equal(fs.readFileSync(config, "utf8"), before)
})

test("continuous playback patch checks every anchor and refuses unexpected upstream", () => {
  const fixture = `var VOICE_CHOICES = ["old voice"];\nfunction createVoiceSelectionController(\n${
    edits.map(([before]) => before).join("\n")
  }`
  const patched = patchTui(fixture)
  for (const [, after] of edits) assert.ok(patched.includes(after), after)
  assert.doesNotMatch(patched, /old voice|af_heart|voice\.gender/)
  assert.throws(() => patchTui(patched), /anchor changed/)
  assert.throws(() => patchTui("unrecognized upstream"), /anchor changed/)
})

test("macOS voice choices preserve names and locales and always include the system default", () => {
  assert.deepEqual(parseVoices(
    "Flo (Grandma)         en_US    # Hi\nAmélie              fr_CA    # Allô\ninvalid\n",
  ), [
    { id: "System default", name: "System default", accent: "macOS" },
    { id: "Flo (Grandma)", name: "Flo (Grandma)", accent: "en_US" },
    { id: "Amélie", name: "Amélie", accent: "fr_CA" },
  ])
})

test("speech installs only runtime UI dependencies and rejects unpinned upstream archives", () => {
  const lock = JSON.parse(fs.readFileSync(new URL("./package-lock.json", import.meta.url)))
  for (const name of Object.keys(lock.packages))
    assert.doesNotMatch(name, /(?:kokoro|onnxruntime|@huggingface\/transformers|@scotteza\/opencode-spoken-replies)/)
  const fixture = fileURLToPath(new URL("./options.json", import.meta.url))
  assert.throws(() => build("unused", fixture), /archive integrity mismatch/)
})

test("speech slash commands enable/disable the right location and stop rather than pause", async () => {
  let layer
  const changes = [], dispatched = []
  registerCommands({
    location: "/project",
    keymap: { layer: (fn) => { layer = fn() }, dispatch: (id) => dispatched.push(id) },
    ui: { toast: { show: () => {} } },
  }, {
    setEnabled: async (state, scope) => changes.push([state, scope]),
  })
  assert.deepEqual(layer.commands.map((c) => c.slash.name), ["tts-on", "tts-off", "tts-stop"])
  await layer.commands[0].run()
  await layer.commands[1].run()
  layer.commands[2].run()
  assert.deepEqual(changes, [
    [{ enabled: true }, { location: "/project" }],
    [{ enabled: false }, { location: "/project" }],
  ])
  assert.deepEqual(dispatched, ["tts.stop"])
})

test("continuous playback reuses one process and releases queued work on disposal", async (t) => {
  const requests = []
  const child = new EventEmitter()
  child.stdout = new PassThrough()
  child.stderr = new PassThrough()
  child.stdin = new Writable({
    write(data, _encoding, callback) { requests.push(JSON.parse(data)); callback() },
  })
  let spawns = 0, killed = 0
  child.kill = () => { killed++; return true }
  const player = new ContinuousPlayer({}, { info() {}, warn() {} }, {}, () => {}, {
    spawnProcess: () => {
      spawns++
      queueMicrotask(() => child.stdout.write('{"type":"ready"}\n'))
      return child
    },
  })
  t.after(() => {
    player.dispose()
    child.stdout.destroy()
    child.stderr.destroy()
    child.stdin.destroy()
  })
  await player.prepareFile("/one.wav")
  await player.prepareFile("/two.wav")
  assert.equal(spawns, 1)
  assert.equal(requests.length, 2)
  const current = {}
  const done = player.waitFor("/one.wav", current)
  child.stdout.write(JSON.stringify({ type: "done", id: requests[0].id }) + "\n")
  await done
  assert.equal(player.entries.size, 1)
  player.dispose()
  assert.equal(killed, 1)
  assert.equal(player.entries.size, 0)
  assert.equal(player.child, undefined)
})

test("pause and resume preserve the current audio and queue, while stop clears them", async (t) => {
  const requests = []
  const child = new EventEmitter()
  child.stdout = new PassThrough()
  child.stderr = new PassThrough()
  child.stdin = new Writable({
    write(data, _encoding, callback) { requests.push(JSON.parse(data)); callback() },
  })
  let killed = 0
  child.kill = () => { killed++ }
  const player = new ContinuousPlayer({}, { info() {}, warn() {} }, {}, () => {}, {
    spawnProcess: () => {
      queueMicrotask(() => child.stdout.write('{"type":"ready"}\n'))
      return child
    },
  })
  t.after(() => {
    player.dispose()
    child.stdout.destroy()
    child.stderr.destroy()
    child.stdin.destroy()
  })
  player.setPaused(true) // Even when speech has not reached CoreAudio yet.
  await player.prepareFile("/current.wav")
  await player.prepareFile("/next.wav")
  const current = player.entries.get("/current.wav")
  const done = player.waitFor("/current.wav", {})
  player.setPaused(false)
  assert.deepEqual(requests, [
    { type: "transport", paused: true },
    { id: current.id, file: "/current.wav" },
    { id: current.id + 1, file: "/next.wav" },
    { type: "transport", paused: false },
  ])
  assert.equal(player.entries.get("/current.wav"), current)
  assert.equal(player.entries.size, 2)
  assert.equal(killed, 0)
  player.setPaused(true)
  player.reset()
  await done
  assert.equal(player.paused, false)
  assert.equal(player.entries.size, 0)
  assert.equal(killed, 1)
})
