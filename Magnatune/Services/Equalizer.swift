import Foundation
import Combine
import os
import Accelerate
import QuartzCore

/// 10-band graphic equalizer (Settings → Equalizer). The same bands, presets and filter math
/// as the web player and the Android app: the shared spec is docs/equalizer.md in the navim4
/// repo (johnbuckman/magnatune4) — change it there first.
///
/// The audio itself is filtered inside the MTAudioProcessingTap that ChannelTap installs on
/// every AVPlayerItem (both crossfade players, streams and offline files). This class is the
/// main-thread model; it publishes the current gains to the real-time tap through
/// `EQRealtime`, a lock the audio thread only ever *tries* to take.
@MainActor
final class Equalizer: ObservableObject {
    static let shared = Equalizer()

    static var bands: [Double] { EQSpec.bands }
    static let minDb = -12.0, maxDb = 12.0
    static let boostMin = -24.0, boostMax = 12.0
    static let presets: [(name: String, gains: [Double])] = [
        ("Flat", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        ("Bass Boost", [6, 5, 4, 2, 0.5, 0, 0, 0, 0, 0]),
        ("Bass Reducer", [-6, -5, -4, -2, -0.5, 0, 0, 0, 0, 0]),
        ("Treble Boost", [0, 0, 0, 0, 0, 0.5, 2, 4, 5, 6]),
        ("Treble Reducer", [0, 0, 0, 0, 0, -0.5, -2, -4, -5, -6]),
        ("Vocal", [-2, -2, -1, 0, 2, 3.5, 3.5, 2, 0, -1]),
        ("Classical", [3, 2.5, 1.5, 0, 0, 0, 0, 1, 2, 3]),
        ("Jazz", [3, 2, 1, 1.5, -1, -1, 0, 1, 2, 3]),
        ("Rock", [4.5, 3.5, 2, 0, -1, -1, 0.5, 2.5, 3.5, 4]),
        ("Pop", [-1, 0, 1.5, 3, 3.5, 2.5, 0.5, -0.5, -1, -1]),
        ("Electronic", [4.5, 4, 1.5, 0, -1.5, 1, 0.5, 1, 4, 4.5]),
        ("Acoustic", [3, 3, 2, 1, 1.5, 1, 2, 2.5, 2, 1.5]),
        ("Loudness", [6, 4, 1, 0, 0, 0, 0, 1, 3, 4]),
        ("Late Night", [-4, -3, -1, 0, 1, 2, 2, 1, 0, -1]),
        ("Small Speakers", [-6, -4, 0, 3, 2, 1, 0, 1, 2, 1]),
    ]
    static let customName = "Custom"

    struct UserPreset: Codable, Equatable, Identifiable {
        var name: String
        var gains: [Double]
        var id: String { name }
    }
    /// Stored as JSON under `eq.state`, the same shape as the web's localStorage value.
    struct State: Codable, Equatable {
        var enabled = false
        var gains: [Double] = Array(repeating: 0, count: 10)
        var preset = "Flat"
        var boost = 0.0                  // Overall boost, dB (pre-gain before the bands)
        var user: [UserPreset] = []

        init() {}
        // tolerant decoding: a missing key keeps its default (e.g. state saved before `boost`)
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: CodingKeys.self)
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
            gains = try c.decodeIfPresent([Double].self, forKey: .gains) ?? Array(repeating: 0, count: 10)
            preset = try c.decodeIfPresent(String.self, forKey: .preset) ?? "Flat"
            boost = try c.decodeIfPresent(Double.self, forKey: .boost) ?? 0
            user = try c.decodeIfPresent([UserPreset].self, forKey: .user) ?? []
        }
    }
    private static let defaultsKey = "eq.state"

    @Published private(set) var state: State

    /// True while the Equalizer screen is open: the tap is installed even with EQ off, so the
    /// live spectrum has samples to show (AudioPlayer rebuilds the mixes when it turns on).
    private(set) var spectrumWanted = false
    func setSpectrumWanted(_ on: Bool) {
        guard on != spectrumWanted else { return }
        spectrumWanted = on
        EQSpectrumFeed.shared.active = on
        if on && !state.enabled { enabledChanged.send(false) }   // install the tap now
    }

    /// Fired when `enabled` flips: AudioPlayer rebuilds the current items' audio mixes, since
    /// the tap is only installed while it's needed (EQ on, or a stereo-pair channel mode).
    let enabledChanged = PassthroughSubject<Bool, Never>()

    private init() {
        var s = State()
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(State.self, from: data) {
            s = saved
            if s.gains.count != 10 { s.gains = Array(repeating: 0, count: 10) }
            s.gains = s.gains.map(Self.clamp)
            s.boost = Self.clampBoost(s.boost)
            s.user = s.user.filter { $0.gains.count == 10 }
        }
        state = s
        publish()
    }

    // MARK: Reading

    var isEnabled: Bool { state.enabled }
    var label: String { state.enabled ? state.preset : "Off" }
    func userPreset(_ name: String) -> UserPreset? { state.user.first { $0.name == name } }
    static func builtin(_ name: String) -> [Double]? { presets.first { $0.name == name }?.gains }
    var isUserPresetSelected: Bool { userPreset(state.preset) != nil }

    /// The preset whose gains equal `g` exactly (user presets first), else "Custom".
    func name(for g: [Double]) -> String {
        if let u = state.user.first(where: { $0.gains == g }) { return u.name }
        return Self.presets.first(where: { $0.gains == g })?.name ?? Self.customName
    }

    static func clamp(_ g: Double) -> Double { max(minDb, min(maxDb, (g * 2).rounded() / 2)) }
    static func clampBoost(_ g: Double) -> Double { max(boostMin, min(boostMax, (g * 2).rounded() / 2)) }

    // MARK: Filter math (RBJ cookbook peaking — identical to Web Audio's "peaking" biquad)

    /// Combined magnitude response, in dB, at frequency f (fs 48 kHz): the curve.
    static func responseDb(_ gains: [Double], at f: Double, fs: Double = 48000) -> Double {
        let w = 2 * Double.pi * f / fs
        let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        var db = 0.0
        for (i, f0) in bands.enumerated() where gains[i] != 0 && f0 < 0.45 * fs {
            let (b0, b1, b2, a1, a2) = EQSpec.coefficients(f0: f0, gainDb: gains[i], fs: fs)
            let nr = b0 + b1 * c1 + b2 * c2, ni = -(b1 * s1 + b2 * s2)
            let dr = 1 + a1 * c1 + a2 * c2, di = -(a1 * s1 + a2 * s2)
            db += 10 * log10((nr * nr + ni * ni) / (dr * dr + di * di))
        }
        return db
    }

    static func frequencyGrid(_ n: Int = 128) -> [Double] {
        (0..<n).map { 20 * pow(1000, Double($0) / Double(n - 1)) }
    }

    /// Pre-gain in dB applied before the filters: the Overall boost (only while EQ is on).
    var preGainDb: Double { state.enabled ? state.boost : 0 }
    /// The biggest band boost; "Avoid distortion" sets the Overall boost to minus this.
    var maxBoost: Double { max(0, state.gains.max() ?? 0) }

    // MARK: Actions

    func setEnabled(_ on: Bool) {
        guard on != state.enabled else { return }
        state.enabled = on
        changed()
        enabledChanged.send(on)
    }

    func setGain(_ i: Int, _ g: Double) {
        let v = Self.clamp(g)
        guard state.gains[i] != v else { return }
        state.gains[i] = v
        state.preset = name(for: state.gains)
        changed()
    }

    func usePreset(_ name: String) {
        guard let g = userPreset(name)?.gains ?? Self.builtin(name) else { return }
        state.gains = g
        state.preset = name
        changed()
    }

    func setBoost(_ db: Double) {
        let v = Self.clampBoost(db)
        guard v != state.boost else { return }
        state.boost = v
        changed()
    }
    func avoidDistortion() { setBoost(-maxBoost) }

    enum NameError: Error, Equatable { case invalid, builtin, exists }

    private func check(_ name: String, allowing current: String? = nil) -> Result<String, NameError> {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty || n.count > 40 { return .failure(.invalid) }
        if n == Self.customName || Self.builtin(n) != nil { return .failure(.builtin) }
        if n != current, userPreset(n) != nil { return .failure(.exists) }
        return .success(n)
    }

    /// Saves the current sliders under `name`. `.exists` means ask, then call with overwrite.
    @discardableResult
    func saveAs(_ name: String, overwrite: Bool = false) -> NameError? {
        switch check(name, allowing: overwrite ? name.trimmingCharacters(in: .whitespacesAndNewlines) : nil) {
        case .failure(let e): return e
        case .success(let n):
            if let i = state.user.firstIndex(where: { $0.name == n }) { state.user[i].gains = state.gains }
            else { state.user.append(UserPreset(name: n, gains: state.gains)) }
            state.preset = n
            changed()
            return nil
        }
    }

    @discardableResult
    func rename(_ old: String, to name: String) -> NameError? {
        guard let i = state.user.firstIndex(where: { $0.name == old }) else { return .invalid }
        switch check(name, allowing: old) {
        case .failure(let e): return e
        case .success(let n):
            state.user[i].name = n
            if state.preset == old { state.preset = n }
            changed()
            return nil
        }
    }

    func delete(_ name: String) {
        state.user.removeAll { $0.name == name }
        if state.preset == name { state.preset = self.name(for: state.gains) }
        changed()
    }

    // MARK: Persistence + hand-off to the audio thread

    private func changed() {
        if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
        publish()
    }

    private func publish() {
        EQRealtime.shared.update(enabled: state.enabled,
                                 gains: state.gains,
                                 preGain: pow(10, preGainDb / 20))
    }
}

/// Band layout + filter math, usable from any thread (the tap runs on the audio thread).
enum EQSpec {
    static let bands: [Double] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let q = 1.41

    /// Normalised RBJ-cookbook peaking coefficients b0, b1, b2, a1, a2 (identical to Web
    /// Audio's "peaking" BiquadFilterNode).
    static func coefficients(f0: Double, gainDb: Double, fs: Double) -> (Double, Double, Double, Double, Double) {
        let A = pow(10, gainDb / 40), w0 = 2 * Double.pi * f0 / fs
        let alpha = sin(w0) / (2 * q), c = cos(w0)
        let a0 = 1 + alpha / A
        return ((1 + alpha * A) / a0, -2 * c / a0, (1 - alpha * A) / a0, -2 * c / a0, (1 - alpha / A) / a0)
    }
}

/// The equalizer settings as the real-time audio thread sees them. The main thread writes
/// under the lock; the tap's process callback only *tries* the lock (never blocks on the
/// audio thread) and re-reads when `generation` has moved on.
final class EQRealtime: @unchecked Sendable {
    static let shared = EQRealtime()

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var enabled = false
    private var gains = [Double](repeating: 0, count: 10)
    private var preGain = 1.0
    private var generation: UInt64 = 1

    private init() {
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    func update(enabled: Bool, gains: [Double], preGain: Double) {
        os_unfair_lock_lock(lock)
        self.enabled = enabled
        for i in 0..<10 { self.gains[i] = gains[i] }
        self.preGain = preGain
        generation &+= 1
        os_unfair_lock_unlock(lock)
    }

    /// Audio thread. If the settings changed since `seen`, copies them into `gainsOut`
    /// (10 doubles) and returns the new generation; returns nil when nothing changed or the
    /// lock is busy (try again next buffer).
    func snapshot(ifNewerThan seen: UInt64, gainsOut: UnsafeMutablePointer<Double>,
                  enabledOut: inout Bool, preGainOut: inout Double) -> UInt64? {
        guard os_unfair_lock_trylock(lock) else { return nil }
        defer { os_unfair_lock_unlock(lock) }
        guard generation != seen else { return nil }
        for i in 0..<10 { gainsOut[i] = gains[i] }
        enabledOut = enabled
        preGainOut = preGain
        return generation
    }
}

/// Per-tap filter state: 10 cascaded peaking biquads per channel (transposed direct form II),
/// allocated in the tap's prepare callback, used only on the audio thread.
final class EQProcessor {
    private let channels: Int
    private let sampleRate: Double
    private var seen: UInt64 = 0
    private var enabled = false
    private var preGain = 1.0
    private let gains = UnsafeMutablePointer<Double>.allocate(capacity: 10)
    private let coef = UnsafeMutablePointer<Double>.allocate(capacity: 50)      // 10 × (b0 b1 b2 a1 a2)
    private let active = UnsafeMutablePointer<Bool>.allocate(capacity: 10)
    private let z: UnsafeMutablePointer<Double>                                 // channels × 10 × 2

    init(channels: Int, sampleRate: Double) {
        self.channels = max(1, channels)
        self.sampleRate = sampleRate > 0 ? sampleRate : 44100
        z = .allocate(capacity: self.channels * 20)
        z.initialize(repeating: 0, count: self.channels * 20)
        gains.initialize(repeating: 0, count: 10)
        coef.initialize(repeating: 0, count: 50)
        active.initialize(repeating: false, count: 10)
    }

    deinit {
        z.deallocate(); gains.deallocate(); coef.deallocate(); active.deallocate()
    }

    private func refresh() {
        guard let g = EQRealtime.shared.snapshot(ifNewerThan: seen, gainsOut: gains,
                                                 enabledOut: &enabled, preGainOut: &preGain) else { return }
        seen = g
        for b in 0..<10 {
            let f0 = EQSpec.bands[b]
            active[b] = gains[b] != 0 && f0 < 0.45 * sampleRate
            guard active[b] else { continue }
            let (b0, b1, b2, a1, a2) = EQSpec.coefficients(f0: f0, gainDb: gains[b], fs: sampleRate)
            coef[b * 5] = b0; coef[b * 5 + 1] = b1; coef[b * 5 + 2] = b2; coef[b * 5 + 3] = a1; coef[b * 5 + 4] = a2
        }
    }

    /// Filters `frames` Float32 samples of channel `ch` in place; `stride` = 1 for
    /// non-interleaved buffers, the channel count for interleaved ones.
    func process(_ p: UnsafeMutablePointer<Float>, frames: Int, channel ch: Int, stride: Int) {
        if ch == 0 { refresh() }
        guard enabled, ch < channels else { return }
        let pre = preGain
        let zc = z + ch * 20
        for i in 0..<frames {
            var x = Double(p[i * stride]) * pre
            for b in 0..<10 where active[b] {
                let c = coef + b * 5, s = zc + b * 2
                let y = c[0] * x + s[0]
                s[0] = c[1] * x - c[3] * y + s[1]
                s[1] = c[2] * x - c[4] * y
                x = y
            }
            p[i * stride] = Float(x)
        }
    }
}

/// Post-EQ samples for the Equalizer screen's live spectrum. The tap writes a mono mix into a
/// ring buffer (only while `active`, and only if the lock is free: a skipped buffer just costs
/// the display a few ms); the main thread copies out the latest samples to analyse.
final class EQSpectrumFeed: @unchecked Sendable {
    static let shared = EQSpectrumFeed()
    static let size = 16384

    var active = false                                   // benign race: read on the audio thread
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let ring = UnsafeMutablePointer<Float>.allocate(capacity: EQSpectrumFeed.size)
    private var pos = 0
    private var sampleRate = 44100.0
    private var lastWrite: CFTimeInterval = 0

    private init() {
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        ring.initialize(repeating: 0, count: Self.size)
    }

    /// Audio thread. `p` points at channel 0 of `frames` frames; `stride` 1 = non-interleaved
    /// (`p2` then points at channel 1, or nil for mono), else the interleaved channel count.
    func write(_ p: UnsafePointer<Float>, _ p2: UnsafePointer<Float>?, frames: Int, stride: Int, channels: Int, sampleRate sr: Double) {
        guard active, frames > 0, os_unfair_lock_trylock(lock) else { return }
        defer { os_unfair_lock_unlock(lock) }
        sampleRate = sr
        for i in 0..<frames {
            var v = p[i * stride]
            if stride == 1 { if let p2 { v = (v + p2[i]) * 0.5 } }
            else if channels > 1 { v = (v + p[i * stride + 1]) * 0.5 }
            ring[pos] = v
            pos = (pos + 1) & (Self.size - 1)
        }
        lastWrite = CACurrentMediaTime()
    }

    /// Main thread: the latest `n` samples (oldest first) and the sample rate; nil when no audio
    /// has arrived for 0.25 s (paused / stopped).
    func latest(_ n: Int, into out: UnsafeMutablePointer<Float>) -> Double? {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        guard CACurrentMediaTime() - lastWrite < 0.25 else { return nil }
        var j = (pos - n) & (Self.size - 1)
        for i in 0..<n { out[i] = ring[j]; j = (j + 1) & (Self.size - 1) }
        return sampleRate
    }
}

/// The spectrum display's analysis, the same as the web player's: an 8192-point FFT (Blackman
/// window, magnitudes / N, smoothed 0.55 over time) summed into 31 third-octave bands
/// (20 Hz–20 kHz), each mapped −72…−6 dB → 0…1, with fast attack, slow release and peak caps.
final class EQSpectrumMeter {
    static let bandCount = 31
    static let bands: [Double] = (0..<bandCount).map { 20 * pow(2, Double($0) / 3) }
    private let n = 8192
    private let setup: vDSP_DFT_Setup
    private var input: [Float], window: [Float], re: [Float], im: [Float], outRe: [Float], outIm: [Float], mag: [Float]
    private(set) var levels = [Float](repeating: 0, count: bandCount)
    private(set) var peaks = [Float](repeating: 0, count: bandCount)
    private var peakTime = [CFTimeInterval](repeating: 0, count: bandCount)

    init() {
        setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(n), .FORWARD)!
        input = [Float](repeating: 0, count: n)
        window = [Float](repeating: 0, count: n)
        vDSP_blkman_window(&window, vDSP_Length(n), 0)
        re = [Float](repeating: 0, count: n / 2); im = re; outRe = re; outIm = re
        mag = [Float](repeating: 0, count: n / 2)
    }
    deinit { vDSP_DFT_DestroySetup(setup) }

    /// Advance one frame; returns false when everything has fallen to zero (nothing to draw).
    func step(now: CFTimeInterval) -> Bool {
        let sr: Double? = input.withUnsafeMutableBufferPointer { EQSpectrumFeed.shared.latest(n, into: $0.baseAddress!) }
        var raw = [Float](repeating: 0, count: Self.bandCount)
        if let sr {
            vDSP_vmul(input, 1, window, 1, &input, 1, vDSP_Length(n))
            for i in 0..<(n / 2) { re[i] = input[2 * i]; im[i] = input[2 * i + 1] }
            vDSP_DFT_Execute(setup, re, im, &outRe, &outIm)
            let scale = 1 / Float(2 * n)                  // vDSP's real DFT is 2× the true DFT
            mag[0] = abs(outRe[0]) * scale
            for k in 1..<(n / 2) {
                let m = (outRe[k] * outRe[k] + outIm[k] * outIm[k]).squareRoot() * scale
                mag[k] = 0.55 * mag[k] + 0.45 * m
            }
            let bin = sr / Double(n), last = n / 2 - 1
            for (i, f) in Self.bands.enumerated() {
                let lo = f / pow(2, 1.0 / 6), hi = f * pow(2, 1.0 / 6)
                let k0 = min(last, max(1, Int(lo / bin))), k1 = max(k0, min(last, Int((hi / bin).rounded(.up))))
                var p: Float = 0
                for k in k0...k1 { p += mag[k] * mag[k] }
                let db = 10 * log10(p + 1e-12)
                raw[i] = max(0, min(1, (db + 72) / 66))
            }
        } else {
            for k in 0..<(n / 2) { mag[k] = 0 }
        }
        var any = false
        for i in 0..<Self.bandCount {
            levels[i] = raw[i] > levels[i] ? raw[i] : max(raw[i], levels[i] - 0.025)
            if levels[i] >= peaks[i] { peaks[i] = levels[i]; peakTime[i] = now }
            else if now - peakTime[i] > 0.6 { peaks[i] = max(levels[i], peaks[i] - 0.012) }
            if levels[i] > 0.001 || peaks[i] > 0.001 { any = true }
        }
        return any
    }
}
