import Foundation

/// A shake or crash report an app hands to Shireworks on the same device, redacted already, for Shireworks to pass on.
public struct HandedReport: Codable, Sendable, Equatable, Identifiable {
    /// A log or a picture that goes with it.
    public struct File: Codable, Sendable, Equatable {
        public var name: String
        /// Its MIME type ("image/png", "text/plain").
        public var contentType: String
        public var data: Data

        public init(name: String, contentType: String, data: Data) {
            self.name = name
            self.contentType = contentType
            self.data = data
        }
    }

    /// The report's own: handed over twice, it is still one.
    public var id: String
    /// "owner/name", the app's.
    public var repository: String
    public var app: String
    public var version: String
    public var title: String
    /// Markdown.
    public var text: String
    public var created: Date
    /// A crash's: the same for the same crash. Nil for a shake.
    public var signature: String?
    public var files: [File]

    public init(id: String = UUID().uuidString, repository: String, app: String, version: String, title: String, text: String,
                created: Date = Date(), signature: String? = nil, files: [File] = []) {
        self.id = id
        self.repository = repository
        self.app = app
        self.version = version
        self.title = title
        self.text = text
        self.created = created
        self.signature = signature
        self.files = files
    }

    /// The running app's name, for `app`.
    public static var appName: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return (info["CFBundleDisplayName"] ?? info["CFBundleName"]) as? String ?? ProcessInfo.processInfo.processName
    }
}
