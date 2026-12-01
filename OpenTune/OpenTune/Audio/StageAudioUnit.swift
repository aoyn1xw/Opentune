import AVFoundation
import AudioToolbox
import OpenTuneCore
import os

final class EffectsParameterRelay: @unchecked Sendable {
    private let lock: os_unfair_lock_t
    private let pending: UnsafeMutablePointer<Float>
    private let count = EffectsKernelParameter.count
    private var dirty = false
    private let kernel = EffectsKernel()

    init() {
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        pending = .allocate(capacity: count)
        pending.initialize(repeating: 0, count: count)
        pending[EffectsKernelParameter.width] = 1
    }

    deinit {
        lock.deinitialize(count: 1)
        lock.deallocate()
        pending.deallocate()
    }

    func submit(_ values: [Float]) {
        guard values.count >= count else { return }
        os_unfair_lock_lock(lock)
        for i in 0..<count { pending[i] = values[i] }
        dirty = true
        os_unfair_lock_unlock(lock)
    }

    func prepare(sampleRate: Double) {
        os_unfair_lock_lock(lock)
        kernel.prepare(sampleRate: sampleRate)
        kernel.setTarget(pending)
        dirty = false
        os_unfair_lock_unlock(lock)
    }

    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frames: Int) {
        if os_unfair_lock_trylock(lock) {
            if dirty {
                kernel.setTarget(pending)
                dirty = false
            }
            os_unfair_lock_unlock(lock)
        }
        kernel.process(left: left, right: right, frames: frames)
    }
}

final class StageAudioUnit: AUAudioUnit {
    static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: 0x6f74_5374,
        componentManufacturer: 0x4f70_546e,
        componentFlags: 0,
        componentFlagsMask: 0
    )

    private static let registration: Void = {
        AUAudioUnit.registerSubclass(StageAudioUnit.self, as: componentDescription, name: "OpenTune: Stage", version: 1)
    }()

    static func makeNode() -> (node: AVAudioUnitEffect, relay: EffectsParameterRelay)? {
        _ = registration
        let node = AVAudioUnitEffect(audioComponentDescription: componentDescription)
        guard let unit = node.auAudioUnit as? StageAudioUnit else { return nil }
        return (node, unit.relay)
    }

    private final class RenderState: @unchecked Sendable {
        var list: UnsafeMutableAudioBufferListPointer?
        var channels: [UnsafeMutablePointer<Float>] = []
        var capacity: AUAudioFrameCount = 0
        var processes = false

        func release() {
            for channel in channels { channel.deallocate() }
            channels = []
            if let list { free(list.unsafeMutablePointer) }
            list = nil
            capacity = 0
            processes = false
        }

        deinit { release() }
    }

    let relay = EffectsParameterRelay()
    private let state = RenderState()
    private let inputBus: AUAudioUnitBus
    private let outputBus: AUAudioUnitBus
    private var inputBusArray: AUAudioUnitBusArray?
    private var outputBusArray: AUAudioUnitBusArray?

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }
        inputBus = try AUAudioUnitBus(format: format)
        outputBus = try AUAudioUnitBus(format: format)
        try super.init(componentDescription: componentDescription, options: options)
        inputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
        outputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
        maximumFramesToRender = 4_096
    }

    override var inputBusses: AUAudioUnitBusArray { inputBusArray ?? super.inputBusses }
    override var outputBusses: AUAudioUnitBusArray { outputBusArray ?? super.outputBusses }
    override var canProcessInPlace: Bool { true }

    override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        state.release()
        let format = outputBus.format
        let channelCount = Int(inputBus.format.channelCount)
        let list = AudioBufferList.allocate(maximumBuffers: max(1, channelCount))
        state.channels = (0..<max(1, channelCount)).map { _ in
            let memory = UnsafeMutablePointer<Float>.allocate(capacity: Int(maximumFramesToRender))
            memory.initialize(repeating: 0, count: Int(maximumFramesToRender))
            return memory
        }
        state.list = list
        state.capacity = maximumFramesToRender
        state.processes = format.commonFormat == .pcmFormatFloat32 && !format.isInterleaved
            && inputBus.format.commonFormat == .pcmFormatFloat32 && !inputBus.format.isInterleaved
            && format.channelCount == inputBus.format.channelCount && channelCount <= 2
        relay.prepare(sampleRate: format.sampleRate)
    }

    override func deallocateRenderResources() {
        state.release()
        super.deallocateRenderResources()
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        let state = self.state
        let relay = self.relay
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pullInputBlock else { return kAudioUnitErr_NoConnection }
            guard let list = state.list, frameCount <= state.capacity else { return kAudioUnitErr_TooManyFramesToProcess }
            let byteSize = UInt32(frameCount) * UInt32(MemoryLayout<Float>.size)
            list.count = state.channels.count
            for i in 0..<state.channels.count {
                list[i] = AudioBuffer(mNumberChannels: 1, mDataByteSize: byteSize, mData: UnsafeMutableRawPointer(state.channels[i]))
            }
            var flags = AudioUnitRenderActionFlags()
            let status = pullInputBlock(&flags, timestamp, frameCount, 0, list.unsafeMutablePointer)
            guard status == noErr else { return status }
            let output = UnsafeMutableAudioBufferListPointer(outputData)
            for i in 0..<output.count {
                let source = list[min(i, list.count - 1)]
                if output[i].mData == nil {
                    output[i].mData = source.mData
                    output[i].mDataByteSize = byteSize
                } else {
                    if let destination = output[i].mData, let data = source.mData, destination != data {
                        memcpy(destination, data, Int(min(output[i].mDataByteSize, source.mDataByteSize)))
                    }
                    output[i].mDataByteSize = min(output[i].mDataByteSize, byteSize)
                }
            }
            guard state.processes, output.count > 0, let left = output[0].mData else { return noErr }
            let availableFrames = Int(output[0].mDataByteSize) / MemoryLayout<Float>.size
            let renderFrames = min(Int(frameCount), availableFrames)
            guard renderFrames > 0 else { return noErr }
            let right = output.count > 1 ? output[1].mData : nil
            relay.render(
                left: left.assumingMemoryBound(to: Float.self),
                right: right?.assumingMemoryBound(to: Float.self),
                frames: renderFrames
            )
            return noErr
        }
    }
}
