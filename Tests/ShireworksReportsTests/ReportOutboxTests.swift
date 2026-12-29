import Foundation
import ShireworksReports
import Testing

struct ReportOutboxTests {
    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_000_000) }
    private let clock = Clock()
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID().uuidString)")
    private var outbox: ReportOutbox { ReportOutbox(folder: folder) { [clock] in clock.now } }

    private func report(_ id: String, title: String = "T") -> HandedReport {
        HandedReport(id: id, repository: "example/app", app: "Example", version: "1.0", title: title, text: "It hangs.", created: Date(timeIntervalSince1970: 5),
                     files: [.init(name: "a.png", contentType: "image/png", data: Data([1, 2]))])
    }

    @Test func aWordHoldsForAWhile() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(!outbox.isTaking)
        try outbox.setTaking(false)
        try outbox.setTaking(true)
        #expect(outbox.isTaking)
        clock.now += ReportOutbox.patience - 1
        #expect(outbox.isTaking)
        clock.now += 1
        #expect(!outbox.isTaking)
        try outbox.setTaking(true)
        #expect(outbox.isTaking)
        clock.now -= 2 * 24 * 60 * 60
        #expect(!outbox.isTaking)
        try outbox.setTaking(false)
        #expect(!outbox.isTaking)
    }

    @Test func reportsWaitUntilTheyAreTaken() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(outbox.waiting().isEmpty)
        try outbox.setTaking(true)
        try outbox.add(report("a"))
        try outbox.add(report("a", title: "Again"))
        #expect(outbox.waiting() == ["a"])
        #expect(outbox.report("a") == report("a", title: "Again"))
        // One that can't be read is in nobody's way.
        try Data("{".utf8).write(to: folder.appendingPathComponent("b.json"))
        #expect(outbox.waiting().count == 2 && outbox.report("b") == nil)
        try outbox.add(report("../../c"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 4)
        for id in outbox.waiting() { outbox.remove(id) }
        #expect(outbox.waiting().isEmpty && outbox.isTaking)
    }

    @Test func itFillsUp() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        for index in 0..<ReportOutbox.limit { try outbox.add(report("r-\(index)")) }
        #expect(throws: ReportOutbox.Full.self) { try outbox.add(report("one more")) }
        try outbox.add(report("r-0"))
    }
}
