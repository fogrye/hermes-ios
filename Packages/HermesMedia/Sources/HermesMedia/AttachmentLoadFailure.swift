import Foundation

/// Why a picked item or file could not be attached: each way that was tried and what it answered. Shown to the user with
/// the reason, and kept with the diagnostics reports. It holds type identifiers, error domains and codes, never content or
/// file names.
public struct AttachmentLoadFailure: Error, Encodable, Equatable, Sendable {
    public struct Attempt: Encodable, Equatable, Sendable {
        /// "file" (the item's file), "data" (its bytes), "read" (a file from disk); "+decode" when the bytes arrived but
        /// are no picture that can be opened.
        public var path: String
        public var domain: String
        public var code: Int
        /// The error one level down, as "domain code".
        public var underlying: String?
    }

    public var types: [String]
    public var attempts: [Attempt]
    /// The last error in the system's words (not kept in the report: they can name the file).
    public var reason: String

    enum CodingKeys: String, CodingKey { case types, attempts }

    var subject: String = "file"

    static func attempt(_ path: String, _ error: any Error) -> Attempt {
        let error = error as NSError
        let underlying = (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { "\($0.domain) \($0.code)" }
        return Attempt(path: path, domain: error.domain, code: error.code, underlying: underlying)
    }

    /// The photo library or the network would not hand over the original: it is in iCloud only.
    var isCloudDownload: Bool {
        attempts.contains { attempt in
            [attempt.domain, attempt.underlying ?? ""].contains {
                $0.hasPrefix("NSURLErrorDomain") || $0.hasPrefix("CKErrorDomain") || $0.hasPrefix("CloudPhotoLibraryErrorDomain")
            } || (attempt.domain == "PHPhotosErrorDomain" && (attempt.code == 3164 || attempt.code == 3169))
        }
    }
}

extension AttachmentLoadFailure: LocalizedError {
    public var errorDescription: String? {
        let code = attempts.last.map { " (\($0.domain) \($0.code))" } ?? ""
        if isCloudDownload { return "This photo is in iCloud and could not be downloaded: \(reason)\(code)" }
        return "That \(subject) couldn't be read: \(reason)\(code)"
    }
}
