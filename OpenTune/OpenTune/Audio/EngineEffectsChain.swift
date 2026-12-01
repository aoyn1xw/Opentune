import AVFoundation
import AudioToolbox
import OpenTuneCore

@MainActor
final class EngineEffectsChain {
    private static let bassBand = AudioEffectsProfile.bandCount
    private static let trebleBand = AudioEffectsProfile.bandCount + 1

    private let equalizer = AVAudioUnitEQ(numberOfBands: AudioEffectsProfile.bandCount + 2)
    private let dynamics = EngineEffectsChain.appleEffect(kAudioUnitSubType_DynamicsProcessor)
    private let limiter = EngineEffectsChain.appleEffect(kAudioUnitSubType_PeakLimiter)
    private let reverb = AVAudioUnitReverb()
    private let stage = StageAudioUnit.makeNode()

    private var profile = AudioEffectsProfile.neutral
    private var bypassed = false
    private var trackGainDb: Float = 0
    private var loadedSpace: ReverbSpace?

    var supportsStage: Bool { stage != nil }

    private var nodes: [AVAudioNode] {
        [equalizer, dynamics] + (stage.map { [$0.node] } ?? []) + [reverb, limiter]
    }

    private static func appleEffect(_ subType: OSType) -> AVAudioUnitEffect {
        AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: subType,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        ))
    }

    init() {
        for (index, frequency) in AudioEffectsProfile.bandFrequencies.enumerated() {
            let band = equalizer.bands[index]
            band.filterType = .parametric
            band.frequency = frequency
            band.bandwidth = 1
            band.gain = 0
            band.bypass = true
        }
        let bass = equalizer.bands[Self.bassBand]
        bass.filterType = .lowShelf
        bass.frequency = AudioEffectsProfile.bassFrequency
        bass.gain = 0
        bass.bypass = true
        let treble = equalizer.bands[Self.trebleBand]
        treble.filterType = .highShelf
        treble.frequency = AudioEffectsProfile.trebleFrequency
        treble.gain = 0
        treble.bypass = true
        reverb.wetDryMix = 0
        refresh()
    }

    func attach(to engine: AVAudioEngine) {
        for node in nodes { engine.attach(node) }
    }

    func disconnect(from engine: AVAudioEngine) {
        for node in nodes { engine.disconnectNodeInput(node) }
    }

    func connect(in engine: AVAudioEngine, from source: AVAudioNode, to destination: AVAudioNode, format: AVAudioFormat) {
        var previous = source
        for node in nodes {
            engine.connect(previous, to: node, format: format)
            previous = node
        }
        engine.connect(previous, to: destination, format: format)
    }

    func apply(profile: AudioEffectsProfile, bypassed: Bool) {
        self.profile = profile.clamped()
        self.bypassed = bypassed
        refresh()
    }

    func setTrackGain(_ db: Float) {
        trackGainDb = db.isFinite ? db : 0
        refresh()
    }

    func refresh() {
        let active = !bypassed && !profile.isNeutral
        let shapesEqualizer = active && profile.equalizerEnabled
        equalizer.globalGain = shapesEqualizer ? profile.preampDb : 0
        for index in 0..<AudioEffectsProfile.bandCount {
            let gain = shapesEqualizer ? profile.bands[index] : 0
            equalizer.bands[index].gain = gain
            equalizer.bands[index].bypass = gain == 0
        }
        let bass = active ? profile.bassDb : 0
        equalizer.bands[Self.bassBand].gain = bass
        equalizer.bands[Self.bassBand].bypass = bass == 0
        let treble = active ? profile.trebleDb : 0
        equalizer.bands[Self.trebleBand].gain = treble
        equalizer.bands[Self.trebleBand].bypass = treble == 0
        equalizer.bypass = !(shapesEqualizer && profile.equalizerIsShaping) && bass == 0 && treble == 0

        let compression = active ? profile.compression : 0
        if compression > 0 {
            let curve = CompressorCurve(amount: compression)
            set(dynamics, kDynamicsProcessorParam_Threshold, curve.thresholdDb)
            set(dynamics, kDynamicsProcessorParam_HeadRoom, max(3, -curve.thresholdDb / curve.ratio))
            set(dynamics, kDynamicsProcessorParam_ExpansionRatio, 1)
            set(dynamics, kDynamicsProcessorParam_AttackTime, CompressorCurve.attackSeconds)
            set(dynamics, kDynamicsProcessorParam_ReleaseTime, CompressorCurve.releaseSeconds)
            set(dynamics, kDynamicsProcessorParam_OverallGain, curve.makeupDb * min(1, compression * 4))
        }
        dynamics.bypass = compression == 0

        let wet = active ? profile.reverbMix : 0
        if wet > 0, loadedSpace != profile.reverbSpace {
            reverb.loadFactoryPreset(Self.preset(for: profile.reverbSpace))
            loadedSpace = profile.reverbSpace
        }
        reverb.wetDryMix = wet * 50
        reverb.bypass = wet == 0

        let boosts = trackGainDb > 0 || (active && (profile.outputGainDb > 0 || profile.equalizerIsShaping || bass > 0 || treble > 0
            || profile.vocalPresenceDb > 0 || profile.stereoWidth > 1 || compression > 0 || wet > 0))
        if profile.clippingProtection, boosts {
            set(limiter, kLimiterParam_AttackTime, 0.002)
            set(limiter, kLimiterParam_DecayTime, 0.02)
            set(limiter, kLimiterParam_PreGain, 0)
            limiter.bypass = false
        } else {
            limiter.bypass = true
        }

        stage?.relay.submit(EffectsKernelParameter.values(
            profile: profile, bypassed: bypassed, fullChain: false, trackGainDb: trackGainDb, limiter: false
        ))
    }

    var isProcessing: Bool { !bypassed && !profile.isNeutral }

    private func set(_ unit: AVAudioUnitEffect, _ parameter: AudioUnitParameterID, _ value: Float) {
        AudioUnitSetParameter(unit.audioUnit, parameter, kAudioUnitScope_Global, 0, value, 0)
    }

    private static func preset(for space: ReverbSpace) -> AVAudioUnitReverbPreset {
        switch space {
        case .smallRoom: return .smallRoom
        case .mediumRoom: return .mediumRoom
        case .largeRoom: return .largeRoom
        case .mediumHall: return .mediumHall
        case .largeHall: return .largeHall
        case .plate: return .plate
        case .cathedral: return .cathedral
        }
    }
}
