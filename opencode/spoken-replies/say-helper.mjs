import { spawn } from "node:child_process"
import { createInterface } from "node:readline"
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { fileURLToPath } from "node:url"
import { defaultVoice } from "./say-voices.mjs"

export function sayArgs(config, output) {
  const speed = Number.isFinite(config.speed) ? config.speed : 1
  const args = ["-r", String(Math.round(175 * Math.min(5, Math.max(0.25, speed))))]
  const voice = config.voice
  if (typeof voice === "string" && voice && voice !== defaultVoice && !/^[ab][fm]_/.test(voice))
    args.push("-v", voice)
  return [...args, "-o", output, "--file-format=WAVE", "--data-format=LEI16@24000", "-f", "-"]
}

// Preserve the old silence-trimming and leading-pad settings; use the same
// 24 kHz mono PCM format as the continuous CoreAudio player.
export function prepareWav(wav, config) {
  if (wav.toString("ascii", 0, 4) !== "RIFF" || wav.toString("ascii", 8, 12) !== "WAVE")
    throw new Error("macOS say did not produce a WAV file")
  for (let i = 12; i + 8 <= wav.length;) {
    const size = wav.readUInt32LE(i + 4)
    const start = i + 8
    const end = start + size
    if (end > wav.length) break
    if (wav.toString("ascii", i, i + 4) === "data" && size % 2 === 0) {
      const threshold = Math.max(0, Math.min(1, Number(config.trimSilenceThreshold) || 0)) * 32768
      let first = start
      let last = end
      if (threshold > 0) {
        while (first < last && Math.abs(wav.readInt16LE(first)) <= threshold) first += 2
        while (last > first && Math.abs(wav.readInt16LE(last - 2)) <= threshold) last -= 2
      }
      const pad = 2 * Math.round(24 * Math.max(0, Math.min(1000, Number(config.leadingAudioPadMs) || 0)))
      if (first === start && last === end && pad === 0) return wav
      const result = Buffer.concat([wav.subarray(0, start), Buffer.alloc(pad),
        wav.subarray(first, last), wav.subarray(end)])
      result.writeUInt32LE(result.length - 8, 4)
      result.writeUInt32LE(last - first + pad, i + 4)
      return result
    }
    i = end + (size & 1)
  }
  throw new Error("macOS say produced an unreadable WAV file")
}

export function synthesize(job, file, spawnProcess = spawn) {
  return new Promise((resolve, reject) => {
    const adapter = fileURLToPath(new URL("./say-aqua.py", import.meta.url))
    const child = spawnProcess("/usr/bin/python3", [adapter, ...sayArgs(job.config, file)], {
      stdio: ["pipe", "ignore", "pipe"],
    })
    job.child = child
    let stderr = ""
    child.stderr.setEncoding("utf8")
    child.stderr.on("data", (chunk) => { stderr = (stderr + chunk).slice(-1024) })
    child.once("error", reject)
    child.once("close", (code) => {
      job.child = undefined
      if (job.cancelled || code === 0) resolve()
      else reject(new Error(stderr.trim() || `macOS say exited with status ${code}`))
    })
    child.stdin.on("error", (error) => {
      if (error.code !== "EPIPE") child.kill()
    })
    child.stdin.end(job.text, "utf8")
  })
}

export function createService(send, generateAudio = synthesize) {
  const jobs = new Map()
  let work = Promise.resolve()
  let directory
  let cancelledEpoch = -1
  let sequence = 0
  let disposed = false

  const cancel = (job) => {
    job.cancelled = true
    job.child?.kill()
  }
  async function run(job) {
    const { id, epoch, text, config } = job
    const reply = (type, extra) => send({ type, id, epoch, ...extra })
    let file
    let keep = false
    try {
      if (!job.cancelled) {
        directory ??= await mkdtemp(join(tmpdir(), "opencode-say-"))
        file = join(directory, `${++sequence}.wav`)
        if (!job.cancelled) await generateAudio(job, file)
        if (!job.cancelled) {
          const audio = await readFile(file)
          const prepared = prepareWav(audio, config)
          if (prepared !== audio) await writeFile(file, prepared)
        }
      }
      if (job.cancelled) reply("cancelled")
      else {
        send({ type: "status", status: { device: "macOS say" } })
        reply("segment", { text, file })
        keep = true
        reply("complete")
      }
    } catch (error) {
      if (job.cancelled) reply("cancelled")
      else reply("error", { error: error.message })
    } finally {
      jobs.delete(id)
      if (file && !keep) await rm(file, { force: true }).catch(() => {})
    }
  }
  return {
    handle(message) {
      if (message.type === "generate" && !disposed) {
        const job = { ...message, cancelled: message.epoch <= cancelledEpoch }
        jobs.set(job.id, job)
        work = work.then(() => run(job))
      } else if (message.type === "cancel") {
        if (typeof message.epoch === "number") cancelledEpoch = Math.max(cancelledEpoch, message.epoch)
        for (const job of jobs.values())
          if (job.id === message.id || job.epoch <= cancelledEpoch) cancel(job)
      }
    },
    async dispose() {
      if (disposed) return
      disposed = true
      for (const job of jobs.values()) cancel(job)
      await work
      if (directory) await rm(directory, { force: true, recursive: true })
    },
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const send = (message) => process.stdout.write(JSON.stringify(message) + "\n")
  const service = createService(send)
  const input = createInterface({ input: process.stdin, terminal: false })
  const stop = () => { input.close(); process.stdin.destroy() }
  process.once("SIGTERM", stop)
  process.once("SIGINT", stop)
  try {
    for await (const line of input) {
      if (!line.trim()) continue
      try {
        const message = JSON.parse(line)
        if (message.type === "dispose") break
        service.handle(message)
      } catch (error) {
        send({ type: "error", error: error.message })
      }
    }
  } finally {
    stop()
    await service.dispose()
  }
}
