import Foundation
import AVFoundation
import AppKit

/// Motor sonoro do Error Gun:
/// - Usa por padrão o modelo físico `05` seco (mola dispersiva de aço, sem excesso de ecos).
/// - Suporta carregar um ficheiro de som personalizado (`.wav` / `.aiff` / `.mp3` / `.caf`) para o disparo.
@MainActor
final class ErrorSoundEngine {
    static let shared = ErrorSoundEngine()

    private let engine = AVAudioEngine()
    private var players: [AVAudioPlayerNode] = []
    private var nextPlayerIndex = 0
    private let format: AVAudioFormat
    private var isSetup = false
    private var bufferCache: [String: AVAudioPCMBuffer] = [:]
    private var customSound: NSSound?

    var isMuted: Bool = false
    private(set) var customSoundName: String?

    private init() {
        self.format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        if let saved = UserDefaults.standard.string(forKey: "eg.customSoundPath"),
           FileManager.default.fileExists(atPath: saved) {
            loadCustomSound(url: URL(fileURLWithPath: saved), persist: false)
        }
    }

    func loadCustomSound(url: URL, persist: Bool = true) {
        if let s = NSSound(contentsOf: url, byReference: true) {
            customSound = s
            customSoundName = url.lastPathComponent
            if persist {
                UserDefaults.standard.set(url.path, forKey: "eg.customSoundPath")
            }
        }
    }

    func clearCustomSound() {
        customSound = nil
        customSoundName = nil
        UserDefaults.standard.removeObject(forKey: "eg.customSoundPath")
    }

    private func ensureStarted() {
        if !isSetup {
            for _ in 0..<4 {
                let p = AVAudioPlayerNode()
                engine.attach(p)
                engine.connect(p, to: engine.mainMixerNode, format: format)
                players.append(p)
            }
            engine.mainMixerNode.outputVolume = 0.88
            isSetup = true
        }
        if !engine.isRunning { try? engine.start() }
        for p in players where !p.isPlaying { p.play() }
    }

    private func playCached(_ key: String, build: () -> AVAudioPCMBuffer) {
        guard !isMuted else { return }
        ensureStarted()
        let buffer = bufferCache[key] ?? {
            let b = build()
            bufferCache[key] = b
            return b
        }()
        let player = players[nextPlayerIndex]
        nextPlayerIndex = (nextPlayerIndex + 1) % players.count
        player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
    }

    func playArm() { playCached("arm") { Self.makeArmBuffer(format: self.format) } }
    func playHolster() { playCached("holster") { Self.makeHolsterBuffer(format: self.format) } }
    func playPowerClick(intensity: ErrorIntensity) {
        playCached("click-\(intensity.rawValue)") { Self.makePowerClickBuffer(intensity: intensity, format: self.format) }
    }
    func playMiss() { playCached("miss") { Self.makeMissBuffer(format: self.format) } }
    func playTargetLock() { playCached("lock") { Self.makeTargetLockBuffer(format: self.format) } }

    func playZap(intensity: ErrorIntensity) {
        guard !isMuted else { return }
        if let customSound {
            customSound.stop()
            customSound.play()
            return
        }
        playCached("zap-\(intensity.rawValue)") { Self.makeZapBuffer(intensity: intensity, format: self.format) }
    }

    // MARK: - Síntese Pura

    nonisolated static func makeArmBuffer(format: AVAudioFormat) -> AVAudioPCMBuffer {
        let sr = format.sampleRate
        let duration = 0.24
        let count = Int(sr * duration)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        guard let ch = buffer.floatChannelData?[0] else { return buffer }

        var phase = 0.0
        var seed: UInt32 = 0x1357_9BDF
        for i in 0..<count {
            let t = Double(i) / sr
            let p = t / duration
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = (Double(seed >> 8) / Double(1 << 23) - 1.0)
            let click = noise * exp(-t * 360.0) * 0.42
            let freq = (320.0 + 1_320.0 * pow(p, 1.25)) * (1.0 + 0.06 * sin(2 * .pi * 30.0 * t))
            phase += 2 * .pi * freq / sr
            let tone = tanh(2.2 * sin(phase)) / tanh(2.2)
            let env = min(1.0, t / 0.01) * pow(max(0.0, 1.0 - p), 0.55)
            ch[i] = Float(max(-0.96, min(0.96, tone * env * 0.45 + click)))
        }
        return buffer
    }

    nonisolated static func makeHolsterBuffer(format: AVAudioFormat) -> AVAudioPCMBuffer {
        let sr = format.sampleRate
        let duration = 0.18
        let count = Int(sr * duration)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        guard let ch = buffer.floatChannelData?[0] else { return buffer }

        var phase = 0.0
        for i in 0..<count {
            let t = Double(i) / sr
            let p = t / duration
            let freq = 1_160.0 * pow(210.0 / 1_160.0, pow(p, 0.85))
            phase += 2 * .pi * freq / sr
            let env = min(1.0, t / 0.004) * exp(-t * 16.0)
            ch[i] = Float(sin(phase) * env * 0.38)
        }
        return buffer
    }

    nonisolated static func makePowerClickBuffer(intensity: ErrorIntensity, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let sr = format.sampleRate
        let duration = 0.055
        let count = Int(sr * duration)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        guard let ch = buffer.floatChannelData?[0] else { return buffer }

        let freq = 680.0 * intensity.sonicPitchMultiplier
        var seed: UInt32 = 0x9E37_79B9
        for i in 0..<count {
            let t = Double(i) / sr
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = (Double(seed >> 8) / Double(1 << 23) - 1.0)
            let detent = noise * exp(-t * 480.0) * 0.40
            let ping = (sin(2 * .pi * freq * t) + 0.32 * sin(2 * .pi * freq * 2.0 * t)) * exp(-t * 82.0) * 0.34
            ch[i] = Float(max(-0.96, min(0.96, detent + ping)))
        }
        return buffer
    }

    nonisolated static func makeZapBuffer(intensity: ErrorIntensity, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let sr = format.sampleRate
        let duration = 0.44
        let count = Int(sr * duration)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        guard let ch = buffer.floatChannelData?[0] else { return buffer }

        let mult = intensity.sonicPitchMultiplier
        var exc = [Double](repeating: 0.0, count: count)
        let excLen = min(count, Int(0.085 * sr))
        var ph = 0.0
        var seed: UInt32 = 0x51A3_7C11
        for k in 0..<excLen {
            let t = Double(k) / sr
            let f = (380.0 + 1_950.0 * exp(-t * 48.0)) * mult
            ph += 2.0 * .pi * f / sr
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let click = (Double(seed >> 8) / Double(1 << 23) - 1.0) * exp(-t * 320.0) * 0.90
            let pluck = sin(ph) * exp(-t * 28.0) * 0.85
            exc[k] = click + pluck
        }

        var dispersed = exc
        let coeff = 0.79
        for _ in 0..<40 {
            var x1 = 0.0, y1 = 0.0
            for i in 0..<count {
                let x = dispersed[i]
                let y = coeff * x + x1 - coeff * y1
                x1 = x; y1 = y
                dispersed[i] = y
            }
        }

        let d1 = Int(0.112 * sr)
        var out = [Double](repeating: 0.0, count: count)
        var lp = 0.0
        for i in 0..<count {
            let t = Double(i) / sr
            var v = dispersed[i] * 0.94 + exc[i] * 0.24
            if i >= d1 { v += out[i - d1] * 0.18 }
            lp = lp + 0.42 * (v - lp)
            let raw = tanh(lp * 1.38)
            let tailDecay = t > 0.18 ? exp(-(t - 0.18) * 11.5) : 1.0
            let endFade = min(1.0, (duration - t) / 0.045)
            out[i] = raw * tailDecay * endFade
            ch[i] = Float(max(-0.96, min(0.96, out[i] * 0.92)))
        }
        return buffer
    }

    nonisolated static func makeMissBuffer(format: AVAudioFormat) -> AVAudioPCMBuffer {
        let sr = format.sampleRate
        let duration = 0.20
        let count = Int(sr * duration)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        guard let ch = buffer.floatChannelData?[0] else { return buffer }

        var phase = 0.0
        for i in 0..<count {
            let t = Double(i) / sr
            phase += 2 * .pi * (250.0 * exp(-5.0 * t) + 92.0) / sr
            let pA = exp(-t * 36.0) * min(1.0, t / 0.003)
            let t2 = max(0.0, t - 0.08)
            let pB = t >= 0.08 ? exp(-t2 * 34.0) * 0.72 : 0.0
            ch[i] = Float((tanh(2.5 * sin(phase)) / tanh(2.5)) * (pA + pB) * 0.48)
        }
        return buffer
    }

    nonisolated static func makeTargetLockBuffer(format: AVAudioFormat) -> AVAudioPCMBuffer {
        let sr = format.sampleRate
        let duration = 0.09
        let count = Int(sr * duration)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        guard let ch = buffer.floatChannelData?[0] else { return buffer }
        for i in 0..<count {
            let t = Double(i) / sr
            let f = t < 0.042 ? 880.0 : 1_320.0
            let lt = t < 0.042 ? t : (t - 0.042)
            ch[i] = Float(sin(2 * .pi * f * t) * exp(-lt * 44.0) * min(1.0, lt / 0.004) * 0.25)
        }
        return buffer
    }
}
