import fs from "node:fs"
import path from "node:path"
import { createHash } from "node:crypto"
import { fileURLToPath } from "node:url"

export const source = path.dirname(fileURLToPath(import.meta.url))
export const digest = (data) => createHash("sha256").update(data).digest("hex")
const upstreamTuiHash = "77c16b8d32ddb3cf4e7c54f563d11722a25f1624f0661c9c2dbc3d9272a8c385"

// Keep the patch reviewable instead of committing a generated 3,000-line bundle.
export const edits = [
  ['import { Plugin } from "@opencode/plugin/tui";',
    'import { Plugin } from "@opencode/plugin/tui";\nimport { ContinuousPlayer as PlayerService } from "./continuous-player.mjs";'],
  ["class PlayerService {", "class LegacyPlayerService {"],
  ["var READY_AUDIO_BUFFER = 1;", "var READY_AUDIO_BUFFER = 3;"],
  ["  enqueuePreparedChunk(text, pauseMs, source, trace) {",
    "  enqueuePreparedChunk(text, pauseMs, source, trace) {\n    this.player.warmup();"],
  ["  pause() {\n    const requeued = this.collectBufferedSourceItems();",
    "  pause() {\n    this.player.reset();\n    const requeued = this.collectBufferedSourceItems();"],
  ["  async reset(requeueCurrent) {\n    const requeued",
    "  async reset(requeueCurrent) {\n    this.player.reset();\n    const requeued"],
  ["    this.disposed = true;\n    await this.reset(false);",
    "    this.disposed = true;\n    this.player.dispose();\n    await this.reset(false);"],
  ["            this.enqueueReadyAudio(this.queue.createPauseReadyAudioItem(item));",
    "            const pause = this.queue.createPauseReadyAudioItem(item);\n            await this.player.preparePause(pause, scalePauseForSpeed(item.pauseMs, this.config.speed), () => !this.isStale(item) && !current.interrupted);\n            this.enqueueReadyAudio(pause);"],
  ["          if (item.durationMs > 0)\n            await this.timers.sleep(scalePauseForSpeed(item.durationMs, this.config.speed));",
    "          await this.player.playPause(item, current);"],
  ["    return ready;\n  }\n  async discardReadyAudio(items) {",
    "    // Schedule ahead of playback, not after the previous file exits.\n    // CoreAudio joins scheduled files on the same output stream.\n    await this.player.prepareFile(generated.file, () => !this.isStale(sourceItem) && !this.state.snapshot().paused);\n    return ready;\n  }\n  async discardReadyAudio(items) {"],
]

export function patchTui(text) {
  for (const [before, after] of edits) {
    if (text.split(before).length !== 2) throw new Error(`Speech patch anchor changed: ${before}`)
    text = text.replace(before, after)
  }
  return text
}

export function upstream(target) {
  const dir = path.join(target, "node_modules/@scotteza/opencode-spoken-replies")
  if (JSON.parse(fs.readFileSync(path.join(dir, "package.json"))).version !== "1.0.10")
    throw new Error("Expected Spoken Replies 1.0.10")
  const tui = fs.readFileSync(path.join(dir, "dist/tui-plugin.js"), "utf8")
  if (digest(tui) !== upstreamTuiHash) throw new Error("Pinned speech bundle hash changed")
  return { dir, tui: patchTui(tui) }
}

export function build(target) {
  const { dir, tui } = upstream(target)
  fs.cpSync(path.join(dir, "dist"), path.join(target, "dist"), { recursive: true })
  fs.copyFileSync(path.join(dir, "LICENSE"), path.join(target, "LICENSE"))
  fs.writeFileSync(path.join(target, "dist/tui-plugin.js"), tui)
  fs.copyFileSync(path.join(source, "continuous-player.mjs"), path.join(target, "dist/continuous-player.mjs"))
  fs.mkdirSync(path.join(target, "bin"), { recursive: true })
  fs.copyFileSync(path.join(source, "coreaudio-player.swift"), path.join(target, "bin/coreaudio-player.swift"))
}

export function stamp(target) {
  return {
    source: digest(fs.readFileSync(path.join(source, "coreaudio-player.swift"))),
    binary: digest(fs.readFileSync(path.join(target, "bin/coreaudio-player"))),
    arch: process.arch,
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [mode, target] = process.argv.slice(2)
  if (mode === "build") build(target)
  else if (mode === "stamp")
    fs.writeFileSync(path.join(target, "bin/build.json"), JSON.stringify(stamp(target)))
  else throw new Error("Usage: node build.mjs build|stamp TARGET")
}
