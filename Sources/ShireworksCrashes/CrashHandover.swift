import Foundation
import ShireworksReports

/// Leaves crashes for Shireworks on this device, where it takes reports, instead of filing them on GitHub. They go to the
/// owner alone, so with the reason and the breadcrumbs, redacted as ever; Shireworks knows the same crash by its signature.
struct CrashHandover: Sendable {
    let outbox: ReportOutbox
    let repository: String
    var redactions: [String] = []
    var app = HandedReport.appName

    /// The store's crashes, oldest first, each removed once it is left. Where one can't be, it and the rest stay.
    func leave(_ store: CrashStore) {
        guard outbox.isTaking else { return }
        for report in store.reports() {
            do {
                try outbox.add(HandedReport(
                    id: report.id, repository: repository, app: app, version: report.appVersion,
                    title: CrashIssue.title(for: report, redactions: redactions),
                    text: CrashIssue.body(for: report, redactions: redactions, markers: false),
                    created: report.date, signature: report.signature(withReason: true)))
            } catch { return }
            store.remove(report.id)
        }
    }
}
