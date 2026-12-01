import Foundation
import Testing
@testable import OpenTuneCore

@Test func pruneEnforcesAgeAndSizeIndependently() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let now = Date()
    let ages = [120, 30, 10]
    for age in ages {
        let file = directory.appendingPathComponent(String(age))
        try Data(repeating: 0, count: 8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-Double(age))], ofItemAtPath: file.path)
    }
    FeatureCacheDirectory.prune(directory, maxBytes: 100, maxAge: 60, now: now)
    #expect(FeatureCacheDirectory.usage(of: directory).entries == 2)
    FeatureCacheDirectory.prune(directory, maxBytes: 8)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["10"])
}
