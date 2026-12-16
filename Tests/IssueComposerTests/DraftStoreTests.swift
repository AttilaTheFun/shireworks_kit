// The shake report's draft goes where the app keeps the kit's files, when it gives a directory (an unsandboxed app's
// app group container); the app's own Application Support otherwise.

import Foundation
import IssueComposer
import Testing

struct DraftStoreTests {
    @Test func aDraftGoesUnderTheGivenDirectory() {
        let group = URL(fileURLWithPath: "/tmp/group.com.LoganShire.Nimbus", isDirectory: true)
        #expect(FileDraftStore(name: "shake-report-o_r", in: group).url.path
                == "/tmp/group.com.LoganShire.Nimbus/ShakeKit/Drafts/shake-report-o_r.json")
        #expect(FileDraftStore(name: "shake-report-o_r").url.path.hasSuffix("ShakeKit/Drafts/shake-report-o_r.json"))
        #expect(!FileDraftStore(name: "shake-report-o_r").url.path.hasPrefix("/tmp/group."))
    }
}
