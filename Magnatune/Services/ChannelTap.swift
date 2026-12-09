import Foundation
import AVFoundation
import MediaToolbox
import CoreAudio

/// Which channel of a stereo track this device plays. `.left` / `.right` copy that one
/// channel to BOTH of this device's speakers, so two iPads side by side can act as the left
/// and right speakers of one stereo pair (see StereoPair.swift). `.normal` = untouched stereo.
enum ChannelMode: String, CaseIterable, Identifiable {
    case normal, left, right
    var id: String { rawValue }
    var label: String {
        switch self {
        case .normal: return "Stereo"
        case .left: return "Left only"
        case .right: return "Right only"
        }
    }
    var opposite: ChannelMode {
        switch self {
        case .left: return .right
        case .right: return .left
        case .normal: return .normal
        }
    }
    static let defaultsKey = "audio.channelMode"
}

/// Builds an AVAudioMix whose MTAudioProcessingTap (a) duplicates one channel of a stereo item
/// into the other (stereo pair) and/or (b) runs the 10-band equalizer (Equalizer.swift).
/// Works on file and progressive-HTTP assets (all Magnatune audio); a mono source gets the EQ
/// but no channel copy.
enum ChannelTap {
    /// Returns nil when neither is needed — `.normal` channel mode and EQ off — so ordinary
    /// playback carries no tap at all; also nil when the asset has no audio track or the tap
    /// can't be created. EQ gain changes reach a live tap directly (EQRealtime); only turning
    /// EQ on/off needs a new mix (AudioPlayer.applyAudioMixToCurrentItems).
    @MainActor
    static func audioMix(for asset: AVAsset, mode: ChannelMode) async -> AVAudioMix? {
        let eq = Equalizer.shared.isEnabled || Equalizer.shared.spectrumWanted   // spectrum needs the tap too
        guard mode != .normal || eq,
              let track = try? await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let ctx = TapContext(sourceChannel: mode == .normal ? nil : (mode == .left ? 0 : 1), eq: eq)
        let info = Unmanaged.passRetained(ctx).toOpaque()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: info,
            init: tapInit, finalize: tapFinalize, prepare: tapPrepare, unprepare: nil, process: tapProcess)
        var tap: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                             kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard err == noErr, let tap else {
            Unmanaged<TapContext>.fromOpaque(info).release()
            return nil
        }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }
}

/// Per-tap state, owned by the tap (released in finalize). Written in prepare, read on the
/// real-time audio thread in process.
private final class TapContext {
    let sourceChannel: Int?          // nil = no channel copy
    let wantsEQ: Bool
    var channels = 0
    var interleaved = false
    var bytesPerSample = 4
    var sampleRate = 44100.0
    var eq: EQProcessor?             // made in prepare when the format is Float32
    init(sourceChannel: Int?, eq: Bool) { self.sourceChannel = sourceChannel; self.wantsEQ = eq }
}

private func context(_ tap: MTAudioProcessingTap) -> TapContext {
    Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
}

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storageOut in
    storageOut.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
    let ctx = context(tap)
    let f = format.pointee
    ctx.channels = Int(f.mChannelsPerFrame)
    ctx.interleaved = (f.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
    ctx.bytesPerSample = max(1, Int(f.mBitsPerChannel) / 8)
    ctx.sampleRate = f.mSampleRate > 0 ? f.mSampleRate : 44100
    let isFloat32 = (f.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && f.mBitsPerChannel == 32
    ctx.eq = ctx.wantsEQ && isFloat32 ? EQProcessor(channels: ctx.channels, sampleRate: f.mSampleRate) : nil
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, frames, _, bufferList, framesOut, flagsOut in
    guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr else { return }
    let ctx = context(tap)
    let abl = UnsafeMutableAudioBufferListPointer(bufferList)
    defer { if let eq = ctx.eq { runEQ(eq, abl, frames: Int(framesOut.pointee), ctx: ctx) } }
    guard ctx.channels == 2, let src = ctx.sourceChannel else { return }   // mono / surround / EQ only: no copy
    let dst = 1 - src
    if !ctx.interleaved {
        guard abl.count >= 2, let s = abl[src].mData, let d = abl[dst].mData else { return }
        memcpy(d, s, Int(min(abl[src].mDataByteSize, abl[dst].mDataByteSize)))
    } else {
        guard abl.count >= 1, let base = abl[0].mData else { return }
        let bps = ctx.bytesPerSample
        let n = Int(framesOut.pointee)
        let p = base.assumingMemoryBound(to: UInt8.self)
        for i in 0..<n {
            let frame = p + i * 2 * bps
            memcpy(frame + dst * bps, frame + src * bps, bps)
        }
    }
}

/// Equalizer pass over a Float32 buffer list (after any channel copy).
private func runEQ(_ eq: EQProcessor, _ abl: UnsafeMutableAudioBufferListPointer, frames: Int, ctx: TapContext) {
    guard frames > 0 else { return }
    if ctx.interleaved {
        guard abl.count >= 1, let base = abl[0].mData else { return }
        let p = base.assumingMemoryBound(to: Float.self)
        for ch in 0..<ctx.channels { eq.process(p + ch, frames: frames, channel: ch, stride: ctx.channels) }
        EQSpectrumFeed.shared.write(p, nil, frames: frames, stride: ctx.channels, channels: ctx.channels, sampleRate: ctx.sampleRate)
    } else {
        for ch in 0..<min(abl.count, ctx.channels) {
            guard let d = abl[ch].mData else { continue }
            eq.process(d.assumingMemoryBound(to: Float.self), frames: frames, channel: ch, stride: 1)
        }
        guard abl.count >= 1, let d0 = abl[0].mData else { return }
        let d1 = abl.count >= 2 && ctx.channels >= 2 ? abl[1].mData.map { UnsafePointer($0.assumingMemoryBound(to: Float.self)) } : nil
        EQSpectrumFeed.shared.write(d0.assumingMemoryBound(to: Float.self), d1, frames: frames, stride: 1, channels: ctx.channels, sampleRate: ctx.sampleRate)
    }
}
