import AVFoundation
import MediaToolbox
import OpenTuneCore

final class StreamEffectsTap: @unchecked Sendable {
    private enum Layout {
        case unsupported, planar, interleaved
    }

    let relay = EffectsParameterRelay()
    private var layout = Layout.unsupported
    private var channelCount = 0
    private var scratchLeft: UnsafeMutablePointer<Float>?
    private var scratchRight: UnsafeMutablePointer<Float>?
    private var scratchCapacity = 0
    private var renderedFrames: Int64 = 0

    deinit { releaseScratch() }

    var hasRendered: Bool { renderedFrames > 0 }

    struct Source: @unchecked Sendable {
        let asset: AVAsset
    }

    struct Attachment: @unchecked Sendable {
        let mix: AVAudioMix
        let tap: StreamEffectsTap
    }

    private struct Track: @unchecked Sendable {
        let value: AVAssetTrack?
    }

    static func make(for source: Source, timeout: Duration = .seconds(3)) async -> Attachment? {
        let track = await withTaskGroup(of: Track.self) { group in
            group.addTask { Track(value: try? await source.asset.loadTracks(withMediaType: .audio).first) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return Track(value: nil)
            }
            let first = await group.next()
            group.cancelAll()
            return first ?? Track(value: nil)
        }
        guard let value = track.value, let made = audioMix(for: value) else { return nil }
        return Attachment(mix: made.mix, tap: made.tap)
    }

    static func audioMix(for track: AVAssetTrack) -> (mix: AVAudioMix, tap: StreamEffectsTap)? {
        let context = StreamEffectsTap()
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(context).toOpaque(),
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: { tap in
                Unmanaged<StreamEffectsTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, maxFrames, format in
                Unmanaged<StreamEffectsTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .prepare(maxFrames: Int(maxFrames), format: format.pointee)
            },
            unprepare: { _ in },
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr else { return }
                Unmanaged<StreamEffectsTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .process(bufferList, frames: Int(framesOut.pointee))
            }
        )
        var created: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &created)
        guard status == noErr, let created else {
            if status != noErr { Unmanaged.passUnretained(context).release() }
            return nil
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = created
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return (mix, context)
    }

    private func releaseScratch() {
        scratchLeft?.deallocate()
        scratchRight?.deallocate()
        scratchLeft = nil
        scratchRight = nil
        scratchCapacity = 0
    }

    private func prepare(maxFrames: Int, format: AudioStreamBasicDescription) {
        releaseScratch()
        let isFloat = format.mFormatID == kAudioFormatLinearPCM
            && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mBitsPerChannel == 32
            && format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0
        channelCount = Int(format.mChannelsPerFrame)
        guard isFloat, channelCount >= 1, channelCount <= 2 else {
            layout = .unsupported
            return
        }
        if format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 || channelCount == 1 {
            layout = .planar
        } else {
            layout = .interleaved
            let capacity = max(maxFrames, 4_096)
            scratchLeft = .allocate(capacity: capacity)
            scratchRight = .allocate(capacity: capacity)
            scratchCapacity = capacity
        }
        relay.prepare(sampleRate: format.mSampleRate)
    }

    private func process(_ bufferList: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard frames > 0 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        switch layout {
        case .unsupported:
            return
        case .planar:
            guard buffers.count >= 1, let left = buffers[0].mData else { return }
            let right = buffers.count > 1 ? buffers[1].mData : nil
            relay.render(
                left: left.assumingMemoryBound(to: Float.self),
                right: right?.assumingMemoryBound(to: Float.self),
                frames: min(frames, Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size)
            )
        case .interleaved:
            guard buffers.count >= 1, let data = buffers[0].mData, let left = scratchLeft, let right = scratchRight else { return }
            let samples = data.assumingMemoryBound(to: Float.self)
            let count = min(frames, scratchCapacity, Int(buffers[0].mDataByteSize) / (2 * MemoryLayout<Float>.size))
            for i in 0..<count {
                left[i] = samples[2 * i]
                right[i] = samples[2 * i + 1]
            }
            relay.render(left: left, right: right, frames: count)
            for i in 0..<count {
                samples[2 * i] = left[i]
                samples[2 * i + 1] = right[i]
            }
        }
        renderedFrames &+= Int64(frames)
    }

    var processesAudio: Bool { layout != .unsupported }
}
