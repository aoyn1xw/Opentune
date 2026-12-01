import Foundation
import Testing
@testable import OpenTuneCore

struct SectionRepeatTests {
    @Test func normalizedClampsSwapsAndEnforcesMinimumLength() {
        #expect(SectionRepeat.normalized(start: 30, end: 10, duration: 100) == 10...30)
        #expect(SectionRepeat.normalized(start: -5, end: 500, duration: 100) == 0...100)
        #expect(SectionRepeat.normalized(start: 20, end: 20.2, duration: 100) == 20...21)
        #expect(SectionRepeat.normalized(start: 99.8, end: 100, duration: 100) == 99...100)
        #expect(SectionRepeat.normalized(start: 0, end: 1, duration: 0.5) == nil)
        #expect(SectionRepeat.normalized(start: .nan, end: 1, duration: 10) == nil)
    }

    @Test func settingStartKeepsAValidEnd() {
        #expect(SectionRepeat.settingStart(40, current: nil, duration: 200) == 40...50)
        #expect(SectionRepeat.settingStart(195, current: nil, duration: 200) == 195...200)
        #expect(SectionRepeat.settingStart(40, current: 10...60, duration: 200) == 40...60)
        #expect(SectionRepeat.settingStart(70, current: 10...60, duration: 200) == 70...80)
        #expect(SectionRepeat.settingStart(250, current: nil, duration: 200) == 199...200)
    }

    @Test func settingEndKeepsAValidStart() {
        #expect(SectionRepeat.settingEnd(40, current: nil, duration: 200) == 30...40)
        #expect(SectionRepeat.settingEnd(4, current: nil, duration: 200) == 0...4)
        #expect(SectionRepeat.settingEnd(40, current: 10...60, duration: 200) == 10...40)
        #expect(SectionRepeat.settingEnd(5, current: 10...60, duration: 200) == 0...5)
        #expect(SectionRepeat.settingEnd(0, current: nil, duration: 200) == 0...1)
    }

    @Test func nudgingKeepsTheMinimumLength() {
        #expect(SectionRepeat.nudging(10...20, startBy: 0.5, duration: 100) == 10.5...20)
        #expect(SectionRepeat.nudging(10...20, endBy: -0.5, duration: 100) == 10...19.5)
        #expect(SectionRepeat.nudging(10...11, startBy: 0.5, duration: 100) == 10...11)
        #expect(SectionRepeat.nudging(10...11, endBy: -0.5, duration: 100) == 10...11)
        #expect(SectionRepeat.nudging(0...5, startBy: -3, duration: 100) == 0...5)
        #expect(SectionRepeat.nudging(90...100, endBy: 4, duration: 100) == 90...100)
    }

    @Test func loopDecision() {
        #expect(SectionRepeat.loopTarget(position: 15, section: 10...20) == nil)
        #expect(SectionRepeat.loopTarget(position: 19.99, section: 10...20) == 10)
        #expect(SectionRepeat.loopTarget(position: 25, section: 10...20) == 10)
        #expect(SectionRepeat.entryPosition(position: 5, section: 10...20) == 10)
        #expect(SectionRepeat.entryPosition(position: 12, section: 10...20) == nil)
        #expect(SectionRepeat.entryPosition(position: 20, section: 10...20) == 10)
    }

    @Test func wrappedFramesStayInsideTheLoop() {
        #expect(SectionRepeat.wrapped(frame: 500, start: 100, loopStart: 200, loopEnd: 1_000) == 500)
        #expect(SectionRepeat.wrapped(frame: 1_000, start: 100, loopStart: 200, loopEnd: 1_000) == 200)
        #expect(SectionRepeat.wrapped(frame: 1_850, start: 100, loopStart: 200, loopEnd: 1_000) == 250)
        #expect(SectionRepeat.wrapped(frame: 2_650, start: 100, loopStart: 200, loopEnd: 1_000) == 250)
        #expect(SectionRepeat.wrapped(frame: 1_500, start: 1_200, loopStart: 200, loopEnd: 1_000) == 1_500)
    }

    @Test func lyricLinesBecomeASection() {
        let starts = [5.0, 9, 14, 20]
        let ends = [8.5, 13, 0, 26]
        #expect(SectionRepeat.section(fromLineStarts: starts, lineEnds: ends, first: 1, last: 2, duration: 30) == 9...20)
        #expect(SectionRepeat.section(fromLineStarts: starts, lineEnds: ends, first: 2, last: 0, duration: 30) == 5...20)
        #expect(SectionRepeat.section(fromLineStarts: starts, lineEnds: ends, first: 3, last: 3, duration: 30) == 20...26)
        #expect(SectionRepeat.section(fromLineStarts: starts, lineEnds: ends, first: 0, last: 0, duration: 30) == 5...8.5)
        #expect(SectionRepeat.section(fromLineStarts: [], lineEnds: [], first: 0, last: 0, duration: 30) == nil)
    }

    @Test func savedSectionsPersistAdditively() throws {
        var saved = SavedRepeatSections()
        let chorus = RepeatSection(id: "1", name: "Chorus", start: 30, end: 50)
        saved.save(chorus)
        saved.save(RepeatSection(id: "2", name: "Solo", start: 90, end: 120))
        #expect(saved.sections.count == 2)
        #expect(saved.lastUsed?.name == "Solo")
        saved.save(RepeatSection(id: "1", name: "Chorus", start: 31, end: 50))
        #expect(saved.sections.count == 2)
        #expect(saved.lastUsed?.start == 31)
        saved.remove("1")
        #expect(saved.lastUsed == nil)
        let data = try JSONEncoder().encode(["song": saved])
        #expect(try JSONDecoder().decode([String: SavedRepeatSections].self, from: data)["song"] == saved)
        let old = try JSONDecoder().decode(SavedRepeatSections.self, from: #"{"sections":[{"start":1,"end":4}]}"#.data(using: .utf8)!)
        #expect(old.sections.first?.length == 3)
        #expect(old.lastUsedId == nil)
    }
}
