import Foundation

/// Delimiter-separated text (CSV, TSV, semicolon and pipe files) read the way spreadsheets read it: RFC 4180 quoting
/// (quoted fields, embedded delimiters and line breaks, `""` for a quote), CR, LF and CRLF line ends, a byte order mark, and
/// the delimiter found from the first lines when the name does not say. Lenient where real files are: a stray quote inside
/// an unquoted field is text, text after a closing quote is kept, an unterminated quote runs to the end, blank lines are
/// skipped and short rows stay short. Pure and `Sendable`; parsing is meant to run off the main actor.
public enum DelimitedText {
    public enum Delimiter: UInt8, Sendable, CaseIterable {
        case comma = 0x2C
        case tab = 0x09
        case semicolon = 0x3B
        case pipe = 0x7C
    }

    /// How much of a file is read into a table: the first `rows` data rows (the header comes on top) and `columns` columns.
    public struct Limits: Sendable, Equatable {
        public var rows: Int
        public var columns: Int

        public init(rows: Int = 100_000, columns: Int = 256) {
            self.rows = rows
            self.columns = columns
        }

        public static let standard = Self()
    }

    /// The delimiter a file name or MIME type declares (`nil`: not a table). `.tsv` and `text/tab-separated-values` are tab
    /// separated; `.csv` and `text/csv` are comma separated but may turn out to use `;` (spreadsheets in many locales).
    public static func declaredDelimiter(name: String, mimeType: String? = nil) -> Delimiter? {
        switch FilePaths.extension(of: name) {
        case "csv": return .comma
        case "tsv", "tab": return .tab
        default: break
        }
        let media = mimeType?.lowercased().split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        switch media {
        case "text/csv", "application/csv", "text/x-csv": return .comma
        case "text/tab-separated-values": return .tab
        default: return nil
        }
    }

    /// The fence language of a code block that holds a table (`csv`, `tsv`).
    public static func declaredDelimiter(language: String?) -> Delimiter? {
        switch language?.lowercased() {
        case "csv": .comma
        case "tsv": .tab
        default: nil
        }
    }

    // MARK: Parsing

    public static func parse(_ text: String, hint: Delimiter? = nil, limits: Limits = .standard) -> DelimitedTable {
        var text = text
        return text.withUTF8 { parse(bytes: $0, hint: hint, limits: limits) }
    }

    /// Reads the bytes of a file: UTF-8 (with or without a byte order mark), UTF-16 with a byte order mark, else Windows-1252
    /// (what spreadsheets save in a Western locale). Only the first `limits.rows` rows are decoded, so a huge file costs what
    /// its start costs.
    public static func parse(data: Data, hint: Delimiter? = nil, limits: Limits = .standard) -> DelimitedTable {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            let text = String(data: data, encoding: .utf16) ?? ""
            return parse(text, hint: hint, limits: limits)
        }
        if !startsWithValidUTF8(data) {
            let text = String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) ?? ""
            return parse(text, hint: hint, limits: limits)
        }
        return data.withUnsafeBytes { raw in
            parse(bytes: raw.bindMemory(to: UInt8.self), hint: hint, limits: limits)
        }
    }

    /// The first 64 KiB read as UTF-8 (a multi-byte character cut by the window does not count against it).
    private static func startsWithValidUTF8(_ data: Data) -> Bool {
        let window = data.prefix(64 * 1024)
        let isCut = window.count < data.count
        for dropped in 0...(isCut ? 3 : 0) where window.count > dropped {
            if String(data: window.dropLast(dropped), encoding: .utf8) != nil { return true }
        }
        return window.isEmpty
    }

    static func parse(bytes: UnsafeBufferPointer<UInt8>, hint: Delimiter?, limits: Limits) -> DelimitedTable {
        let delimiter = sniff(bytes, hint: hint)
        let scanned = scanRecords(bytes, delimiter: delimiter.rawValue, maxRecords: limits.rows + 1, maxColumns: limits.columns)
        return DelimitedTable(delimiter: delimiter, scan: scanned)
    }

    // MARK: Scanner

    private static let quote: UInt8 = 0x22
    private static let lineFeed: UInt8 = 0x0A
    private static let carriageReturn: UInt8 = 0x0D

    struct Scan {
        var fields: [String] = []
        /// Index into `fields` where each record starts, and one past the last.
        var starts: [Int] = [0]
        var columnCount = 0
        /// More records followed the last one kept.
        var stoppedEarly = false
        var droppedColumns = false

        var recordCount: Int { starts.count - 1 }
    }

    static func scanRecords(_ buf: UnsafeBufferPointer<UInt8>, delimiter: UInt8, maxRecords: Int, maxColumns: Int) -> Scan {
        var scan = Scan()
        let count = buf.count
        var i = 0
        // A byte order mark is not part of the first field.
        if count >= 3, buf[0] == 0xEF, buf[1] == 0xBB, buf[2] == 0xBF { i = 3 }
        var scratch: [UInt8] = []

        while i < count {
            // Blank lines are not records.
            if buf[i] == lineFeed { i += 1; continue }
            if buf[i] == carriageReturn {
                i += 1
                if i < count, buf[i] == lineFeed { i += 1 }
                continue
            }
            if scan.recordCount == maxRecords {
                scan.stoppedEarly = true
                break
            }
            var inRecord = 0
            while true {
                let value = readField(buf, at: &i, delimiter: delimiter, scratch: &scratch)
                if inRecord < maxColumns {
                    scan.fields.append(value)
                    inRecord += 1
                } else {
                    scan.droppedColumns = true
                }
                guard i < count else { break }
                let byte = buf[i]
                i += 1
                if byte == delimiter { continue }
                if byte == carriageReturn, i < count, buf[i] == lineFeed { i += 1 }
                break
            }
            scan.starts.append(scan.fields.count)
            scan.columnCount = max(scan.columnCount, inRecord)
        }
        return scan
    }

    private static func endsField(_ byte: UInt8, delimiter: UInt8) -> Bool {
        byte == delimiter || byte == lineFeed || byte == carriageReturn
    }

    /// The field that starts at `i`, leaving `i` on the byte that ended it (a delimiter, a line end, or the end of the text).
    private static func readField(
        _ buf: UnsafeBufferPointer<UInt8>, at i: inout Int, delimiter: UInt8, scratch: inout [UInt8]
    ) -> String {
        let count = buf.count
        guard i < count, buf[i] == quote else {
            let start = i
            while i < count, !endsField(buf[i], delimiter: delimiter) { i += 1 }
            // swiftlint:disable:next optional_data_string_conversion - lossy decode is intended; a bad byte must not drop the cell
            return String(decoding: UnsafeBufferPointer(rebasing: buf[start..<i]), as: UTF8.self)
        }
        i += 1
        scratch.removeAll(keepingCapacity: true)
        while i < count {
            let byte = buf[i]
            if byte == quote {
                if i + 1 < count, buf[i + 1] == quote {
                    scratch.append(quote)
                    i += 2
                    continue
                }
                i += 1
                break
            }
            scratch.append(byte)
            i += 1
        }
        // Whatever follows the closing quote, up to the delimiter, is kept as it is.
        while i < count, !endsField(buf[i], delimiter: delimiter) {
            scratch.append(buf[i])
            i += 1
        }
        // swiftlint:disable:next optional_data_string_conversion - lossy decode is intended; a bad byte must not drop the cell
        return String(decoding: scratch, as: UTF8.self)
    }

    // MARK: Delimiter

    /// The delimiter of the text: the one that splits the first lines into the same number of fields (at least two) on the most
    /// lines. On a tie the declared one wins, then the one with more columns, then the order comma, tab, semicolon, pipe.
    static func sniff(_ buf: UnsafeBufferPointer<UInt8>, hint: Delimiter?) -> Delimiter {
        let window = UnsafeBufferPointer(rebasing: buf[0..<min(buf.count, 64 * 1024)])
        let isCut = window.count < buf.count
        var best: (delimiter: Delimiter, rows: Int, columns: Int)?
        for candidate in [Delimiter.comma, .tab, .semicolon, .pipe] {
            let scan = scanRecords(window, delimiter: candidate.rawValue, maxRecords: 40, maxColumns: 1024)
            // The window may cut its last line.
            var counts: [Int] = []
            for record in 0..<scan.recordCount { counts.append(scan.starts[record + 1] - scan.starts[record]) }
            if isCut || scan.stoppedEarly, counts.count > 1 { counts.removeLast() }
            var tally: [Int: Int] = [:]
            for count in counts where count >= 2 { tally[count, default: 0] += 1 }
            guard let (columns, rows) = tally.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }) else { continue }
            guard let current = best else {
                best = (candidate, rows, columns)
                continue
            }
            if rows > current.rows
                || (rows == current.rows && candidate == hint && current.delimiter != hint)
                || (rows == current.rows && current.delimiter != hint && columns > current.columns) {
                best = (candidate, rows, columns)
            }
        }
        return best?.delimiter ?? hint ?? .comma
    }

    // MARK: Numbers

    /// A cell that reads as a number: an optional sign or currency symbol, digits with grouping, a decimal part, an exponent,
    /// a percent sign. Text such as "12 Main St" is not.
    static func looksNumeric(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            var i = 0
            let end = bytes.count
            func skipSpaces() { while i < end, bytes[i] == 0x20 { i += 1 } }
            skipSpaces()
            if i < end, bytes[i] == 0x2B || bytes[i] == 0x2D { i += 1 }
            i += currencyLength(bytes, at: i)
            skipSpaces()
            var digits = 0
            var dots = 0
            var commas = 0
            var endsInSeparator = false
            while i < end {
                let byte = bytes[i]
                if byte >= 0x30, byte <= 0x39 {
                    digits += 1
                    endsInSeparator = false
                } else if byte == 0x2C || byte == 0x2E || byte == 0x5F || byte == 0x27 {
                    guard digits > 0 || byte == 0x2E else { return false }
                    endsInSeparator = byte != 0x2E
                    if byte == 0x2E { dots += 1 } else if byte == 0x2C { commas += 1 }
                } else {
                    break
                }
                i += 1
            }
            // "10.0.0.1" is an address, "1.234.567,89" a number.
            guard dots <= 1 || commas > 0, digits > 0, !endsInSeparator else { return false }
            if i < end, bytes[i] == 0x65 || bytes[i] == 0x45 {
                i += 1
                if i < end, bytes[i] == 0x2B || bytes[i] == 0x2D { i += 1 }
                var exponent = 0
                while i < end, bytes[i] >= 0x30, bytes[i] <= 0x39 {
                    exponent += 1
                    i += 1
                }
                guard exponent > 0 else { return false }
            }
            if i < end, bytes[i] == 0x25 { i += 1 }
            skipSpaces()
            return i == end
        }
    }

    /// How many bytes of a currency symbol start at `i`: `$`, `£`, `¥`, `€` (none: 0).
    private static func currencyLength(_ bytes: UnsafeBufferPointer<UInt8>, at i: Int) -> Int {
        let end = bytes.count
        if i < end, bytes[i] == 0x24 { return 1 }
        if i + 1 < end, bytes[i] == 0xC2, bytes[i + 1] == 0xA3 || bytes[i + 1] == 0xA5 { return 2 }
        if i + 2 < end, bytes[i] == 0xE2, bytes[i + 1] == 0x82, bytes[i + 2] == 0xAC { return 3 }
        return 0
    }
}

/// The records of a delimited text, row-major in one array (a 100 000-row table is one allocation of strings, not 100 000 arrays).
/// Record 0 is the header. A record shorter than `columnCount` reads as empty past its end.
public struct DelimitedTable: Sendable {
    /// What is known about one column from all of its rows.
    public struct Column: Sendable, Equatable {
        /// Most of its cells read as numbers: drawn right-aligned.
        public var isNumeric: Bool
        /// The longest cells (by bytes, longest first, at most three, header excluded): what a column's width is measured from.
        public var widest: [String]
    }

    public let delimiter: DelimitedText.Delimiter
    public let columnCount: Int
    /// Header included.
    public let recordCount: Int
    /// The first rows are all there is of the table here: the row limit was reached and more rows follow in the text.
    public let isRowLimited: Bool
    /// Some row had more columns than the limit; the rest were left out.
    public let isColumnLimited: Bool
    public let columns: [Column]

    private let fields: [String]
    private let starts: [Int]

    /// Rows below the header.
    public var rowCount: Int { max(recordCount - 1, 0) }

    /// How many records the numeric guess looks at.
    static let numericSample = 2_000

    init(delimiter: DelimitedText.Delimiter, scan: DelimitedText.Scan) {
        self.delimiter = delimiter
        columnCount = scan.columnCount
        recordCount = scan.recordCount
        isRowLimited = scan.stoppedEarly
        isColumnLimited = scan.droppedColumns
        fields = scan.fields
        starts = scan.starts
        columns = Self.profile(scan)
    }

    public func value(record: Int, column: Int) -> String {
        let start = starts[record]
        return column < starts[record + 1] - start ? fields[start + column] : ""
    }

    /// One record padded to `columnCount`.
    public func values(ofRecord record: Int) -> [String] {
        (0..<columnCount).map { value(record: record, column: $0) }
    }

    /// Every record, header first (for tests and small tables).
    public var records: [[String]] { (0..<recordCount).map(values(ofRecord:)) }

    private static func profile(_ scan: DelimitedText.Scan) -> [Column] {
        let columnCount = scan.columnCount
        guard columnCount > 0 else { return [] }
        var longest = [Int](repeating: 0, count: columnCount * 3)
        var strings = [String](repeating: "", count: columnCount * 3)
        var numbers = [Int](repeating: 0, count: columnCount)
        var filled = [Int](repeating: 0, count: columnCount)
        for record in 1..<max(scan.recordCount, 1) {
            let start = scan.starts[record]
            let width = scan.starts[record + 1] - start
            for column in 0..<width {
                let value = scan.fields[start + column]
                let length = value.utf8.count
                guard length > 0 else { continue }
                let base = column * 3
                if length > longest[base + 2] {
                    var slot = 2
                    while slot > 0, longest[base + slot - 1] < length {
                        longest[base + slot] = longest[base + slot - 1]
                        strings[base + slot] = strings[base + slot - 1]
                        slot -= 1
                    }
                    longest[base + slot] = length
                    strings[base + slot] = value
                }
                if record <= numericSample {
                    filled[column] += 1
                    if DelimitedText.looksNumeric(value) { numbers[column] += 1 }
                }
            }
        }
        return (0..<columnCount).map { column in
            let base = column * 3
            let widest = (0..<3).compactMap { longest[base + $0] > 0 ? strings[base + $0] : nil }
            return Column(isNumeric: filled[column] > 0 && numbers[column] * 10 >= filled[column] * 9, widest: widest)
        }
    }
}
