import Foundation
import CoreGraphics
import AVFoundation

/// Plays the procedurally synthesized effects (see `Synth.swift`), the music
/// loop and the seaside ambience.
///
/// Signal flow:
///   16 mono SFX voices ─┐
///                        ├─ sfxMixer ─ reverb (short room) ─┐
///   charge voice ───────┘                                   ├─ mainMixer ─ out
///   music (stereo loop) ─ musicMixer ───────────────────────┤
///   ambience (stereo loop) ─ ambienceMixer ─────────────────┘
///
/// Effects are panned and attenuated by their world position relative to the
/// camera, so an explosion on the far left of the map sounds like it.
final class SoundEngine {
    static let shared = SoundEngine()

    private let engine = AVAudioEngine()
    private let monoFormat: AVAudioFormat
    private let stereoFormat: AVAudioFormat
    private let sfxMixer = AVAudioMixerNode()
    private let musicMixer = AVAudioMixerNode()
    private let ambienceMixer = AVAudioMixerNode()
    private let reverb = AVAudioUnitReverb()
    private let voices: [AVAudioPlayerNode]
    private var voiceBusyUntil: [TimeInterval]
    private let chargeVoice = AVAudioPlayerNode()
    private let musicPlayer = AVAudioPlayerNode()
    private let ambiencePlayer = AVAudioPlayerNode()

    private var buffers: [SoundEffect: [AVAudioPCMBuffer]] = [:]
    private var lastVariant: [SoundEffect: Int] = [:]
    private var lastPlayTime: [SoundEffect: TimeInterval] = [:]
    private var musicBuffer: AVAudioPCMBuffer?
    private var ambienceBuffer: AVAudioPCMBuffer?
    private var isReady = false
    private var wantsMusic = false
    private var musicScheduled = false

    /// Listener (camera) for positional audio, in world coordinates.
    var listenerX: CGFloat = 0
    var listenerHalfWidth: CGFloat = 960

    /// Music volume multiplier for ducking under big explosions.
    private var duck: Float = 1.0
    private let musicLevel: Float = 0.36
    private let ambienceLevel: Float = 0.30

    var isMuted = false {
        didSet { engine.mainMixerNode.outputVolume = isMuted ? 0 : 0.9 }
    }

    private init() {
        let sampleRate = 44100.0
        self.monoFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        self.stereoFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        self.voices = (0..<16).map { _ in AVAudioPlayerNode() }
        self.voiceBusyUntil = Array(repeating: 0, count: 16)
        setupEngine()
        generateBuffersInBackground()
    }

    private func setupEngine() {
        #if os(tvOS) || os(iOS)
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // Audio session may be unavailable in headless simulator; degrade silently
        }
        #endif

        engine.attach(sfxMixer)
        engine.attach(reverb)
        engine.attach(musicMixer)
        engine.attach(ambienceMixer)
        for voice in voices {
            engine.attach(voice)
            engine.connect(voice, to: sfxMixer, format: monoFormat)
        }
        engine.attach(chargeVoice)
        engine.connect(chargeVoice, to: sfxMixer, format: monoFormat)
        engine.attach(musicPlayer)
        engine.attach(ambiencePlayer)
        engine.connect(musicPlayer, to: musicMixer, format: stereoFormat)
        engine.connect(ambiencePlayer, to: ambienceMixer, format: stereoFormat)

        reverb.loadFactoryPreset(.mediumRoom)
        reverb.wetDryMix = 14
        engine.connect(sfxMixer, to: reverb, format: stereoFormat)
        engine.connect(reverb, to: engine.mainMixerNode, format: stereoFormat)
        engine.connect(musicMixer, to: engine.mainMixerNode, format: stereoFormat)
        engine.connect(ambienceMixer, to: engine.mainMixerNode, format: stereoFormat)

        musicMixer.outputVolume = musicLevel
        ambienceMixer.outputVolume = ambienceLevel
        engine.mainMixerNode.outputVolume = 0.9
        isReady = startEngineIfNeeded()
    }

    @discardableResult
    private func startEngineIfNeeded() -> Bool {
        if engine.isRunning { return true }
        do {
            try engine.start()
            // An engine restart (e.g. after an audio route change) stops every player.
            musicScheduled = false
            return true
        } catch {
            return false
        }
    }

    /// Synthesis takes a fraction of a second in release builds; do it off the
    /// main thread and hand the finished buffers over in one go.
    private func generateBuffersInBackground() {
        let mono = monoFormat
        let stereo = stereoFormat
        DispatchQueue.global(qos: .userInitiated).async {
            let sr: Double = mono.sampleRate
            var rendered: [SoundEffect: [AVAudioPCMBuffer]] = [:]
            for effect in SoundEffect.allCases {
                var list: [AVAudioPCMBuffer] = []
                for v in 0..<effect.variantCount {
                    let samples: [Float] = SoundSynth.render(effect, variant: v, sampleRate: sr)
                    if let buffer = SoundEngine.makeBuffer(format: mono, left: samples, right: nil) {
                        list.append(buffer)
                    }
                }
                rendered[effect] = list
            }
            let ambience = MusicComposer.renderAmbience(sampleRate: sr)
            let ambienceBuffer = SoundEngine.makeBuffer(format: stereo, left: ambience.left, right: ambience.right)
            let finished = rendered
            DispatchQueue.main.async {
                self.buffers = finished
                self.ambienceBuffer = ambienceBuffer
                if self.wantsMusic { self.scheduleLoopsIfNeeded() }
            }
            // The music loop is the slowest part; it arrives a moment later.
            let music = MusicComposer.renderLoop(sampleRate: sr)
            let musicBuffer = SoundEngine.makeBuffer(format: stereo, left: music.left, right: music.right)
            DispatchQueue.main.async {
                self.musicBuffer = musicBuffer
                self.musicScheduled = false
                if self.wantsMusic { self.scheduleLoopsIfNeeded() }
            }
        }
    }

    private static func makeBuffer(format: AVAudioFormat, left: [Float], right: [Float]?) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(left.count)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let channels = buffer.floatChannelData else { return nil }
        buffer.frameLength = frames
        let l = channels[0]
        for i in 0..<left.count { l[i] = left[i] }
        if format.channelCount > 1 {
            let r = channels[1]
            let src: [Float] = right ?? left
            for i in 0..<min(src.count, left.count) { r[i] = src[i] }
        }
        return buffer
    }

    // MARK: - Effects

    /// Plays an effect. With a world position it is panned and attenuated
    /// relative to the camera.
    func play(_ effect: SoundEffect, at worldPoint: CGPoint? = nil, volume: Float = 1.0) {
        guard !isMuted, isReady, let variants = buffers[effect], !variants.isEmpty else { return }
        guard startEngineIfNeeded() else { return }

        // Rate-limit identical sounds fired in the same instant (cluster bombs,
        // multi-worm hits) so they thicken instead of clipping.
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastPlayTime[effect], now - last < 0.035 { return }
        lastPlayTime[effect] = now

        // Pick a different variant than last time
        var index = 0
        if variants.count > 1 {
            index = Int.random(in: 0..<variants.count)
            if index == lastVariant[effect] { index = (index + 1) % variants.count }
        }
        lastVariant[effect] = index
        let buffer = variants[index]

        var pan: Float = 0
        var gain: Float = volume
        if let p = worldPoint {
            let half = max(200, listenerHalfWidth)
            let rel = Float((p.x - listenerX) / half)
            pan = max(-0.85, min(0.85, rel * 0.75))
            let beyond = max(0, abs(rel) - 1.0)
            gain *= max(0.35, 1.0 - beyond * 0.6)
        }

        let voiceIndex = pickVoice(now: now)
        let voice = voices[voiceIndex]
        let duration = Double(buffer.frameLength) / monoFormat.sampleRate
        voiceBusyUntil[voiceIndex] = now + duration
        voice.stop()
        voice.volume = gain
        voice.pan = pan
        voice.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        voice.play()

        if effect == .explosionBig || effect == .holyExplosion {
            duck = 0.35
        } else if effect == .explosion {
            duck = min(duck, 0.55)
        }
    }

    private func pickVoice(now: TimeInterval) -> Int {
        var best = 0
        var bestUntil = TimeInterval.greatestFiniteMagnitude
        for i in 0..<voices.count {
            if voiceBusyUntil[i] <= now { return i }
            if voiceBusyUntil[i] < bestUntil {
                bestUntil = voiceBusyUntil[i]
                best = i
            }
        }
        return best
    }

    // MARK: - Charge-up tone

    func startCharge() {
        guard !isMuted, isReady, let buffer = buffers[.chargeUp]?.first else { return }
        guard startEngineIfNeeded() else { return }
        chargeVoice.stop()
        chargeVoice.volume = 0.8
        chargeVoice.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
        chargeVoice.play()
    }

    func stopCharge() {
        chargeVoice.stop()
    }

    // MARK: - Music & ambience

    func startMusic() {
        wantsMusic = true
        musicMixer.outputVolume = 0
        scheduleLoopsIfNeeded()
    }

    func stopMusic() {
        wantsMusic = false
        musicPlayer.stop()
        ambiencePlayer.stop()
        musicScheduled = false
    }

    private func scheduleLoopsIfNeeded() {
        guard isReady, wantsMusic, startEngineIfNeeded() else { return }
        if !ambiencePlayer.isPlaying, let amb = ambienceBuffer {
            ambiencePlayer.scheduleBuffer(amb, at: nil, options: .loops, completionHandler: nil)
            ambiencePlayer.play()
        }
        if !musicScheduled, let music = musicBuffer {
            musicPlayer.stop()
            musicPlayer.scheduleBuffer(music, at: nil, options: .loops, completionHandler: nil)
            musicPlayer.play()
            musicScheduled = true
        }
    }

    /// Call once per frame: fades music in, recovers from ducking, and restarts
    /// the loops if the audio engine was interrupted.
    func update(dt: TimeInterval) {
        guard isReady else { return }
        if wantsMusic && (!musicScheduled || !engine.isRunning) {
            scheduleLoopsIfNeeded()
        }
        let recover = Float(dt) * 0.9
        duck = min(1.0, duck + recover)
        let target = wantsMusic ? musicLevel * duck : 0
        let current = musicMixer.outputVolume
        let step = Float(dt) * 0.6
        if current < target {
            musicMixer.outputVolume = min(target, current + step)
        } else {
            musicMixer.outputVolume = max(target, current - step * 3)
        }
    }
}
