import fs from "node:fs"
import path from "node:path"
import { createHash } from "node:crypto"
import { fileURLToPath } from "node:url"
import { execFileSync } from "node:child_process"

export const source = path.dirname(fileURLToPath(import.meta.url))
export const digest = (data) => createHash("sha256").update(data).digest("hex")
const upstreamTuiHash = "77c16b8d32ddb3cf4e7c54f563d11722a25f1624f0661c9c2dbc3d9272a8c385"
const upstreamArchiveHash = "eg0vHf1mszd+qCEtRI2Gpq4+CcqZZl1x7uBtUWvmQ0CkbaX/AXJ6PjizIv76Y8HsY/tHmp5JidPN6XLzqYv78A=="
export const localFiles = ["continuous-player.mjs", "say-voices.mjs", "say-helper.mjs", "voice-ready.mjs", "say-aqua.py"]
const voiceListStart = "var VOICE_CHOICES = ["
const voiceListEnd = "function createVoiceSelectionController("
const modelName = ['"onnx-community/Kokoro-82M-v1.0-ONNX"', '"macOS say"']

// Keep the patch reviewable instead of committing a generated 3,000-line bundle.
export const edits = [
  ['import { Plugin } from "@opencode/plugin/tui";',
    'import { Plugin } from "@opencode/plugin/tui";\nimport { ContinuousPlayer as PlayerService } from "./continuous-player.mjs";\nimport { defaultVoice as systemDefaultVoice, systemVoices, isSystemVoice as isSelectableVoice } from "./say-voices.mjs";\nimport { waitForVoiceState } from "./voice-ready.mjs";'],
  ['const result = await voice.getEnabled({}, {\n        location\n      });',
    'const result = await waitForVoiceState(voice, location);'],
  modelName,
  ['voice: "af_heart",', 'voice: systemDefaultVoice,'],
  ['const configured = typeof configuredVoice === "string" && configuredVoice.trim().length > 0;',
    'const configured = isSelectableVoice(configuredVoice?.trim?.());'],
  ['isSelectableVoice(saved.voice) ? saved.voice : defaultVoice;', 'isSelectableVoice(saved.voice) ? saved.voice : systemDefaultVoice;'],
  ['const options = VOICE_CHOICES.map((voice) => ({', 'const options = systemVoices().map((voice) => ({'],
  ['title: `${voice.name} \\u2014 ${voice.gender}${voice.id === current ? " \\xB7 Current" : ""}`,',
    'title: `${voice.name}${voice.id === current ? " · Current" : ""}`,'],
  ['        const voice = VOICE_CHOICES.find((entry) => entry.id === choice.value);\n', ''],
  ['          if (term === "male" || term === "female")\n            return voice?.gender.toLowerCase() === term;\n', ''],
  ['new URL("./voice-helper-process.js", import.meta.url)', 'new URL("./say-helper.mjs", import.meta.url)'],
  ['const { command, args } = resolveHelperServiceLaunch(this.config, helper);',
    'const command = resolveDefaultRuntime(process.execPath, process.env);\n    const args = [helper];'],
  ['pause: "f6",', 'pause: "f8",'],
  ['toggle: "f8"', 'toggle: "f6"'],
  ['    { value: "pause", id: "tts.play-pause", title: "Stop current speech" },',
    '    { value: "pause", id: "tts.play-pause", title: "Pause or resume current speech" },\n    { value: "stop", id: "tts.stop", title: "Stop current speech" },'],
  ['      pause: async () => {\n        await commands.stopPlayback(() => streaming.stopCurrentMessages());\n      },',
    `      pause: () => {
        const paused = playback.togglePlaybackPause();
        if (paused !== undefined) api.ui.toast.show({ variant: "info", message: paused ? "Speech paused" : "Speech resumed" });
      },
      stop: async () => {
        await commands.stopPlayback(() => streaming.stopCurrentMessages());
      },`],
  ['        id: "tts.play-pause",\n        title: "Stop current speech",',
    '        id: "tts.play-pause",\n        title: "Pause or resume current speech",'],
  ['        run: voiceActions.pause\n      }, {',
    '        run: voiceActions.pause\n      }, {\n        id: "tts.stop",\n        title: "Stop current speech",\n        group: "Voice",\n        palette: true,\n        run: voiceActions.stop\n      }, {'],
  ['bindings: ["tts.history", "tts.play-pause", "tts.latest",',
    'bindings: ["tts.history", "tts.play-pause", "tts.stop", "tts.latest",'],
  ['  async stopPlayback(stopCurrentMessages) {\n    if (!this.playback.isBusy())',
    '  async stopPlayback(stopCurrentMessages) {\n    if (!this.playback.isBusy() && !this.playback.playbackPaused)'],
  ["class PlayerService {", "class LegacyPlayerService {"],
  ["var READY_AUDIO_BUFFER = 1;", "var READY_AUDIO_BUFFER = 3;"],
  ["  enqueuePreparedChunk(text, pauseMs, source, trace) {",
    "  enqueuePreparedChunk(text, pauseMs, source, trace) {\n    this.player.warmup();"],
  ["  pause() {\n    const requeued = this.collectBufferedSourceItems();",
    `  get playbackPaused() {
    return this.player.paused;
  }
  togglePlaybackPause() {
    if (!this.state.snapshot().enabled || (!this.isBusy() && !this.playbackPaused)) return;
    this.player.setPaused(!this.playbackPaused);
    return this.playbackPaused;
  }
  pause() {
    this.player.reset();
    const requeued = this.collectBufferedSourceItems();`],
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
  const from = text.indexOf(voiceListStart)
  const to = text.indexOf(voiceListEnd)
  if (from < 0 || to <= from) throw new Error("Speech patch anchor changed: voice list")
  text = text.slice(0, from) + text.slice(to)
  for (const [before, after] of edits) {
    if (text.split(before).length !== 2) throw new Error(`Speech patch anchor changed: ${before}`)
    text = text.replace(before, after)
  }
  return text
}

export function build(target, archive) {
  if (createHash("sha512").update(fs.readFileSync(archive)).digest("base64") !== upstreamArchiveHash)
    throw new Error("Pinned upstream speech archive integrity mismatch")
  const read = (file) => execFileSync("tar", ["-xOf", archive, `package/${file}`])
  const tui = read("dist/tui-plugin.js").toString("utf8")
  if (digest(tui) !== upstreamTuiHash) throw new Error("Pinned speech bundle hash changed")
  fs.mkdirSync(path.join(target, "dist"), { recursive: true })
  fs.writeFileSync(path.join(target, "dist/tui-plugin.js"), patchTui(tui))
  const server = read("dist/server-plugin.js").toString("utf8")
    .replace(...modelName).replace('voice: "af_heart",', 'voice: "System default",')
  fs.writeFileSync(path.join(target, "dist/server-plugin.js"), server)
  fs.writeFileSync(path.join(target, "LICENSE"), read("LICENSE"))
  for (const file of localFiles)
    fs.copyFileSync(path.join(source, file), path.join(target, "dist", file))
  fs.mkdirSync(path.join(target, "bin"), { recursive: true })
  fs.copyFileSync(path.join(source, "coreaudio-player.swift"), path.join(target, "bin/coreaudio-player.swift"))
}

export function stamp(target) {
  return {
    source: digest(fs.readFileSync(path.join(source, "coreaudio-player.swift"))),
    binary: digest(fs.readFileSync(path.join(target, "bin/coreaudio-player"))),
    arch: process.arch,
    patch: digest(fs.readFileSync(fileURLToPath(import.meta.url))),
    tui: digest(fs.readFileSync(path.join(target, "dist/tui-plugin.js"))),
    server: digest(fs.readFileSync(path.join(target, "dist/server-plugin.js"))),
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [mode, target, archive] = process.argv.slice(2)
  if (mode === "build") build(target, archive)
  else if (mode === "stamp")
    fs.writeFileSync(path.join(target, "bin/build.json"), JSON.stringify(stamp(target)))
  else throw new Error("Usage: node build.mjs build TARGET ARCHIVE | stamp TARGET")
}
