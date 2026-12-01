import Foundation

public enum CrossfadeCurve: String, Codable, CaseIterable, Sendable, Identifiable {
    case linear
    case equalPower
    case sCurve

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .linear: return "Linear"
        case .equalPower: return "Equal Power"
        case .sCurve: return "S-Curve"
        }
    }

    public func fadeIn(_ progress: Double) -> Double {
        let t = min(max(progress, 0), 1)
        switch self {
        case .linear: return t
        case .equalPower: return sin(t * .pi / 2)
        case .sCurve: return t * t * (3 - 2 * t)
        }
    }

    public func fadeOut(_ progress: Double) -> Double {
        let t = min(max(progress, 0), 1)
        switch self {
        case .linear: return 1 - t
        case .equalPower: return cos(t * .pi / 2)
        case .sCurve: return 1 - t * t * (3 - 2 * t)
        }
    }
}

public enum CrossfadePlanner {
    public struct Input: Sendable, Equatable {
        public var crossfadeDuration: Double
        public var pipelineSupportsCrossfade: Bool
        public var repeatMode: RepeatMode
        public var sleepAtSongEnd: Bool
        public var sleepTimerRemaining: Double?
        public var alreadyCrossfading: Bool
        public var isPlaying: Bool
        public var duration: Double
        public var position: Double
        public var index: Int
        public var queueCount: Int

        public init(
            crossfadeDuration: Double, pipelineSupportsCrossfade: Bool, repeatMode: RepeatMode,
            sleepAtSongEnd: Bool, sleepTimerRemaining: Double? = nil, alreadyCrossfading: Bool,
            isPlaying: Bool, duration: Double, position: Double, index: Int, queueCount: Int
        ) {
            self.crossfadeDuration = crossfadeDuration
            self.pipelineSupportsCrossfade = pipelineSupportsCrossfade
            self.repeatMode = repeatMode
            self.sleepAtSongEnd = sleepAtSongEnd
            self.sleepTimerRemaining = sleepTimerRemaining
            self.alreadyCrossfading = alreadyCrossfading
            self.isPlaying = isPlaying
            self.duration = duration
            self.position = position
            self.index = index
            self.queueCount = queueCount
        }
    }

    public struct Plan: Sendable, Equatable {
        public var targetIndex: Int
        public var fadeSeconds: Double

        public init(targetIndex: Int, fadeSeconds: Double) {
            self.targetIndex = targetIndex
            self.fadeSeconds = fadeSeconds
        }
    }

    public static let minimumFade: Double = 0.5

    public static func plan(_ input: Input) -> Plan? {
        guard input.crossfadeDuration > 0,
              input.pipelineSupportsCrossfade,
              input.repeatMode != .one,
              !input.sleepAtSongEnd,
              !input.alreadyCrossfading,
              input.isPlaying,
              input.duration.isFinite, input.position.isFinite,
              input.duration > input.crossfadeDuration + 1,
              input.queueCount > 0,
              input.index >= 0, input.index < input.queueCount else { return nil }

        let remaining = input.duration - input.position
        guard remaining <= input.crossfadeDuration, remaining > 0 else { return nil }
        if let sleep = input.sleepTimerRemaining, sleep <= remaining { return nil }

        let target: Int
        if input.index + 1 < input.queueCount {
            target = input.index + 1
        } else if input.repeatMode == .all {
            target = 0
        } else {
            return nil
        }
        guard target != input.index else { return nil }
        return Plan(targetIndex: target, fadeSeconds: max(minimumFade, min(input.crossfadeDuration, remaining)))
    }
}

public enum SleepFade {
    public static let choices: [Int] = [0, 10, 30, 60]
    public static let defaultSeconds = 10

    public static func normalized(_ seconds: Int?) -> Int {
        guard let seconds, choices.contains(seconds) else { return defaultSeconds }
        return seconds
    }

    public static func factor(remaining: Double, fadeSeconds: Int) -> Double {
        guard fadeSeconds > 0 else { return remaining > 0 ? 1 : 0 }
        return min(1, max(0, remaining / Double(fadeSeconds)))
    }
}

public enum GaplessPlanner {
    public static let defaultLookahead: Double = 12

    public static func targetIndex(
        enabled: Bool,
        crossfadeDuration: Double,
        repeatMode: RepeatMode,
        sleepAtSongEnd: Bool,
        currentIsLocal: Bool,
        nextIsLocal: (Int) -> Bool,
        index: Int,
        queueCount: Int,
        duration: Double,
        position: Double,
        lookahead: Double = defaultLookahead
    ) -> Int? {
        guard enabled, crossfadeDuration <= 0, repeatMode != .one, !sleepAtSongEnd, currentIsLocal,
              queueCount > 0, index >= 0, index < queueCount,
              duration > 0, duration.isFinite, position.isFinite,
              duration - position <= lookahead else { return nil }
        let target: Int
        if index + 1 < queueCount {
            target = index + 1
        } else if repeatMode == .all, queueCount > 1 {
            target = 0
        } else {
            return nil
        }
        return nextIsLocal(target) ? target : nil
    }
}

public struct TransitionProfile: Codable, Hashable, Sendable {
    public static let durationRange: ClosedRange<Double> = 0...12
    public static let offsetRange: ClosedRange<Double> = 0...15
    public static let volumeRange: ClosedRange<Double> = 0.5...1

    public var crossfadeDuration: Double
    public var overlapSeconds: Double
    public var outgoingEndOffset: Double
    public var incomingStartOffset: Double
    public var fadeOutCurve: CrossfadeCurve
    public var fadeInCurve: CrossfadeCurve
    public var transitionVolume: Double
    public var gapless: Bool
    public var automatic: Bool

    public init(
        crossfadeDuration: Double = 0, overlapSeconds: Double? = nil, outgoingEndOffset: Double = 0, incomingStartOffset: Double = 0,
        fadeOutCurve: CrossfadeCurve = .equalPower, fadeInCurve: CrossfadeCurve = .equalPower, transitionVolume: Double = 1,
        gapless: Bool = true, automatic: Bool = false
    ) {
        self.crossfadeDuration = crossfadeDuration
        self.overlapSeconds = overlapSeconds ?? crossfadeDuration
        self.outgoingEndOffset = outgoingEndOffset
        self.incomingStartOffset = incomingStartOffset
        self.fadeOutCurve = fadeOutCurve
        self.fadeInCurve = fadeInCurve
        self.transitionVolume = transitionVolume
        self.gapless = gapless
        self.automatic = automatic
        self = clamped()
    }

    private enum CodingKeys: String, CodingKey {
        case crossfadeDuration, overlapSeconds, outgoingEndOffset, incomingStartOffset, fadeOutCurve, fadeInCurve
        case transitionVolume, gapless, automatic
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let duration = try c.decodeIfPresent(Double.self, forKey: .crossfadeDuration) ?? 0
        self.init(
            crossfadeDuration: duration,
            overlapSeconds: try c.decodeIfPresent(Double.self, forKey: .overlapSeconds),
            outgoingEndOffset: try c.decodeIfPresent(Double.self, forKey: .outgoingEndOffset) ?? 0,
            incomingStartOffset: try c.decodeIfPresent(Double.self, forKey: .incomingStartOffset) ?? 0,
            fadeOutCurve: (try? c.decodeIfPresent(CrossfadeCurve.self, forKey: .fadeOutCurve)) ?? .equalPower,
            fadeInCurve: (try? c.decodeIfPresent(CrossfadeCurve.self, forKey: .fadeInCurve)) ?? .equalPower,
            transitionVolume: try c.decodeIfPresent(Double.self, forKey: .transitionVolume) ?? 1,
            gapless: try c.decodeIfPresent(Bool.self, forKey: .gapless) ?? true,
            automatic: try c.decodeIfPresent(Bool.self, forKey: .automatic) ?? false
        )
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
    }

    public func clamped() -> TransitionProfile {
        var p = self
        p.crossfadeDuration = Self.clamp(crossfadeDuration, Self.durationRange, fallback: 0)
        p.overlapSeconds = Self.clamp(overlapSeconds, 0...p.crossfadeDuration, fallback: p.crossfadeDuration)
        p.outgoingEndOffset = Self.clamp(outgoingEndOffset, Self.offsetRange, fallback: 0)
        p.incomingStartOffset = Self.clamp(incomingStartOffset, Self.offsetRange, fallback: 0)
        p.transitionVolume = Self.clamp(transitionVolume, Self.volumeRange, fallback: 1)
        return p
    }

    public var crossfades: Bool { crossfadeDuration > 0 }

    public static let standard = TransitionProfile()

    public static func migrated(crossfadeDuration: Double?, curve: CrossfadeCurve?, gapless: Bool?) -> TransitionProfile {
        TransitionProfile(
            crossfadeDuration: crossfadeDuration ?? 0,
            fadeOutCurve: curve ?? .equalPower,
            fadeInCurve: curve ?? .equalPower,
            gapless: gapless ?? true
        )
    }

    public static func pairKey(outgoing: String, incoming: String) -> String { "\(outgoing)>\(incoming)" }
}

public struct TransitionPreset: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var isBuiltIn: Bool
    public var profile: TransitionProfile

    public init(id: String, name: String, isBuiltIn: Bool = false, profile: TransitionProfile) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.profile = profile
    }

    public static let builtIn: [TransitionPreset] = [
        TransitionPreset(id: "transition-gapless", name: "Gapless", isBuiltIn: true, profile: TransitionProfile()),
        TransitionPreset(id: "transition-classic", name: "Classic Crossfade", isBuiltIn: true, profile: TransitionProfile(crossfadeDuration: 6)),
        TransitionPreset(
            id: "transition-smooth", name: "Smooth Blend", isBuiltIn: true,
            profile: TransitionProfile(crossfadeDuration: 10, fadeOutCurve: .sCurve, fadeInCurve: .sCurve, automatic: true)
        ),
        TransitionPreset(
            id: "transition-quick", name: "Quick Cut", isBuiltIn: true,
            profile: TransitionProfile(crossfadeDuration: 1.5, fadeOutCurve: .linear, fadeInCurve: .linear)
        ),
        TransitionPreset(
            id: "transition-beat", name: "Beat Mix", isBuiltIn: true,
            profile: TransitionProfile(crossfadeDuration: 8, transitionVolume: 0.9, automatic: true)
        ),
        TransitionPreset(
            id: "transition-radio", name: "Radio Fade", isBuiltIn: true,
            profile: TransitionProfile(crossfadeDuration: 4, overlapSeconds: 1.5, fadeOutCurve: .sCurve, fadeInCurve: .linear)
        ),
    ]
}

public struct TransitionLibrary: Codable, Equatable, Sendable {
    public var presets: [TransitionPreset]
    public var overrides: [String: TransitionProfile]

    public init(presets: [TransitionPreset] = [], overrides: [String: TransitionProfile] = [:]) {
        self.presets = presets
        self.overrides = overrides
    }

    private enum CodingKeys: String, CodingKey { case presets, overrides }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        presets = try c.decodeIfPresent([TransitionPreset].self, forKey: .presets) ?? []
        overrides = try c.decodeIfPresent([String: TransitionProfile].self, forKey: .overrides) ?? [:]
    }

    public var allPresets: [TransitionPreset] { TransitionPreset.builtIn + presets }

    public func profile(outgoing: String, incoming: String, default fallback: TransitionProfile) -> TransitionProfile {
        overrides[TransitionProfile.pairKey(outgoing: outgoing, incoming: incoming)] ?? fallback
    }
}

public struct TransitionPlan: Equatable, Sendable {
    public enum Adjustment: String, Sendable, CaseIterable {
        case skippedTrailingSilence, skippedLeadingSilence, shortenedForQuietEnding, beatAligned, beatMatched, shortenedForTrackLength

        public var title: String {
            switch self {
            case .skippedTrailingSilence: return "Skips silence at the end"
            case .skippedLeadingSilence: return "Skips silence at the start"
            case .shortenedForQuietEnding: return "Shorter fade for a quiet ending"
            case .beatAligned: return "Starts on a beat"
            case .beatMatched: return "Beats lined up with the next song"
            case .shortenedForTrackLength: return "Shortened to fit the songs"
            }
        }
    }

    public var outgoingFadeStart: Double
    public var fadeDuration: Double
    public var overlap: Double
    public var incomingStart: Double
    public var fadeOutCurve: CrossfadeCurve
    public var fadeInCurve: CrossfadeCurve
    public var volume: Double
    public var adjustments: [Adjustment]

    public init(
        outgoingFadeStart: Double, fadeDuration: Double, overlap: Double, incomingStart: Double,
        fadeOutCurve: CrossfadeCurve, fadeInCurve: CrossfadeCurve, volume: Double, adjustments: [Adjustment] = []
    ) {
        self.outgoingFadeStart = outgoingFadeStart
        self.fadeDuration = fadeDuration
        self.overlap = overlap
        self.incomingStart = incomingStart
        self.fadeOutCurve = fadeOutCurve
        self.fadeInCurve = fadeInCurve
        self.volume = volume
        self.adjustments = adjustments
    }

    public var outgoingEnd: Double { outgoingFadeStart + fadeDuration }
    public var incomingEntryDelay: Double { fadeDuration - overlap }
    public var totalDuration: Double { 2 * fadeDuration - overlap }
    public var incomingPositionAtHandover: Double { incomingStart + overlap }
    public var incomingResume: Double { incomingStart + fadeDuration }
    public var beatAligned: Bool { adjustments.contains(.beatAligned) || adjustments.contains(.beatMatched) }

    private func dip(at time: Double) -> Double {
        guard volume < 1, overlap > 0, time > incomingEntryDelay, time < fadeDuration else { return 1 }
        let progress = (time - incomingEntryDelay) / overlap
        return 1 - (1 - volume) * sin(progress * .pi)
    }

    public func outgoingGain(at time: Double) -> Double {
        guard fadeDuration > 0 else { return time < 0 ? 1 : 0 }
        if time <= 0 { return 1 }
        if time >= fadeDuration { return 0 }
        return fadeOutCurve.fadeOut(time / fadeDuration) * dip(at: time)
    }

    public func incomingGain(at time: Double) -> Double {
        guard fadeDuration > 0 else { return time < 0 ? 0 : 1 }
        let local = time - incomingEntryDelay
        if local <= 0 { return 0 }
        if local >= fadeDuration { return 1 }
        return fadeInCurve.fadeIn(local / fadeDuration) * dip(at: time)
    }
}

public enum TransitionPlanner {
    public struct Track: Sendable {
        public var duration: Double
        public var analysis: TrackAudioAnalysis?

        public init(duration: Double, analysis: TrackAudioAnalysis? = nil) {
            self.duration = duration
            self.analysis = analysis
        }
    }

    public static let minimumFade = 0.5
    public static let maximumSilenceSkip = 20.0
    public static let quietEndingRatio = 0.35
    public static let tempoTolerance = 0.08

    public static func temposCompatible(_ a: Double?, _ b: Double?) -> Bool {
        guard let a, let b, a > 0, b > 0 else { return false }
        return [1.0, 2.0, 0.5].contains { abs(a / b - $0) / $0 <= tempoTolerance }
    }

    public static func plan(profile raw: TransitionProfile, outgoing: Track, incoming: Track) -> TransitionPlan? {
        let profile = raw.clamped()
        guard profile.crossfades, outgoing.duration.isFinite, outgoing.duration > 0 else { return nil }
        var adjustments: [TransitionPlan.Adjustment] = []
        var fade = profile.crossfadeDuration
        let overlapRatio = profile.overlapSeconds / profile.crossfadeDuration
        var endOffset = profile.outgoingEndOffset
        var incomingStart = profile.incomingStartOffset

        if profile.automatic {
            if let analysis = outgoing.analysis {
                let silence = min(analysis.trailingSilence, maximumSilenceSkip)
                if silence > endOffset + 0.25 {
                    endOffset = silence
                    adjustments.append(.skippedTrailingSilence)
                }
            }
            if let analysis = incoming.analysis {
                let silence = min(analysis.leadingSilence, maximumSilenceSkip)
                if silence > incomingStart + 0.25 {
                    incomingStart = silence
                    adjustments.append(.skippedLeadingSilence)
                }
            }
        }

        var end = outgoing.duration - endOffset
        if profile.automatic, let analysis = outgoing.analysis, fade > 2,
           let ratio = analysis.relativeEnergy(from: end - fade, to: end), ratio < quietEndingRatio {
            fade = max(2, fade * 0.6)
            adjustments.append(.shortenedForQuietEnding)
        }

        let outgoingRoom = end / 2
        let incomingRoom = incoming.duration.isFinite && incoming.duration > 0 ? (incoming.duration - incomingStart) / 2 : fade
        let room = min(outgoingRoom, incomingRoom)
        if fade > room {
            fade = room
            adjustments.append(.shortenedForTrackLength)
        }
        guard fade >= minimumFade, end > fade else { return nil }
        let overlap = fade * overlapRatio
        var fadeStart = end - fade

        if profile.automatic, let analysis = outgoing.analysis, let bpm = analysis.tempoBPM, bpm > 0 {
            let period = 60 / bpm
            let entry = end - overlap
            if let beat = analysis.nearestBeat(to: entry, within: period / 2) {
                let shift = beat - entry
                if fadeStart + shift > 0, end + shift <= outgoing.duration {
                    fadeStart += shift
                    end += shift
                    adjustments.append(.beatAligned)
                    if let next = incoming.analysis, temposCompatible(bpm, next.tempoBPM),
                       let nextBeat = next.beatTimes.first(where: { $0 >= incomingStart }),
                       nextBeat - incomingStart < 60 / max(next.tempoBPM ?? bpm, 1) * 2 {
                        incomingStart = nextBeat
                        adjustments.removeAll { $0 == .beatAligned }
                        adjustments.append(.beatMatched)
                    }
                }
            }
        }

        return TransitionPlan(
            outgoingFadeStart: fadeStart, fadeDuration: fade, overlap: overlap, incomingStart: incomingStart,
            fadeOutCurve: profile.fadeOutCurve, fadeInCurve: profile.fadeInCurve, volume: profile.transitionVolume,
            adjustments: adjustments
        )
    }

    public static func leadTime(profile raw: TransitionProfile, preroll: Double) -> Double {
        let profile = raw.clamped()
        guard profile.crossfades else { return 0 }
        return profile.crossfadeDuration + max(profile.outgoingEndOffset, profile.automatic ? maximumSilenceSkip : 0) + preroll
    }
}
