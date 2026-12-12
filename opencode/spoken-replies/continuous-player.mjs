import { spawn } from "node:child_process"
import { createInterface } from "node:readline"
import { fileURLToPath } from "node:url"

const executable = fileURLToPath(new URL("../bin/coreaudio-player", import.meta.url))

export class ContinuousPlayer {
  constructor(config, logger, timers, onBackend, { spawnProcess = spawn } = {}) {
    this.logger = logger
    this.onBackend = onBackend
    this.entries = new Map()
    this.serial = 0
    this.paused = false
    this.spawnProcess = spawnProcess
  }

  warmup() {
    this.ensure().catch((error) => this.logger.warn("CoreAudio warmup failed", { error: String(error) }))
  }

  ensure() {
    clearTimeout(this.idle)
    if (this.child) return this.ready
    const child = this.spawnProcess(executable, [], { stdio: ["pipe", "pipe", "pipe"] })
    this.child = child
    this.ready = new Promise((resolve, reject) => {
      this.readyResolve = resolve
      this.readyReject = reject
    })
    this.ready.catch(() => {})
    const lines = createInterface({ input: child.stdout })
    child.stdin.on("error", () => {})
    if (this.paused) child.stdin.write('{"type":"transport","paused":true}\n')
    let stderr = ""
    child.stderr.on("data", (data) => { stderr = `${stderr}${data}`.slice(-2000) })
    const failed = (error) => {
      if (this.child !== child) return
      this.child = undefined
      this.readyReject?.(error)
      for (const entry of this.entries.values()) entry.reject(error)
      this.entries.clear()
    }
    child.once("error", failed)
    child.once("exit", (code, signal) => failed(new Error(`CoreAudio exited: ${code ?? signal}; ${stderr}`)))
    lines.on("line", (line) => {
      if (this.child !== child) return
      let message
      try { message = JSON.parse(line) } catch { return }
      if (message.type === "ready") {
        this.onBackend("coreaudio-continuous")
        this.readyResolve()
        if (this.entries.size === 0) this.idle = setTimeout(() => this.reset(true), 30000)
      }
      const entry = [...this.entries.values()].find((item) => item.id === message.id)
      if (message.type === "done" && entry) {
        entry.done = true
        entry.resolve()
        this.logger.info("continuous audio complete", { id: entry.id, queuedAhead: message.queuedAhead })
      }
      if (message.type === "error") {
        const error = new Error(message.error)
        if (entry) entry.reject(error)
        else failed(error)
      }
    })
    return this.ready
  }

  async prepareFile(file, valid = () => true) {
    return this.prepare(file, { file }, valid)
  }

  async preparePause(item, durationMs, valid = () => true) {
    item.continuousPauseKey ??= `pause:${item.epoch}:${item.id}`
    return this.prepare(item.continuousPauseKey, { pauseMs: durationMs }, valid)
  }

  async prepare(key, request, valid = () => true) {
    if (!valid()) return
    if (this.entries.has(key)) return
    await this.ensure()
    clearTimeout(this.idle)
    if (!valid() || !this.child) return
    if (this.entries.has(key)) return
    const child = this.child
    const entry = { id: ++this.serial, child }
    entry.promise = new Promise((resolve, reject) => {
      entry.resolve = resolve
      entry.reject = reject
    })
    entry.promise.catch(() => {})
    this.entries.set(key, entry)
    child.stdin.write(JSON.stringify({ id: entry.id, ...request }) + "\n")
  }

  async playFile(file, current) {
    await this.prepareFile(file, () => !current.interrupted)
    await this.waitFor(file, current)
  }

  async playPause(item, current) {
    await this.waitFor(item.continuousPauseKey, current)
  }

  async waitFor(key, current) {
    const entry = this.entries.get(key)
    if (!entry) return
    current.child = entry.child
    await entry.promise
    if (this.entries.get(key) === entry) this.entries.delete(key)
    if (this.entries.size === 0) {
      // Keep the device warm during the reply; release it while truly idle.
      this.idle = setTimeout(() => this.reset(true), 30000)
    }
  }

  setPaused(paused) {
    if (this.paused === paused) return
    this.paused = paused
    this.child?.stdin.write(JSON.stringify({ type: "transport", paused }) + "\n")
  }

  reset(preservePause = false) {
    clearTimeout(this.idle)
    if (!preservePause) this.paused = false
    const child = this.child
    this.child = undefined
    this.readyReject?.(new Error("Playback cancelled"))
    for (const entry of this.entries.values()) entry.resolve()
    this.entries.clear()
    child?.kill("SIGTERM")
  }

  stopChild() { this.reset() }
  dispose() { this.reset() }
}
