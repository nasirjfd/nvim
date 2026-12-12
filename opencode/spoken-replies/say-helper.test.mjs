import assert from "node:assert/strict"
import { once } from "node:events"
import { access, readFile, writeFile } from "node:fs/promises"
import { EventEmitter } from "node:events"
import { test } from "node:test"
import { createService, prepareWav, sayArgs, synthesize } from "./say-helper.mjs"

function wav(samples) {
  const file = Buffer.alloc(44 + samples.length * 2)
  file.write("RIFF")
  file.writeUInt32LE(file.length - 8, 4)
  file.write("WAVEfmt ", 8)
  file.writeUInt32LE(16, 16)
  file.writeUInt16LE(1, 20)
  file.writeUInt16LE(1, 22)
  file.writeUInt32LE(24000, 24)
  file.write("data", 36)
  file.writeUInt32LE(samples.length * 2, 40)
  samples.forEach((value, i) => file.writeInt16LE(value, 44 + 2 * i))
  return file
}

test("native renderer applies speed, installed voice, and CoreAudio output format", () => {
  assert.deepEqual(sayArgs({ voice: "Amélie", speed: 2 }, "out.wav"), [
    "-r", "350", "-v", "Amélie", "-o", "out.wav",
    "--file-format=WAVE", "--data-format=LEI16@24000", "-f", "-",
  ])
  for (const voice of ["System default", "af_heart", "bm_george"])
    assert.deepEqual(sayArgs({ voice }, "out.wav").slice(0, 3), ["-r", "175", "-o"])
  const prepared = prepareWav(wav([0, 1234, 0]), { trimSilenceThreshold: 0.01, leadingAudioPadMs: 1 })
  assert.equal(prepared.readUInt32LE(40), 50)
  assert.equal(prepared.readInt16LE(44 + 48), 1234)
})

test("requests preserve order, cancel stale and running work, and clean audio on dispose", async () => {
  const emitter = new EventEmitter()
  const events = []
  let killed = 0
  const service = createService((event) => {
    events.push(event)
    emitter.emit(event.type, event)
  }, async (job, file) => {
    if (job.id === 2) {
      await new Promise((resolve) => {
        job.child = { kill() { killed++; resolve() } }
        emitter.emit("running")
      })
    }
    await writeFile(file, wav([5]))
  })
  const request = (id, epoch) => ({ type: "generate", id, epoch, text: "hello", config: {} })
  try {
    service.handle({ type: "cancel", epoch: 0 })
    service.handle(request(1, 0))
    const start = once(emitter, "running")
    service.handle(request(2, 1))
    await start
    service.handle({ type: "cancel", id: 2 })
    const output = once(emitter, "complete")
    service.handle(request(3, 2))
    await output
    assert.equal(killed, 1)
    assert.deepEqual(events.filter((e) => e.type === "cancelled").map((e) => e.id), [1, 2])
    const [segment] = events.filter((event) => event.type === "segment")
    assert.equal(segment.id, 3)
    assert.equal(segment.text, "hello")
    assert.deepEqual(await readFile(segment.file), wav([5]))
    await service.dispose()
    await assert.rejects(access(segment.file), { code: "ENOENT" })
  } finally {
    await service.dispose()
  }
})

test("macOS say produces real 24 kHz mono WAV segments", { skip: process.platform !== "darwin" }, async () => {
  const emitter = new EventEmitter()
  const service = createService((result) => {
    emitter.emit(result.type, result.type === "error" ? new Error(result.error) : result)
  }, synthesize)
  try {
    const result = once(emitter, "segment")
    service.handle({ type: "generate", id: 1, epoch: 1, text: "Speech test.", config: { speed: 2 } })
    const [event] = await result
    const file = await readFile(event.file)
    assert.equal(file.readUInt16LE(22), 1)
    assert.equal(file.readUInt32LE(24), 24000)
    assert.ok(file.length > 1000)
  } finally {
    await service.dispose()
  }
})
