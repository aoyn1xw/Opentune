import AVFoundation
import OpenTuneCore

struct EngineTransition: @unchecked Sendable {
    let mixStartFrame: AVAudioFramePosition
    let overlap: AVAudioPCMBuffer
    let fadeIn: AVAudioPCMBuffer?
    let entryFrame: AVAudioFramePosition
    let plan: TransitionPlan

    var handoverFrame: AVAudioFramePosition { mixStartFrame + AVAudioFramePosition(overlap.frameLength) }
    var resumeFrame: AVAudioFramePosition { entryFrame + AVAudioFramePosition(fadeIn?.frameLength ?? 0) }
}

enum TransitionMixBuilder {
    static func read(_ file: AVAudioFile, from start: AVAudioFramePosition, frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer? {
        guard frames > 0, start >= 0, start < file.length,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return nil }
        file.framePosition = start
        let wanted = AVAudioFrameCount(min(AVAudioFramePosition(frames), file.length - start))
        while buffer.frameLength < wanted {
            let before = buffer.frameLength
            guard let chunk = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: min(32_768, wanted - before)) else { break }
            try file.read(into: chunk, frameCount: chunk.frameCapacity)
            guard chunk.frameLength > 0, let source = chunk.floatChannelData, let target = buffer.floatChannelData else { break }
            for channel in 0..<Int(file.processingFormat.channelCount) {
                memcpy(target[channel] + Int(before), source[channel], Int(chunk.frameLength) * MemoryLayout<Float>.size)
            }
            buffer.frameLength = before + chunk.frameLength
        }
        return buffer.frameLength > 0 ? buffer : nil
    }

    static func slice(_ buffer: AVAudioPCMBuffer, from offset: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard offset < buffer.frameLength,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength - offset),
              let source = buffer.floatChannelData, let target = copy.floatChannelData else { return nil }
        let frames = buffer.frameLength - offset
        for channel in 0..<Int(buffer.format.channelCount) {
            memcpy(target[channel], source[channel] + Int(offset), Int(frames) * MemoryLayout<Float>.size)
        }
        copy.frameLength = frames
        return copy
    }

    static func build(outgoing: URL, incoming: URL, plan: TransitionPlan) -> EngineTransition? {
        guard let out = try? AVAudioFile(forReading: outgoing), let next = try? AVAudioFile(forReading: incoming),
              out.processingFormat == next.processingFormat, out.processingFormat.commonFormat == .pcmFormatFloat32,
              !out.processingFormat.isInterleaved else { return nil }
        let rate = out.processingFormat.sampleRate
        guard rate > 0 else { return nil }
        let fadeFrames = AVAudioFramePosition(plan.fadeDuration * rate)
        let delayFrames = AVAudioFramePosition(plan.incomingEntryDelay * rate)
        let mixStart = AVAudioFramePosition(plan.outgoingFadeStart * rate)
        let incomingStart = AVAudioFramePosition(plan.incomingStart * rate)
        let overlapFrames = fadeFrames - delayFrames
        guard fadeFrames > 0, delayFrames >= 0, overlapFrames >= 0, mixStart >= 0, mixStart + fadeFrames <= out.length,
              incomingStart >= 0, incomingStart + fadeFrames + AVAudioFramePosition(rate) < next.length,
              fadeFrames < AVAudioFramePosition(UInt32.max / 4),
              let mix = try? read(out, from: mixStart, frames: AVAudioFrameCount(fadeFrames)),
              mix.frameLength == AVAudioFrameCount(fadeFrames),
              let head = try? read(next, from: incomingStart, frames: AVAudioFrameCount(fadeFrames)),
              head.frameLength == AVAudioFrameCount(fadeFrames),
              let mixData = mix.floatChannelData, let headData = head.floatChannelData else { return nil }
        let channels = Int(out.processingFormat.channelCount)
        let delay = Int(delayFrames)
        let total = Int(fadeFrames)
        for frame in 0..<total {
            let time = Double(frame) / rate
            let outGain = Float(plan.outgoingGain(at: time))
            if frame >= delay {
                let inGain = Float(plan.incomingGain(at: time))
                for channel in 0..<channels {
                    mixData[channel][frame] = mixData[channel][frame] * outGain + headData[channel][frame - delay] * inGain
                }
            } else {
                for channel in 0..<channels { mixData[channel][frame] *= outGain }
            }
        }
        var fadeIn: AVAudioPCMBuffer?
        if delay > 0 {
            guard let rest = slice(head, from: AVAudioFrameCount(overlapFrames)), let restData = rest.floatChannelData else { return nil }
            for frame in 0..<Int(rest.frameLength) {
                let gain = Float(plan.incomingGain(at: Double(total + frame) / rate))
                for channel in 0..<channels { restData[channel][frame] *= gain }
            }
            fadeIn = rest
        }
        return EngineTransition(mixStartFrame: mixStart, overlap: mix, fadeIn: fadeIn, entryFrame: incomingStart + overlapFrames, plan: plan)
    }

    static func preview(outgoing: URL, incoming: URL, plan: TransitionPlan, lead: Double, tail: Double) -> AVAudioPCMBuffer? {
        guard let transition = build(outgoing: outgoing, incoming: incoming, plan: plan),
              let out = try? AVAudioFile(forReading: outgoing), let next = try? AVAudioFile(forReading: incoming) else { return nil }
        let format = out.processingFormat
        let rate = format.sampleRate
        let leadFrames = min(transition.mixStartFrame, AVAudioFramePosition(lead * rate))
        let tailFrames = max(0, min(next.length - transition.resumeFrame, AVAudioFramePosition(tail * rate)))
        var parts: [AVAudioPCMBuffer] = []
        if leadFrames > 0, let before = try? read(out, from: transition.mixStartFrame - leadFrames, frames: AVAudioFrameCount(leadFrames)) {
            parts.append(before)
        }
        parts.append(transition.overlap)
        if let fadeIn = transition.fadeIn { parts.append(fadeIn) }
        if tailFrames > 0, let after = try? read(next, from: transition.resumeFrame, frames: AVAudioFrameCount(tailFrames)) {
            parts.append(after)
        }
        let total = parts.reduce(AVAudioFrameCount(0)) { $0 + $1.frameLength }
        guard let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: total), let target = result.floatChannelData else { return nil }
        var offset = 0
        for part in parts {
            guard let source = part.floatChannelData else { continue }
            for channel in 0..<Int(format.channelCount) {
                memcpy(target[channel] + offset, source[channel], Int(part.frameLength) * MemoryLayout<Float>.size)
            }
            offset += Int(part.frameLength)
        }
        let edge = min(Int(rate * 0.03), offset / 4)
        if edge > 0 {
            for channel in 0..<Int(format.channelCount) {
                for i in 0..<edge {
                    let gain = Float(i) / Float(edge)
                    target[channel][i] *= gain
                    target[channel][offset - 1 - i] *= gain
                }
            }
        }
        result.frameLength = AVAudioFrameCount(offset)
        return result
    }
}
