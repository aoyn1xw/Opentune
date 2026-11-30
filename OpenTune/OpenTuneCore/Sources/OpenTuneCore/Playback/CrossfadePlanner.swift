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
