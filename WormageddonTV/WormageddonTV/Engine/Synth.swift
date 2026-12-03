import Foundation

// Procedural audio for Wurmageddon.
//
// Every sound effect, the ambience bed and the background music are synthesized
// at launch from code (no audio files), so all audio is original and the app
// stays tiny. This file is pure Swift + Foundation (no AVFoundation), so the
// DSP can be unit-tested and rendered to WAV on any platform.

enum SoundEffect: CaseIterable {
    case bazookaFire
    case throwWhoosh
    case grenadeBounce
    case explosionSmall
    case explosion
    case explosionBig
    case holyExplosion
    case shotgun
    case jump
    case land
    case footstep
    case splash
    case hurt
    case wormDeath
    case turnStart
    case cratePickup
    case crateLand
    case holyChoir
    case victory
    case sheepBaa
    case firePunch
    case dynamitePlace
    case ropeHook
    case baseballCrack
    case teleportWarp
    case jetpackPuff
    case chargeUp
    case timerTick
    case timerTickUrgent
    case weaponSelect
    case weaponBarOpen
    case airstrikeWhistle
    case comboStinger
    case suddenDeathAlarm

    /// Number of pre-rendered pitch/noise variants. Frequent sounds get several so
    /// repeats never sound like a machine gun of identical samples.
    var variantCount: Int {
        switch self {
        case .grenadeBounce, .explosionSmall, .explosion, .hurt, .footstep, .land, .jetpackPuff, .shotgun, .bazookaFire, .throwWhoosh, .crateLand:
            return 4
        case .explosionBig, .jump, .splash, .baseballCrack, .firePunch, .wormDeath, .sheepBaa:
            return 2
        default:
            return 1
        }
    }

    /// Final peak level after normalization (0...1).
    var level: Double {
        switch self {
        case .explosionBig, .holyExplosion: return 0.98
        case .explosion: return 0.92
        case .explosionSmall: return 0.80
        case .footstep: return 0.22
        case .jetpackPuff: return 0.42
        case .timerTick: return 0.45
        case .timerTickUrgent: return 0.62
        case .weaponSelect: return 0.38
        case .weaponBarOpen: return 0.40
        case .chargeUp: return 0.50
        case .grenadeBounce: return 0.55
        case .land: return 0.55
        case .jump: return 0.50
        case .hurt: return 0.62
        case .teleportWarp, .airstrikeWhistle: return 0.55
        case .suddenDeathAlarm: return 0.45
        case .sheepBaa, .wormDeath: return 0.66
        case .victory, .holyChoir, .comboStinger: return 0.70
        case .turnStart, .cratePickup: return 0.55
        default: return 0.80
        }
    }
}

// MARK: - DSP building blocks

/// Fast xorshift noise; `Double.random` is far too slow per sample.
struct AudioRNG {
    private var state: UInt64

    init(seed: UInt64) {
        state = (seed &* 0x9E37_79B9_7F4A_7C15) | 1
    }

    mutating func next() -> Double {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Double(state >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }

    /// White noise in -1...1.
    mutating func noise() -> Double {
        return next() * 2.0 - 1.0
    }

    mutating func range(_ lo: Double, _ hi: Double) -> Double {
        return lo + (hi - lo) * next()
    }
}

/// Topology-preserving state variable filter (Zavalishin / Simper).
/// Stable under fast cutoff sweeps, which is what makes the explosions "whump".
struct SVF {
    enum Mode { case low, band, high }

    private var ic1: Double = 0
    private var ic2: Double = 0

    mutating func process(_ x: Double, cutoff: Double, q: Double, sampleRate: Double, mode: Mode) -> Double {
        let fc: Double = max(10.0, min(cutoff, sampleRate * 0.45))
        let g: Double = tan(Double.pi * fc / sampleRate)
        let k: Double = 1.0 / q
        let a1: Double = 1.0 / (1.0 + g * (g + k))
        let a2: Double = g * a1
        let a3: Double = g * a2
        let v3: Double = x - ic2
        let v1: Double = a1 * ic1 + a2 * v3
        let v2: Double = ic2 + a2 * ic1 + a3 * v3
        ic1 = 2.0 * v1 - ic1
        ic2 = 2.0 * v2 - ic2
        switch mode {
        case .low: return v2
        case .band: return v1
        case .high: return x - k * v1 - v2
        }
    }
}

/// Phase-accumulating oscillator, so pitch sweeps stay click-free.
struct Osc {
    private(set) var phase: Double = 0

    init(phase: Double = 0) {
        self.phase = phase
    }

    private mutating func advance(_ freq: Double, _ sr: Double) -> Double {
        let p: Double = phase
        phase += freq / sr
        phase -= floor(phase)
        return p
    }

    mutating func sine(_ freq: Double, _ sr: Double) -> Double {
        let p: Double = advance(freq, sr)
        return sin(2.0 * Double.pi * p)
    }

    mutating func triangle(_ freq: Double, _ sr: Double) -> Double {
        let p: Double = advance(freq, sr)
        return 1.0 - 4.0 * abs(p - 0.5)
    }

    /// Band-limited (polyBLEP) sawtooth.
    mutating func saw(_ freq: Double, _ sr: Double) -> Double {
        let dt: Double = min(0.5, freq / sr)
        let p: Double = advance(freq, sr)
        return 2.0 * p - 1.0 - Osc.polyBLEP(p, dt)
    }

    /// Band-limited (polyBLEP) square.
    mutating func square(_ freq: Double, _ sr: Double) -> Double {
        let dt: Double = min(0.5, freq / sr)
        let p: Double = advance(freq, sr)
        var v: Double = p < 0.5 ? 1.0 : -1.0
        v += Osc.polyBLEP(p, dt)
        var p2: Double = p + 0.5
        p2 -= floor(p2)
        v -= Osc.polyBLEP(p2, dt)
        return v
    }

    private static func polyBLEP(_ t: Double, _ dt: Double) -> Double {
        if t < dt {
            let x: Double = t / dt
            return x + x - x * x - 1.0
        }
        if t > 1.0 - dt {
            let x: Double = (t - 1.0) / dt
            return x * x + x + x + 1.0
        }
        return 0.0
    }
}

enum Env {
    /// Linear attack, exponential decay.
    @inline(__always)
    static func ad(_ t: Double, attack: Double, decay: Double) -> Double {
        if t < attack { return t / attack }
        return exp(-(t - attack) * decay)
    }

    /// Linear attack, hold, linear release (0 after `attack + hold + release`).
    @inline(__always)
    static func ahr(_ t: Double, attack: Double, hold: Double, release: Double) -> Double {
        if t < attack { return t / attack }
        if t < attack + hold { return 1.0 }
        let r: Double = 1.0 - (t - attack - hold) / release
        return max(0.0, r)
    }
}

@inline(__always)
func midiToHz(_ note: Double) -> Double {
    return 440.0 * pow(2.0, (note - 69.0) / 12.0)
}

/// Mono sample buffer with helpers for layering voices.
struct Track {
    var samples: [Double]
    let sampleRate: Double

    init(duration: Double, sampleRate: Double) {
        self.sampleRate = sampleRate
        self.samples = Array(repeating: 0.0, count: max(1, Int(duration * sampleRate)))
    }

    var duration: Double { Double(samples.count) / sampleRate }

    /// Adds `render(localTime)` for `length` seconds from `start`.
    /// With `wrap`, samples past the end wrap to the start (seamless music loops).
    mutating func add(at start: Double, length: Double, gain: Double = 1.0, wrap: Bool = false, _ render: (Double) -> Double) {
        let first: Int = Int(start * sampleRate)
        let count: Int = Int(length * sampleRate)
        let n: Int = samples.count
        guard count > 0 else { return }
        for i in 0..<count {
            var idx: Int = first + i
            if idx >= n {
                if !wrap { break }
                idx %= n
            }
            if idx < 0 { continue }
            let t: Double = Double(i) / sampleRate
            samples[idx] += render(t) * gain
        }
    }

    /// Tiny filtered noise "grain": crackle, debris, sparks.
    mutating func grain(at start: Double, freq: Double, length: Double, amp: Double, rng: inout AudioRNG) {
        var f = SVF()
        var local = rng
        let sr: Double = sampleRate
        add(at: start, length: length) { t in
            let env: Double = exp(-t * (5.0 / length))
            return f.process(local.noise(), cutoff: freq, q: 2.5, sampleRate: sr, mode: .band) * env * amp
        }
        rng = local
        _ = rng.next()
    }

    /// Normalizes to `peak`, soft-clips, and fades the edges to avoid clicks.
    func finalized(peak: Double, drive: Double = 1.3) -> [Float] {
        var maxAbs: Double = 0
        for s in samples where abs(s) > maxAbs { maxAbs = abs(s) }
        guard maxAbs > 0 else { return samples.map { _ in Float(0) } }
        let norm: Double = 1.0 / maxAbs
        let shaperNorm: Double = 1.0 / tanh(drive)
        let fadeIn: Int = min(samples.count, Int(0.0015 * sampleRate))
        let fadeOut: Int = min(samples.count, Int(0.012 * sampleRate))
        var out = [Float](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            var v: Double = tanh(samples[i] * norm * drive) * shaperNorm
            if i < fadeIn { v *= Double(i) / Double(fadeIn) }
            let fromEnd: Int = samples.count - 1 - i
            if fromEnd < fadeOut { v *= Double(fromEnd) / Double(fadeOut) }
            out[i] = Float(v * peak)
        }
        return out
    }
}

// MARK: - Sound effects

enum SoundSynth {
    static let twoPi: Double = 2.0 * Double.pi

    /// Renders one variant of an effect as mono Float samples.
    static func render(_ effect: SoundEffect, variant: Int, sampleRate sr: Double) -> [Float] {
        let index: Int = SoundEffect.allCases.firstIndex(of: effect) ?? 0
        var rng = AudioRNG(seed: UInt64(index * 977 + variant * 7919 + 17))
        let pitchTable: [Double] = [1.0, 0.92, 1.09, 0.96, 1.04]
        let pitch: Double = pitchTable[variant % pitchTable.count]

        let track: Track
        switch effect {
        case .bazookaFire: track = bazookaFire(&rng, pitch, sr)
        case .throwWhoosh: track = whoosh(&rng, pitch, sr, length: 0.30, from: 500, to: 1600)
        case .grenadeBounce: track = grenadeBounce(&rng, pitch, sr)
        case .explosionSmall: track = explosion(&rng, pitch, sr, size: 0.65)
        case .explosion: track = explosion(&rng, pitch, sr, size: 1.0)
        case .explosionBig: track = explosion(&rng, pitch, sr, size: 1.5)
        case .holyExplosion: track = holyExplosion(&rng, pitch, sr)
        case .shotgun: track = shotgun(&rng, pitch, sr)
        case .jump: track = jump(&rng, pitch, sr)
        case .land: track = land(&rng, pitch, sr)
        case .footstep: track = footstep(&rng, pitch, sr)
        case .splash: track = splash(&rng, pitch, sr)
        case .hurt: track = hurt(&rng, pitch, sr)
        case .wormDeath: track = wormDeath(&rng, pitch, sr)
        case .turnStart: track = chime(sr, notes: [79, 84], spacing: 0.10, decay: 6.0)
        case .cratePickup: track = chime(sr, notes: [74, 78, 81, 86], spacing: 0.065, decay: 7.0)
        case .crateLand: track = crateLand(&rng, pitch, sr)
        case .holyChoir: track = holyChoir(&rng, sr)
        case .victory: track = victoryFanfare(&rng, sr)
        case .sheepBaa: track = sheepBaa(&rng, pitch, sr)
        case .firePunch: track = firePunch(&rng, pitch, sr)
        case .dynamitePlace: track = dynamitePlace(&rng, pitch, sr)
        case .ropeHook: track = ropeHook(&rng, pitch, sr)
        case .baseballCrack: track = baseballCrack(&rng, pitch, sr)
        case .teleportWarp: track = teleportWarp(&rng, sr)
        case .jetpackPuff: track = jetpackPuff(&rng, pitch, sr)
        case .chargeUp: track = chargeUp(&rng, sr)
        case .timerTick: track = woodblock(sr, freq: 1650, length: 0.07)
        case .timerTickUrgent: track = woodblock(sr, freq: 2200, length: 0.10)
        case .weaponSelect: track = uiPop(sr, pitch: pitch)
        case .weaponBarOpen: track = whoosh(&rng, pitch, sr, length: 0.22, from: 900, to: 3800)
        case .airstrikeWhistle: track = airstrikeWhistle(&rng, sr)
        case .comboStinger: track = comboStinger(&rng, sr)
        case .suddenDeathAlarm: track = suddenDeathAlarm(&rng, sr)
        }
        let drive: Double
        switch effect {
        case .explosion, .explosionBig, .explosionSmall, .holyExplosion: drive = 2.6
        case .shotgun, .bazookaFire: drive = 2.0
        case .turnStart, .cratePickup, .holyChoir, .victory, .comboStinger, .timerTick, .timerTickUrgent, .weaponSelect: drive = 0.8
        default: drive = 1.3
        }
        return track.finalized(peak: effect.level, drive: drive)
    }

    // MARK: Weapons & explosions

    /// Layered explosion: broadband crack, a low-passed noise body whose cutoff
    /// falls fast ("whump"), a sub-bass pitch drop, a long rumble tail and
    /// sparse debris crackle.
    static func explosion(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double, size s: Double) -> Track {
        var track = Track(duration: 0.8 + 1.0 * s, sampleRate: sr)
        var crackF = SVF()
        var bodyF = SVF()
        var bodyF2 = SVF()
        var rumbleF = SVF()
        var sub = Osc()
        var noise = rng
        let bodyDecay: Double = 3.4 / s
        let cutoffFall: Double = 6.5 / s
        let subDecay: Double = 4.2 / s
        let rumbleDecay: Double = 1.7 / s
        track.add(at: 0, length: track.duration) { t in
            let n: Double = noise.noise()
            let crackEnv: Double = exp(-t * 70.0)
            let crack: Double = crackF.process(n, cutoff: 2600, q: 0.7, sampleRate: sr, mode: .high) * crackEnv * 0.9

            let cutoff: Double = (140.0 + 3400.0 * exp(-t * cutoffFall)) * pitch
            let bodyEnv: Double = Env.ad(t, attack: 0.003, decay: bodyDecay)
            let lp1: Double = bodyF.process(n, cutoff: cutoff, q: 0.8, sampleRate: sr, mode: .low)
            let lp2: Double = bodyF2.process(lp1, cutoff: cutoff * 1.4, q: 0.7, sampleRate: sr, mode: .low)
            let body: Double = lp2 * bodyEnv * 3.2

            let subFreq: Double = (34.0 + 96.0 * exp(-t * 10.0)) * pitch
            let subS: Double = sub.sine(subFreq, sr) * Env.ad(t, attack: 0.004, decay: subDecay) * 0.95

            let rumble: Double = rumbleF.process(n, cutoff: 110.0 * pitch, q: 0.9, sampleRate: sr, mode: .low)
            let rumbleS: Double = rumble * exp(-t * rumbleDecay) * 5.5 * min(1.0, t / 0.05)
            return crack + body + subS + rumbleS
        }
        rng = noise
        let grainCount: Int = Int(8.0 + 14.0 * s)
        for _ in 0..<grainCount {
            let start: Double = rng.range(0.06, 0.25 + 0.55 * s)
            let freq: Double = rng.range(1400, 4200)
            let len: Double = rng.range(0.006, 0.022)
            let amp: Double = rng.range(0.15, 0.45) * exp(-start * 2.0)
            track.grain(at: start, freq: freq, length: len, amp: amp, rng: &rng)
        }
        return track
    }

    static func holyExplosion(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = explosion(&rng, pitch * 0.9, sr, size: 1.6)
        // Shimmering major chord bell tail rising out of the boom
        let notes: [Double] = [72, 76, 79, 84, 88]
        for (i, note) in notes.enumerated() {
            let f: Double = midiToHz(note)
            var o1 = Osc()
            var o2 = Osc()
            track.add(at: 0.05 + Double(i) * 0.03, length: 2.0, gain: 0.10) { t in
                let env: Double = Env.ad(t, attack: 0.08, decay: 1.6)
                let trem: Double = 1.0 + 0.25 * sin(twoPi * 6.0 * t + Double(i))
                return (o1.sine(f, sr) + 0.35 * o2.sine(f * 2.0, sr)) * env * trem
            }
        }
        return track
    }

    static func bazookaFire(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = Track(duration: 0.75, sampleRate: sr)
        var bp = SVF()
        var hiss = SVF()
        var thump = Osc()
        var noise = rng
        track.add(at: 0, length: track.duration) { t in
            let n: Double = noise.noise()
            // "Fwoomp" launch: band-passed noise sweeping down
            let sweep: Double = (380.0 + 1500.0 * exp(-t * 14.0)) * pitch
            let launch: Double = bp.process(n, cutoff: sweep, q: 1.3, sampleRate: sr, mode: .band) * Env.ad(t, attack: 0.004, decay: 11.0) * 2.4
            let low: Double = thump.sine((70.0 + 90.0 * exp(-t * 25.0)) * pitch, sr) * Env.ad(t, attack: 0.002, decay: 18.0) * 0.8
            // Rocket motor hiss trailing away
            let hissEnv: Double = min(1.0, t / 0.05) * exp(-t * 4.5)
            let motor: Double = hiss.process(n, cutoff: 4200, q: 0.8, sampleRate: sr, mode: .high) * hissEnv * 0.35
            return launch + low + motor
        }
        rng = noise
        return track
    }

    static func whoosh(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double, length: Double, from: Double, to: Double) -> Track {
        var track = Track(duration: length, sampleRate: sr)
        var f = SVF()
        var noise = rng
        track.add(at: 0, length: length) { t in
            let x: Double = t / length
            let cutoff: Double = (from + (to - from) * sin(x * Double.pi * 0.5)) * pitch
            let env: Double = sin(min(1.0, x) * Double.pi)
            return f.process(noise.noise(), cutoff: cutoff, q: 1.6, sampleRate: sr, mode: .band) * env * env
        }
        rng = noise
        return track
    }

    /// Cartoon "tonk": a few inharmonic damped modes plus a tiny contact tick.
    static func grenadeBounce(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = Track(duration: 0.22, sampleRate: sr)
        let base: Double = 430.0 * pitch
        let modes: [(Double, Double, Double)] = [(1.0, 1.0, 26.0), (2.76, 0.5, 38.0), (5.40, 0.25, 55.0)]
        for (ratio, amp, decay) in modes {
            var o = Osc()
            track.add(at: 0, length: track.duration, gain: amp) { t in
                return o.sine(base * ratio, sr) * Env.ad(t, attack: 0.001, decay: decay)
            }
        }
        var tick = SVF()
        var noise = rng
        track.add(at: 0, length: 0.015, gain: 0.5) { t in
            return tick.process(noise.noise(), cutoff: 3000, q: 1.0, sampleRate: sr, mode: .high) * exp(-t * 300.0)
        }
        rng = noise
        return track
    }

    static func shotgun(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = Track(duration: 0.75, sampleRate: sr)
        var crackF = SVF()
        var bodyF = SVF()
        var boom = Osc()
        var noise = rng
        track.add(at: 0, length: 0.45) { t in
            let n: Double = noise.noise()
            let crack: Double = crackF.process(n, cutoff: 1800, q: 0.7, sampleRate: sr, mode: .high) * exp(-t * 45.0) * 1.2
            let cutoff: Double = (220.0 + 2400.0 * exp(-t * 18.0)) * pitch
            let body: Double = bodyF.process(n, cutoff: cutoff, q: 0.9, sampleRate: sr, mode: .low) * Env.ad(t, attack: 0.001, decay: 9.0) * 2.6
            let low: Double = boom.sine((60.0 + 120.0 * exp(-t * 30.0)) * pitch, sr) * exp(-t * 14.0) * 0.8
            return crack + body + low
        }
        // "Chk-chk" pump: two short metallic clicks
        for (start, f) in [(0.42, 2300.0), (0.52, 1700.0)] {
            var m1 = Osc()
            var m2 = Osc()
            var nf = SVF()
            track.add(at: start, length: 0.06, gain: 0.35) { t in
                let env: Double = exp(-t * 90.0)
                let click: Double = nf.process(noise.noise(), cutoff: f, q: 3.0, sampleRate: sr, mode: .band) * 1.5
                return (m1.sine(f, sr) * 0.4 + m2.sine(f * 1.47, sr) * 0.3 + click) * env
            }
        }
        rng = noise
        return track
    }

    static func airstrikeWhistle(_ rng: inout AudioRNG, _ sr: Double) -> Track {
        // Classic cartoon "falling bomb" whistle with a slight vibrato.
        var track = Track(duration: 1.25, sampleRate: sr)
        var o = Osc()
        var air = SVF()
        var noise = rng
        track.add(at: 0, length: track.duration) { t in
            let x: Double = t / 1.25
            let f: Double = 2300.0 - 1400.0 * x * x + 18.0 * sin(twoPi * 7.0 * t)
            let env: Double = min(1.0, t / 0.15) * (1.0 - 0.5 * x)
            let tone: Double = o.sine(f, sr) * 0.55
            let breath: Double = air.process(noise.noise(), cutoff: f, q: 6.0, sampleRate: sr, mode: .band) * 0.6
            return (tone + breath) * env
        }
        rng = noise
        return track
    }

    static func firePunch(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = whoosh(&rng, pitch, sr, length: 0.26, from: 300, to: 2600)
        var impact = explosion(&rng, pitch * 1.2, sr, size: 0.45)
        // Mix impact in after the wind-up
        let offset: Int = Int(0.16 * sr)
        let total: Int = offset + impact.samples.count
        track.samples.append(contentsOf: [Double](repeating: 0, count: max(0, total - track.samples.count)))
        for i in 0..<impact.samples.count {
            track.samples[offset + i] += impact.samples[i] * 0.6
        }
        impact.samples.removeAll()
        return track
    }

    static func dynamitePlace(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = Track(duration: 0.7, sampleRate: sr)
        var thud = Osc()
        track.add(at: 0, length: 0.12) { t in
            return thud.sine((150.0 + 60.0 * exp(-t * 40.0)) * pitch, sr) * exp(-t * 30.0)
        }
        // Fuse sizzle: crackly high-passed noise with random spikes
        var hp = SVF()
        var noise = rng
        track.add(at: 0.05, length: 0.62, gain: 0.45) { t in
            let n: Double = noise.noise()
            let spike: Double = noise.next() > 0.985 ? 3.0 : 1.0
            let env: Double = min(1.0, t / 0.04) * (1.0 - t / 0.62)
            return hp.process(n, cutoff: 5200, q: 0.8, sampleRate: sr, mode: .high) * spike * env
        }
        rng = noise
        return track
    }

    static func ropeHook(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = whoosh(&rng, pitch, sr, length: 0.12, from: 1200, to: 5200)
        let modes: [(Double, Double)] = [(1850, 1.0), (2960, 0.6), (4410, 0.35)]
        for (f, amp) in modes {
            var o = Osc()
            var extended = Track(duration: 0.3, sampleRate: sr)
            extended.add(at: 0, length: 0.3, gain: amp) { t in
                return o.sine(f * pitch, sr) * Env.ad(t, attack: 0.001, decay: 22.0)
            }
            let offset: Int = Int(0.10 * sr)
            let need: Int = offset + extended.samples.count
            if track.samples.count < need {
                track.samples.append(contentsOf: [Double](repeating: 0, count: need - track.samples.count))
            }
            for i in 0..<extended.samples.count {
                track.samples[offset + i] += extended.samples[i] * 0.5
            }
        }
        return track
    }

    static func baseballCrack(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = Track(duration: 0.4, sampleRate: sr)
        var bp = SVF()
        var noise = rng
        track.add(at: 0, length: 0.08, gain: 1.4) { t in
            return bp.process(noise.noise(), cutoff: 2300 * pitch, q: 1.2, sampleRate: sr, mode: .band) * exp(-t * 70.0)
        }
        let modes: [(Double, Double, Double)] = [(620, 1.0, 30), (1480, 0.6, 45), (2710, 0.3, 60)]
        for (f, amp, decay) in modes {
            var o = Osc()
            track.add(at: 0, length: 0.3, gain: amp * 0.7) { t in
                return o.sine(f * pitch, sr) * Env.ad(t, attack: 0.0005, decay: decay)
            }
        }
        var low = Osc()
        track.add(at: 0, length: 0.2, gain: 0.7) { t in
            return low.sine((110.0 + 80.0 * exp(-t * 35.0)) * pitch, sr) * exp(-t * 22.0)
        }
        rng = noise
        return track
    }

    static func teleportWarp(_ rng: inout AudioRNG, _ sr: Double) -> Track {
        var track = Track(duration: 0.75, sampleRate: sr)
        var car = Osc()
        var mod = Osc()
        var shimmer = Osc()
        track.add(at: 0, length: track.duration) { t in
            let x: Double = t / 0.75
            let f: Double = 300.0 + 1700.0 * x * x
            let index: Double = 4.0 * (1.0 - x) + 0.5
            let m: Double = mod.sine(f * 1.5, sr) * index
            let fm: Double = sin(twoPi * car.phase + m)
            _ = car.sine(f, sr)
            let sparkle: Double = shimmer.sine(f * 3.0 + 40.0 * sin(twoPi * 30.0 * t), sr) * 0.25
            let env: Double = sin(min(1.0, x) * Double.pi)
            return (fm * 0.6 + sparkle) * env
        }
        return track
    }

    static func jetpackPuff(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = Track(duration: 0.22, sampleRate: sr)
        var lp = SVF()
        var o = Osc()
        var noise = rng
        track.add(at: 0, length: track.duration) { t in
            let n: Double = lp.process(noise.noise(), cutoff: 900 * pitch, q: 0.7, sampleRate: sr, mode: .low) * 2.5
            let rumble: Double = o.sine(95.0 * pitch, sr) * 0.4
            return (n + rumble) * Env.ad(t, attack: 0.01, decay: 12.0)
        }
        rng = noise
        return track
    }

    static func chargeUp(_ rng: inout AudioRNG, _ sr: Double) -> Track {
        // Rising tension tone with tremolo that speeds up: plays while charging.
        let length: Double = 1.6
        var track = Track(duration: length, sampleRate: sr)
        var o1 = Osc()
        var o2 = Osc()
        var lp = SVF()
        var tremPhase: Double = 0
        track.add(at: 0, length: length) { t in
            let x: Double = t / length
            let f: Double = 160.0 + 420.0 * x
            let raw: Double = o1.saw(f, sr) * 0.5 + o2.square(f * 1.005, sr) * 0.3
            let cutoff: Double = 400.0 + 3200.0 * x * x
            let filtered: Double = lp.process(raw, cutoff: cutoff, q: 2.2, sampleRate: sr, mode: .low)
            tremPhase += (6.0 + 18.0 * x) / sr
            let trem: Double = 0.7 + 0.3 * sin(twoPi * tremPhase)
            let env: Double = min(1.0, t / 0.05) * (0.55 + 0.45 * x)
            return filtered * trem * env
        }
        return track
    }

    // MARK: Worms

    static func jump(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = Track(duration: 0.26, sampleRate: sr)
        var o = Osc()
        var o2 = Osc()
        track.add(at: 0, length: track.duration) { t in
            let x: Double = t / 0.26
            let f: Double = (260.0 + 520.0 * sqrt(x)) * pitch + 25.0 * sin(twoPi * 22.0 * t)
            let env: Double = Env.ad(t, attack: 0.008, decay: 10.0)
            return (o.sine(f, sr) * 0.8 + o2.triangle(f * 2.0, sr) * 0.15) * env
        }
        return track
    }

    static func land(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = Track(duration: 0.2, sampleRate: sr)
        var o = Osc()
        var lp = SVF()
        var noise = rng
        track.add(at: 0, length: track.duration) { t in
            let thud: Double = o.sine((55.0 + 70.0 * exp(-t * 35.0)) * pitch, sr) * exp(-t * 22.0)
            let dirt: Double = lp.process(noise.noise(), cutoff: 700 * pitch, q: 0.8, sampleRate: sr, mode: .low) * exp(-t * 30.0) * 2.0
            return thud + dirt
        }
        rng = noise
        return track
    }

    static func footstep(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = Track(duration: 0.07, sampleRate: sr)
        var bp = SVF()
        var noise = rng
        track.add(at: 0, length: track.duration) { t in
            return bp.process(noise.noise(), cutoff: 520 * pitch, q: 1.2, sampleRate: sr, mode: .band) * Env.ad(t, attack: 0.004, decay: 60.0)
        }
        rng = noise
        return track
    }

    /// Cartoon "oof": a buzzy glottal source through two vowel formants.
    static func hurt(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        let length: Double = 0.30
        var track = Track(duration: length, sampleRate: sr)
        var src = Osc()
        var f1 = SVF()
        var f2 = SVF()
        let base: Double = 260.0 * pitch
        track.add(at: 0, length: length) { t in
            let x: Double = t / length
            let f0: Double = base * (1.15 - 0.45 * x)
            let s: Double = src.saw(f0, sr)
            let formant1: Double = f1.process(s, cutoff: 640.0 - 120.0 * x, q: 5.0, sampleRate: sr, mode: .band)
            let formant2: Double = f2.process(s, cutoff: 1100.0 - 200.0 * x, q: 6.0, sampleRate: sr, mode: .band)
            let env: Double = Env.ahr(t, attack: 0.015, hold: 0.08, release: length - 0.1)
            return (formant1 + 0.6 * formant2) * env
        }
        return track
    }

    /// Pop + sad descending slide-whistle + tiny bell.
    static func wormDeath(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = Track(duration: 1.1, sampleRate: sr)
        var pop = Osc()
        track.add(at: 0, length: 0.08) { t in
            return pop.sine((900.0 - 600.0 * t / 0.08) * pitch, sr) * exp(-t * 45.0)
        }
        var whistle = Osc()
        var breath = SVF()
        var noise = rng
        track.add(at: 0.08, length: 0.85, gain: 0.55) { t in
            let x: Double = t / 0.85
            let f: Double = (1050.0 - 760.0 * x) * pitch + 22.0 * sin(twoPi * 6.5 * t)
            let air: Double = breath.process(noise.noise(), cutoff: f, q: 8.0, sampleRate: sr, mode: .band) * 0.5
            let env: Double = min(1.0, t / 0.04) * (1.0 - x)
            return (whistle.sine(f, sr) + air) * env
        }
        var bell = Osc()
        track.add(at: 0.86, length: 0.24, gain: 0.25) { t in
            return bell.sine(midiToHz(74) * pitch, sr) * exp(-t * 14.0)
        }
        rng = noise
        return track
    }

    static func splash(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = Track(duration: 0.9, sampleRate: sr)
        var bp = SVF()
        var lp = SVF()
        var noise = rng
        track.add(at: 0, length: 0.7) { t in
            let n: Double = noise.noise()
            let cutoff: Double = (800.0 + 2600.0 * exp(-t * 6.0)) * pitch
            let spray: Double = bp.process(n, cutoff: cutoff, q: 0.8, sampleRate: sr, mode: .band) * Env.ad(t, attack: 0.005, decay: 6.0) * 1.8
            let plunge: Double = lp.process(n, cutoff: 260, q: 0.8, sampleRate: sr, mode: .low) * Env.ad(t, attack: 0.002, decay: 12.0) * 4.0
            return spray + plunge
        }
        rng = noise
        // Bubbles: short rising sine chirps (the physics of a resonating air pocket)
        for _ in 0..<12 {
            let start: Double = rng.range(0.05, 0.75)
            let f0: Double = rng.range(500, 1400) * pitch
            let len: Double = rng.range(0.03, 0.07)
            let amp: Double = rng.range(0.15, 0.4)
            var o = Osc()
            track.add(at: start, length: len, gain: amp) { t in
                let f: Double = f0 * (1.0 + 1.6 * t / len)
                return o.sine(f, sr) * exp(-t * (4.0 / len))
            }
        }
        return track
    }

    static func sheepBaa(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        let length: Double = 0.62
        var track = Track(duration: length, sampleRate: sr)
        var src = Osc()
        var f1 = SVF()
        var f2 = SVF()
        var f3 = SVF()
        track.add(at: 0, length: length) { t in
            let x: Double = t / length
            let bleat: Double = 1.0 + 0.06 * sin(twoPi * 24.0 * t)
            let f0: Double = (310.0 + 40.0 * sin(x * Double.pi)) * pitch * bleat
            let s: Double = src.saw(f0, sr)
            // "b-" closes into "-aa" then "-eh"
            let vowel: Double = min(1.0, x * 3.0)
            let fa: Double = 400.0 + 450.0 * vowel
            let fb: Double = 1000.0 + 300.0 * vowel
            let a: Double = f1.process(s, cutoff: fa, q: 6.0, sampleRate: sr, mode: .band)
            let b: Double = f2.process(s, cutoff: fb, q: 7.0, sampleRate: sr, mode: .band)
            let c: Double = f3.process(s, cutoff: 2500, q: 8.0, sampleRate: sr, mode: .band)
            let trem: Double = 0.75 + 0.25 * sin(twoPi * 24.0 * t)
            let env: Double = Env.ahr(t, attack: 0.04, hold: 0.32, release: length - 0.36)
            return (a + 0.7 * b + 0.3 * c) * env * trem
        }
        return track
    }

    // MARK: Pickups, UI & announcer stingers

    /// Mallet/bell chime (marimba-like: fundamental + ~4x partial).
    static func chime(_ sr: Double, notes: [Double], spacing: Double, decay: Double) -> Track {
        let length: Double = spacing * Double(notes.count) + 0.6
        var track = Track(duration: length, sampleRate: sr)
        for (i, note) in notes.enumerated() {
            let f: Double = midiToHz(note)
            var o1 = Osc()
            var o2 = Osc()
            var o3 = Osc()
            track.add(at: Double(i) * spacing, length: 0.6) { t in
                let body: Double = o1.sine(f, sr) * Env.ad(t, attack: 0.002, decay: decay)
                let partial: Double = o2.sine(f * 3.93, sr) * Env.ad(t, attack: 0.001, decay: decay * 3.5) * 0.35
                let shimmer: Double = o3.sine(f * 2.0, sr) * Env.ad(t, attack: 0.002, decay: decay * 1.5) * 0.25
                return body + partial + shimmer
            }
        }
        return track
    }

    static func woodblock(_ sr: Double, freq: Double, length: Double) -> Track {
        var track = Track(duration: length, sampleRate: sr)
        var o1 = Osc()
        var o2 = Osc()
        track.add(at: 0, length: length) { t in
            let env: Double = Env.ad(t, attack: 0.0008, decay: 3.2 / length * 10.0)
            return (o1.sine(freq, sr) + 0.45 * o2.sine(freq * 2.71, sr)) * env
        }
        return track
    }

    static func uiPop(_ sr: Double, pitch: Double) -> Track {
        var track = Track(duration: 0.09, sampleRate: sr)
        var o = Osc()
        track.add(at: 0, length: 0.09) { t in
            let f: Double = (1300.0 - 700.0 * min(1.0, t / 0.03)) * pitch
            return o.sine(f, sr) * Env.ad(t, attack: 0.001, decay: 50.0)
        }
        return track
    }

    static func crateLand(_ rng: inout AudioRNG, _ pitch: Double, _ sr: Double) -> Track {
        var track = land(&rng, pitch * 0.9, sr)
        let modes: [(Double, Double)] = [(190, 1.0), (430, 0.55), (760, 0.3)]
        for (f, amp) in modes {
            var o = Osc()
            track.add(at: 0, length: track.duration, gain: amp * 0.5) { t in
                return o.sine(f * pitch, sr) * Env.ad(t, attack: 0.001, decay: 28.0)
            }
        }
        return track
    }

    /// Vowel-filtered "aah" choir chord with vibrato.
    static func holyChoir(_ rng: inout AudioRNG, _ sr: Double) -> Track {
        let length: Double = 1.5
        var track = Track(duration: length, sampleRate: sr)
        let chord: [Double] = [60, 64, 67, 72, 76]
        for (i, note) in chord.enumerated() {
            for detune in [-0.08, 0.08] {
                let f: Double = midiToHz(note + detune)
                var src = Osc(phase: rng.next())
                var fA = SVF()
                var fB = SVF()
                let vibPhase: Double = Double(i) * 0.7 + detune * 10.0
                track.add(at: 0, length: length, gain: 0.25) { t in
                    let vib: Double = 1.0 + 0.006 * sin(twoPi * 5.2 * t + vibPhase) * min(1.0, t / 0.3)
                    let s: Double = src.saw(f * vib, sr)
                    let a: Double = fA.process(s, cutoff: 780, q: 5.0, sampleRate: sr, mode: .band)
                    let b: Double = fB.process(s, cutoff: 1180, q: 6.0, sampleRate: sr, mode: .band)
                    let env: Double = Env.ahr(t, attack: 0.25, hold: 0.85, release: 0.4)
                    return (a + 0.6 * b) * env
                }
            }
        }
        return track
    }

    /// Brassy little "ta-ta-ta-taaa" with a snare roll and a cymbal.
    static func victoryFanfare(_ rng: inout AudioRNG, _ sr: Double) -> Track {
        var track = Track(duration: 2.4, sampleRate: sr)
        let notes: [(Double, Double, Double)] = [(0.0, 0.14, 67), (0.15, 0.14, 67), (0.30, 0.14, 67), (0.45, 1.6, 72)]
        for (start, len, note) in notes {
            for (interval, gain) in [(0.0, 1.0), (4.0, 0.55), (7.0, 0.5)] {
                let f: Double = midiToHz(note + interval)
                track.add(at: start, length: len + 0.3, gain: gain * 0.5) { [sr] t in
                    return brass(t, f: f, length: len, sr: sr)
                }
            }
        }
        var snare = SVF()
        var noise = rng
        for k in 0..<10 {
            let start: Double = Double(k) * 0.045
            track.add(at: start, length: 0.05, gain: 0.15 + 0.03 * Double(k)) { t in
                return snare.process(noise.noise(), cutoff: 2600, q: 0.9, sampleRate: sr, mode: .band) * exp(-t * 60.0)
            }
        }
        var cym = SVF()
        track.add(at: 0.45, length: 1.8, gain: 0.35) { t in
            return cym.process(noise.noise(), cutoff: 7000, q: 0.7, sampleRate: sr, mode: .high) * Env.ad(t, attack: 0.002, decay: 2.2)
        }
        rng = noise
        return track
    }

    /// Stateless brass-ish voice used by stingers (saw with an opening filter
    /// approximated by summing a few harmonics with time-varying weights).
    static func brass(_ t: Double, f: Double, length: Double, sr: Double) -> Double {
        let open: Double = min(1.0, t / 0.06)
        var s: Double = 0
        for h in 1...7 {
            let hd: Double = Double(h)
            let weight: Double = (1.0 / hd) * (h == 1 ? 1.0 : open * exp(-hd * 0.18))
            s += sin(twoPi * f * hd * t + 0.002 * sin(twoPi * 5.5 * t) * hd * 50.0) * weight
        }
        let env: Double = Env.ahr(t, attack: 0.02, hold: max(0.0, length - 0.02), release: 0.25)
        return s * env
    }

    static func comboStinger(_ rng: inout AudioRNG, _ sr: Double) -> Track {
        var track = Track(duration: 1.2, sampleRate: sr)
        let hits: [(Double, Double, [Double])] = [(0.0, 0.10, [70, 74, 77]), (0.12, 0.7, [72, 76, 79, 84])]
        for (start, len, chord) in hits {
            for note in chord {
                let f: Double = midiToHz(note)
                track.add(at: start, length: len + 0.3, gain: 0.32) { [sr] t in
                    return brass(t, f: f, length: len, sr: sr)
                }
            }
        }
        var cym = SVF()
        var noise = rng
        track.add(at: 0.12, length: 1.0, gain: 0.3) { t in
            return cym.process(noise.noise(), cutoff: 6500, q: 0.7, sampleRate: sr, mode: .high) * Env.ad(t, attack: 0.002, decay: 3.0)
        }
        rng = noise
        return track
    }

    static func suddenDeathAlarm(_ rng: inout AudioRNG, _ sr: Double) -> Track {
        let length: Double = 2.0
        var track = Track(duration: length, sampleRate: sr)
        var o = Osc()
        var lp = SVF()
        var drone = Osc()
        track.add(at: 0, length: length) { t in
            let high: Bool = Int(t / 0.25) % 2 == 0
            let f: Double = high ? 880.0 : 660.0
            let siren: Double = lp.process(o.square(f, sr), cutoff: 2200, q: 1.0, sampleRate: sr, mode: .low) * 0.5
            let low: Double = drone.saw(55.0, sr) * 0.25
            let env: Double = Env.ahr(t, attack: 0.02, hold: length - 0.4, release: 0.38)
            return (siren + low) * env
        }
        return track
    }
}

// MARK: - Background music & ambience

/// An original, loopable "storybook march" in F major: oom-pah bass, marimba
/// off-beat chords, a soft pad, an ocarina-like lead, glockenspiel doubling and
/// light drums. Rendered once at launch into a seamless stereo loop.
enum MusicComposer {
    static let bpm: Double = 108
    static var beat: Double { 60.0 / bpm }
    static var bar: Double { beat * 4.0 }
    static let bars: Int = 16

    // MIDI chord tones per bar
    private static let chords: [[Double]] = [
        [65, 69, 72], [62, 65, 69], [62, 65, 70], [60, 64, 67],
        [65, 69, 72], [62, 65, 69], [62, 67, 70], [60, 64, 67],
        [62, 65, 70], [60, 64, 67], [60, 64, 69], [62, 65, 69],
        [62, 67, 70], [60, 64, 67], [60, 65, 69], [58, 64, 67]
    ]
    private static let bassRoots: [Double] = [41, 38, 46, 36, 41, 38, 43, 36, 46, 36, 45, 38, 43, 36, 41, 36]

    // Melody: (eighth position in bar, length in eighths, MIDI note)
    private static let melody: [[(Int, Int, Double)]] = [
        [(0, 2, 72), (2, 1, 69), (3, 1, 72), (4, 3, 77), (7, 1, 76)],
        [(0, 2, 74), (2, 2, 69), (4, 2, 65), (6, 2, 69)],
        [(0, 1, 70), (1, 1, 72), (2, 2, 74), (4, 2, 77), (6, 2, 74)],
        [(0, 3, 72), (3, 1, 70), (4, 4, 67)],
        [(0, 2, 72), (2, 1, 69), (3, 1, 72), (4, 2, 77), (6, 2, 81)],
        [(0, 3, 79), (3, 1, 77), (4, 2, 74), (6, 2, 77)],
        [(0, 2, 79), (2, 2, 74), (4, 2, 70), (6, 1, 72), (7, 1, 74)],
        [(0, 6, 72), (6, 1, 67), (7, 1, 69)],
        [(0, 2, 70), (2, 2, 74), (4, 2, 77), (6, 2, 74)],
        [(0, 2, 76), (2, 2, 72), (4, 4, 67)],
        [(0, 2, 69), (2, 2, 72), (4, 2, 76), (6, 2, 81)],
        [(0, 4, 77), (4, 2, 74), (6, 2, 72)],
        [(0, 2, 70), (2, 1, 72), (3, 1, 74), (4, 2, 79), (6, 2, 77)],
        [(0, 2, 76), (2, 2, 74), (4, 2, 72), (6, 2, 70)],
        [(0, 2, 69), (2, 2, 72), (4, 2, 77), (6, 1, 76), (7, 1, 74)],
        [(0, 4, 72), (4, 1, 64), (5, 1, 65), (6, 1, 67), (7, 1, 70)]
    ]

    struct Stereo {
        var left: [Float]
        var right: [Float]
    }

    static func renderLoop(sampleRate sr: Double) -> Stereo {
        let length: Double = bar * Double(bars)
        let eighth: Double = beat * 0.5
        let twoPi: Double = 2.0 * Double.pi
        var rng = AudioRNG(seed: 0xB0BA)

        var bass = Track(duration: length, sampleRate: sr)
        var keys = Track(duration: length, sampleRate: sr)
        var pad = Track(duration: length, sampleRate: sr)
        var padR = Track(duration: length, sampleRate: sr)
        var lead = Track(duration: length, sampleRate: sr)
        var glock = Track(duration: length, sampleRate: sr)
        var drums = Track(duration: length, sampleRate: sr)
        var shaker = Track(duration: length, sampleRate: sr)

        for b in 0..<bars {
            let barStart: Double = Double(b) * bar
            let chord: [Double] = chords[b]
            let root: Double = bassRoots[b]

            // Oom-pah bass: root on 1, fifth on 3, walking pickup into the next bar
            let bassNotes: [(Double, Double)] = [(0, root), (2, root + 7)]
            for (beatPos, note) in bassNotes {
                let f: Double = midiToHz(note)
                var o1 = Osc()
                var o2 = Osc()
                bass.add(at: barStart + beatPos * beat, length: beat * 1.6, wrap: true) { t in
                    let env: Double = Env.ad(t, attack: 0.006, decay: 3.2) * max(0.0, 1.0 - t / (beat * 1.6))
                    return (o1.sine(f, sr) + 0.35 * o2.triangle(f * 2.0, sr)) * env
                }
            }
            if b % 4 == 3 {
                let next: Double = bassRoots[(b + 1) % bars]
                let f: Double = midiToHz(next - 1)
                var o = Osc()
                bass.add(at: barStart + 3.5 * beat, length: eighth, gain: 0.8, wrap: true) { t in
                    return o.sine(f, sr) * Env.ad(t, attack: 0.004, decay: 9.0)
                }
            }

            // Marimba off-beat chord "pah"s on beats 2 and 4 (plus a ghost on the & of 4)
            for (beatPos, gain) in [(1.0, 1.0), (3.0, 1.0), (3.5, 0.45)] {
                for note in chord {
                    let f: Double = midiToHz(note)
                    var o1 = Osc()
                    var o2 = Osc()
                    keys.add(at: barStart + beatPos * beat, length: 0.45, gain: gain, wrap: true) { t in
                        let body: Double = o1.sine(f, sr) * Env.ad(t, attack: 0.002, decay: 9.0)
                        let partial: Double = o2.sine(f * 3.93, sr) * Env.ad(t, attack: 0.001, decay: 30.0) * 0.3
                        return body + partial
                    }
                }
            }

            // Soft pad: detuned saws through a gentle low-pass, slightly different per side
            for note in chord {
                for (side, detune) in [(0, -0.07), (1, 0.07)] {
                    let f: Double = midiToHz(note - 12 + detune)
                    var o = Osc(phase: rng.next())
                    var lp = SVF()
                    let render: (Double) -> Double = { t in
                        let env: Double = Env.ahr(t, attack: 0.35, hold: bar - 0.45, release: 0.4)
                        return lp.process(o.saw(f, sr), cutoff: 900, q: 0.7, sampleRate: sr, mode: .low) * env
                    }
                    if side == 0 {
                        pad.add(at: barStart, length: bar + 0.4, wrap: true, render)
                    } else {
                        padR.add(at: barStart, length: bar + 0.4, wrap: true, render)
                    }
                }
            }

            // Lead: ocarina-like (sine + touch of 3rd harmonic + breath), delayed vibrato
            for (pos, len, note) in melody[b] {
                let f: Double = midiToHz(note)
                let dur: Double = Double(len) * eighth
                var o1 = Osc()
                var o3 = Osc()
                var breath = SVF()
                lead.add(at: barStart + Double(pos) * eighth, length: dur + 0.12, wrap: true) { t in
                    let vibAmt: Double = 0.007 * min(1.0, max(0.0, (t - 0.12) / 0.2))
                    let vib: Double = 1.0 + vibAmt * sin(twoPi * 5.6 * t)
                    let tone: Double = o1.sine(f * vib, sr) + 0.12 * o3.sine(f * 3.0 * vib, sr)
                    let air: Double = breath.process(rng.noise(), cutoff: f * 2.0, q: 3.0, sampleRate: sr, mode: .band) * 0.08
                    let env: Double = Env.ahr(t, attack: 0.025, hold: max(0.0, dur - 0.06), release: 0.12)
                    return (tone + air) * env
                }
                // Glockenspiel doubles the melody an octave up in the second half
                if b >= 8 {
                    var g1 = Osc()
                    var g2 = Osc()
                    glock.add(at: barStart + Double(pos) * eighth, length: 0.8, wrap: true) { t in
                        let body: Double = g1.sine(f * 2.0, sr) * Env.ad(t, attack: 0.001, decay: 5.0)
                        let ping: Double = g2.sine(f * 2.0 * 2.76, sr) * Env.ad(t, attack: 0.001, decay: 18.0) * 0.3
                        return body + ping
                    }
                }
            }

            // Drums: kick on 1 & 3, snare on 2 & 4, fills at the end of each 8-bar phrase
            for beatPos in [0.0, 2.0] {
                var o = Osc()
                drums.add(at: barStart + beatPos * beat, length: 0.3, gain: 1.0, wrap: true) { t in
                    let f: Double = 45.0 + 95.0 * exp(-t * 30.0)
                    return o.sine(f, sr) * Env.ad(t, attack: 0.002, decay: 14.0)
                }
            }
            var snareHits: [(Double, Double)] = [(1.0, 0.8), (3.0, 0.8)]
            if b % 8 == 7 {
                snareHits = [(1.0, 0.8), (2.0, 0.45), (2.5, 0.55), (3.0, 0.7), (3.5, 0.85)]
            }
            for (beatPos, gain) in snareHits {
                var tone = Osc()
                var bp = SVF()
                drums.add(at: barStart + beatPos * beat, length: 0.2, gain: gain * 0.55, wrap: true) { t in
                    let body: Double = tone.sine(190.0, sr) * Env.ad(t, attack: 0.001, decay: 30.0) * 0.6
                    let rattle: Double = bp.process(rng.noise(), cutoff: 3200, q: 0.8, sampleRate: sr, mode: .band) * Env.ad(t, attack: 0.001, decay: 22.0) * 1.6
                    return body + rattle
                }
            }
            for k in 0..<8 {
                var hp = SVF()
                let accent: Double = (k % 2 == 1) ? 1.0 : 0.55
                shaker.add(at: barStart + Double(k) * eighth, length: 0.06, gain: accent * 0.15, wrap: true) { t in
                    return hp.process(rng.noise(), cutoff: 7000, q: 0.8, sampleRate: sr, mode: .high) * Env.ad(t, attack: 0.008, decay: 70.0)
                }
            }
        }

        // Mix with constant-power-ish panning
        let n: Int = bass.samples.count
        var left = [Float](repeating: 0, count: n)
        var right = [Float](repeating: 0, count: n)
        var peak: Double = 0
        var mixL = [Double](repeating: 0, count: n)
        var mixR = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let b: Double = bass.samples[i] * 0.55
            let k: Double = keys.samples[i] * 0.075
            let p: Double = pad.samples[i] * 0.05
            let pR: Double = padR.samples[i] * 0.05
            let l: Double = lead.samples[i] * 0.30
            let g: Double = glock.samples[i] * 0.06
            let d: Double = drums.samples[i] * 0.42
            let s: Double = shaker.samples[i]
            let lv: Double = b + k * 0.65 + p + l * 0.92 + g * 1.1 + d + s * 1.2
            let rv: Double = b + k * 1.15 + pR + l * 1.0 + g * 0.7 + d + s * 0.6
            mixL[i] = lv
            mixR[i] = rv
            peak = max(peak, max(abs(lv), abs(rv)))
        }
        let norm: Double = peak > 0 ? 0.85 / peak : 1.0
        for i in 0..<n {
            left[i] = Float(tanh(mixL[i] * norm * 1.1) / tanh(1.1) * 0.85)
            right[i] = Float(tanh(mixR[i] * norm * 1.1) / tanh(1.1) * 0.85)
        }
        return Stereo(left: left, right: right)
    }

    /// Gentle seaside bed: slow waves of filtered noise. Rendered with a
    /// crossfaded tail so it loops seamlessly.
    static func renderAmbience(sampleRate sr: Double, seconds: Double = 12.0) -> Stereo {
        let fade: Double = 1.5
        var rng = AudioRNG(seed: 0x5EA)
        var l = Track(duration: seconds + fade, sampleRate: sr)
        var r = Track(duration: seconds + fade, sampleRate: sr)
        let twoPi: Double = 2.0 * Double.pi
        for (side, phase) in [(0, 0.0), (1, 1.9)] {
            var lp = SVF()
            var lp2 = SVF()
            let render: (Double) -> Double = { t in
                // Two overlapping swell cycles so it never sounds periodic
                let slow: Double = 0.30 * sin(twoPi * t / 6.0 + phase)
                let fast: Double = 0.15 * sin(twoPi * t / 4.0 + phase * 2.0)
                let swell: Double = 0.55 + slow + fast
                let cutoff: Double = 300.0 + 900.0 * swell * swell
                let n: Double = lp.process(rng.noise(), cutoff: cutoff, q: 0.6, sampleRate: sr, mode: .low)
                return lp2.process(n, cutoff: cutoff * 1.5, q: 0.6, sampleRate: sr, mode: .low) * swell
            }
            if side == 0 {
                l.add(at: 0, length: seconds + fade, render)
            } else {
                r.add(at: 0, length: seconds + fade, render)
            }
        }
        let n: Int = Int(seconds * sr)
        let fadeN: Int = Int(fade * sr)
        var peak: Double = 0
        for i in 0..<l.samples.count { peak = max(peak, max(abs(l.samples[i]), abs(r.samples[i]))) }
        let norm: Double = peak > 0 ? 0.8 / peak : 1.0
        var left = [Float](repeating: 0, count: n)
        var right = [Float](repeating: 0, count: n)
        for i in 0..<n {
            var lv: Double = l.samples[i]
            var rv: Double = r.samples[i]
            if i < fadeN {
                // Crossfade the rendered tail (past `seconds`) into the head
                let x: Double = Double(i) / Double(fadeN)
                lv = lv * x + l.samples[n + i] * (1.0 - x)
                rv = rv * x + r.samples[n + i] * (1.0 - x)
            }
            left[i] = Float(lv * norm)
            right[i] = Float(rv * norm)
        }
        return Stereo(left: left, right: right)
    }
}
