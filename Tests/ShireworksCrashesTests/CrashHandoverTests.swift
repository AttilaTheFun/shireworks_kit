import Foundation
import ShireworksReports
import Testing
@testable import ShireworksCrashes

struct CrashHandoverTests {
    @Test func crashesAreLeftForShireworksOnlyWhereItTakesThem() throws {
        let folder = Fixtures.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CrashStore(folder: folder.appendingPathComponent("crashes"))
        let outbox = ReportOutbox(folder: folder.appendingPathComponent("outbox"))
        let crash = Fixtures.report()
        try store.add(crash)
        let handover = CrashHandover(outbox: outbox, repository: "owner/app", app: "Example")
        handover.leave(store)
        #expect(store.reports().count == 1 && outbox.waiting().isEmpty)

        try outbox.setTaking(true)
        handover.leave(store)
        #expect(store.reports().isEmpty)
        let left = try #require(outbox.waiting().first.flatMap(outbox.report))
        #expect(left.id == crash.id && left.signature == crash.signature(withReason: true) && left.created == crash.date)
        #expect(left.title == CrashIssue.title(for: crash) && left.version == crash.appVersion)
        #expect(!left.text.contains("shireworks-crash") && left.text.contains(crash.exceptionType))
    }
}
