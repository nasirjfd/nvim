import Foundation
import AVFoundation

// One CoreAudio stream, with multiple files scheduled sample-contiguously.
let engine = AVAudioEngine()
let player = AVAudioPlayerNode()
let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
engine.attach(player)
engine.connect(player, to: engine.mainMixerNode, format: format)
let state = DispatchQueue(label: "opencode.speech")
var queued = 0
var paused = false
var startPending = false
var files: [Int: Any] = [:]
let outputLock = NSLock()

func emit(_ data: [String: Any]) {
    outputLock.lock()
    defer { outputLock.unlock() }
    if let encoded = try? JSONSerialization.data(withJSONObject: data) {
        FileHandle.standardOutput.write(encoded)
        FileHandle.standardOutput.write(Data([10]))
    }
}

do {
    try engine.start()
    emit(["type": "ready"])
    while let line = readLine() {
        guard let data = line.data(using: .utf8),
              let request = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
        state.sync {
            if request["type"] as? String == "transport", let next = request["paused"] as? Bool {
                paused = next
                if paused {
                    player.pause()
                } else if queued > 0 && !player.isPlaying {
                    player.play()
                }
                emit(["type": "transport", "paused": paused])
                return
            }
            guard let id = request["id"] as? Int else { return }
            do {
                let finished: AVAudioNodeCompletionHandler = {
                    state.async {
                        queued -= 1
                        files.removeValue(forKey: id)
                        emit(["type": "done", "id": id, "queuedAhead": queued])
                        if queued == 0 { player.pause() }
                    }
                }
                if let path = request["file"] as? String {
                    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
                    guard file.processingFormat.sampleRate == 24000,
                          file.processingFormat.channelCount == 1 else {
                        throw NSError(domain: "Speech", code: 1, userInfo: [NSLocalizedDescriptionKey: "Expected 24 kHz mono audio"])
                    }
                    files[id] = file
                    queued += 1
                    player.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { _ in finished() }
                } else if let milliseconds = request["pauseMs"] as? Double, milliseconds > 0, milliseconds <= 10000 {
                    let frames = AVAudioFrameCount((milliseconds * 24).rounded())
                    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(1, frames))!
                    buffer.frameLength = max(1, frames)
                    buffer.floatChannelData![0].initialize(repeating: 0, count: Int(buffer.frameLength))
                    files[id] = buffer
                    queued += 1
                    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in finished() }
                } else {
                    throw NSError(domain: "Speech", code: 2, userInfo: [NSLocalizedDescriptionKey: "Expected an audio file or a positive pause duration"])
                }
                emit(["type": "queued", "id": id, "buffered": queued])
                if !paused && !player.isPlaying && !startPending {
                    // A short, bounded pre-roll lets generation get ahead.
                    // This does not wait for a larger amount of reply text.
                    startPending = true
                    state.asyncAfter(deadline: .now() + 0.2) {
                        startPending = false
                        if !paused && queued > 0 && !player.isPlaying { player.play() }
                    }
                }
            } catch {
                emit(["type": "error", "id": id, "error": error.localizedDescription])
            }
        }
    }
    player.stop()
    engine.stop()
} catch {
    emit(["type": "error", "error": error.localizedDescription])
    exit(1)
}
