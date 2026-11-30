import Foundation

/** The shape of a crossfade's volume ramps. Persisted under `player.crossfadeCurve`. */
public enum CrossfadeCurve: String, Codable, CaseIterable, Sendable, Identifiable {
    /** Straight-line ramps; the sum dips about 3 dB in the middle for uncorrelated songs. */
    case linear
    /** Sine/cosine ramps keeping the combined power constant. */
    case equalPower
    /** Smoothstep ramps: slow at both ends, quicker in the middle. */
    case sCurve

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .linear: return "Linear"
        case .equalPower: return "Equal Power"
        case .sCurve: return "S-Curve"
        }
    }

    /** Gain of the incoming song at [progress] 0...1 through the fade (0 → silent, 1 → full). */
    public func fadeIn(_ progress: Double) -> Double {
        let t = min(max(progress, 0), 1)
        switch self {
        case .linear: return t
        case .equalPower: return sin(t * .pi / 2)
        case .sCurve: return t * t * (3 - 2 * t)
        }
    }

    /** Gain of the outgoing song at [progress] 0...1 through the fade (1 → full, 0 → silent). */
    public func fadeOut(_ progress: Double) -> Double {
        let t = min(max(progress, 0), 1)
        switch self {
        case .linear: return 1 - t
        case .equalPower: return cos(t * .pi / 2)
        case .sCurve: return 1 - t * t * (3 - 2 * t)
        }
    }
}

/**
 * Decides whether an overlapping crossfade should start now, into which queue
 * position, and for how long. Pure: the player feeds it its state each tick.
 */
public enum CrossfadePlanner {
    public struct Input: Sendable, Equatable {
        /** Configured crossfade length in seconds; 0 turns crossfading off. */
        public var crossfadeDuration: Double
        /** The current song plays through a pipeline that supports overlapping fades. */
        public var pipelineSupportsCrossfade: Bool
        public var repeatMode: RepeatMode
        /** The sleep timer stops the music at the end of this song. */
        public var sleepAtSongEnd: Bool
        /** Seconds until a timed sleep timer stops the music, if one is running. */
        public var sleepTimerRemaining: Double?
        /** A crossfade is already running or being prepared. */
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

    /** The shortest fade the player will run. */
    public static let minimumFade: Double = 0.5

    /** The crossfade to start now, or nil when none should. */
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
        // The sleep timer will stop the music before this song ends; nothing to fade into.
        if let sleep = input.sleepTimerRemaining, sleep <= remaining { return nil }

        let target: Int
        if input.index + 1 < input.queueCount {
            target = input.index + 1
        } else if input.repeatMode == .all {
            target = 0
        } else {
            return nil
        }
        // Repeat-all on a one-song queue would fade the song into itself.
        guard target != input.index else { return nil }
        return Plan(targetIndex: target, fadeSeconds: max(minimumFade, min(input.crossfadeDuration, remaining)))
    }
}

/** Sleep-timer fade-out lengths the player offers. Persisted under `player.sleepFadeSeconds`. */
public enum SleepFade {
    public static let choices: [Int] = [0, 10, 30, 60]
    public static let defaultSeconds = 10

    /** [seconds] if it's one of the choices, the default otherwise. */
    public static func normalized(_ seconds: Int?) -> Int {
        guard let seconds, choices.contains(seconds) else { return defaultSeconds }
        return seconds
    }

    /** Volume factor with [remaining] seconds left on a timer fading over [fadeSeconds]. */
    public static func factor(remaining: Double, fadeSeconds: Int) -> Double {
        guard fadeSeconds > 0 else { return remaining > 0 ? 1 : 0 }
        return min(1, max(0, remaining / Double(fadeSeconds)))
    }
}

/**
 * Decides when the engine should line up the next song for gapless playback:
 * both songs are local files, gapless is on, crossfade is off, the song isn't
 * repeating itself, the sleep timer isn't stopping at its end, and the end is
 * within [lookahead] seconds.
 */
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
