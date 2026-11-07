import Foundation

/// A `multipart/form-data` body written to a file, so a large upload is streamed from disk by the transport and never held
/// in memory.
struct MultipartBody {
    let boundary: String
    let fileURL: URL

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    /// Writes `fields` as text parts and the file at `source` as the part named `fileField`, in that order (the server
    /// reads the form fields before the file). The copy runs in `chunkSize` pieces.
    static func write(
        fields: [(name: String, value: String)],
        fileField: String,
        fileName: String,
        mimeType: String,
        source: URL,
        to destination: URL,
        boundary: String = "hermes-\(UUID().uuidString)",
        chunkSize: Int = 256 * 1024
    ) throws -> Self {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var head = ""
        for field in fields {
            head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(field.name))\"\r\n\r\n\(field.value)\r\n"
        }
        head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(fileField))\"; filename=\"\(quoted(fileName))\"\r\n"
        head += "Content-Type: \(mimeType)\r\n\r\n"
        try output.write(contentsOf: Data(head.utf8))

        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }
        try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        return Self(boundary: boundary, fileURL: destination)
    }

    /// A header parameter value: quotes and line breaks cannot appear inside it.
    private static func quoted(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }
}
