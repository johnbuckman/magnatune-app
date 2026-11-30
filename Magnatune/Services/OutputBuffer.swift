import Foundation
#if targetEnvironment(macCatalyst)
import CoreAudio
#endif

/// On the Mac, asks the output device (headphones, speakers) for the largest I/O buffer it
/// allows, up to 4096 frames, which stops stutter on Bluetooth headphones (the Bose NC 700
/// goes from 512 to 1024 frames). The setting is per-process, so other apps are untouched,
/// and it lasts until the app quits. Re-applied when the output device changes.
///
/// Mac only: on iPhone and iPad, AVPlayer's audio is rendered by a system process, not in
/// the app, so the app's buffer size doesn't reach it (and iOS buffers Bluetooth itself).
enum OutputBuffer {
    static func enlarge() {
        #if targetEnvironment(macCatalyst)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr,
              device != 0 else { return }

        addr.mSelector = kAudioDevicePropertyBufferFrameSizeRange
        var range = AudioValueRange()
        size = UInt32(MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &range) == noErr else { return }

        addr.mSelector = kAudioDevicePropertyBufferFrameSize
        var current: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &current) == noErr else { return }
        var want = UInt32(min(range.mMaximum, 4096))
        guard want > current else { return }
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &want)
        #endif
    }
}
