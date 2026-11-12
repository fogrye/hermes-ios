import Foundation
import Testing
@testable import HermesCore

@Suite("Delimited text")
struct DelimitedTextTests {
    private func rows(_ text: String, hint: DelimitedText.Delimiter? = nil) -> [[String]] {
        DelimitedText.parse(text, hint: hint).records
    }

    // MARK: RFC 4180

    @Test("plain rows and a header")
    func plain() {
        let table = DelimitedText.parse("name,age\nAda,36\nGrace,45\n")
        #expect(table.records == [["name", "age"], ["Ada", "36"], ["Grace", "45"]])
        #expect(table.columnCount == 2)
        #expect(table.recordCount == 3)
        #expect(table.rowCount == 2)
        #expect(table.delimiter == .comma)
    }

    @Test("quoted fields keep delimiters, line breaks and doubled quotes")
    func quoted() {
        let text = "id,note\r\n1,\"a, b\"\r\n2,\"line one\nline two\"\r\n3,\"she said \"\"hi\"\"\"\r\n4,\"\"\r\n"
        #expect(rows(text) == [
            ["id", "note"], ["1", "a, b"], ["2", "line one\nline two"], ["3", "she said \"hi\""], ["4", ""],
        ])
    }

    @Test("CRLF, lone CR and LF all end a row, and a trailing line end adds none")
    func lineEnds() {
        #expect(rows("a,b\r\nc,d\r\n") == [["a", "b"], ["c", "d"]])
        #expect(rows("a,b\rc,d\r") == [["a", "b"], ["c", "d"]])
        #expect(rows("a,b\nc,d") == [["a", "b"], ["c", "d"]])
    }

    @Test("a quoted CRLF stays in the field as it was written")
    func quotedCRLF() {
        #expect(rows("a,b\n\"x\r\ny\",z\n") == [["a", "b"], ["x\r\ny", "z"]])
    }

    @Test("a byte order mark is not part of the first header")
    func byteOrderMark() {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("name,city\nAda,London\n".utf8)
        let table = DelimitedText.parse(data: data)
        #expect(table.records.first == ["name", "city"])
        #expect(DelimitedText.parse(data: Data("\u{FEFF}a,b\n1,2".utf8)).records.first == ["a", "b"])
    }

    @Test("empty fields, a trailing delimiter and ragged rows")
    func empties() {
        let table = DelimitedText.parse("a,b,c\n1,,3\n4,5,\n6\n")
        #expect(table.records == [["a", "b", "c"], ["1", "", "3"], ["4", "5", ""], ["6", "", ""]])
        #expect(table.value(record: 3, column: 2).isEmpty)
        #expect(table.columnCount == 3)
    }

    @Test("blank lines are not rows, but a blank quoted line inside a field is kept")
    func blankLines() {
        #expect(rows("a,b\n\n1,2\n\n\n3,4\n") == [["a", "b"], ["1", "2"], ["3", "4"]])
        #expect(rows("a,b\n\"x\n\ny\",1\n") == [["a", "b"], ["x\n\ny", "1"]])
    }

    @Test("a stray quote is text, text after a closing quote is kept, an open quote runs to the end")
    func lenient() {
        #expect(rows("a,b\n5\" pipe,x\n") == [["a", "b"], ["5\" pipe", "x"]])
        #expect(rows("a,b\n\"q\"tail,x\n") == [["a", "b"], ["qtail", "x"]])
        #expect(rows("a,b\n1,\"never closed\n2,3") == [["a", "b"], ["1", "never closed\n2,3"]])
    }

    @Test("Unicode survives, including multi-byte characters next to the delimiter")
    func unicode() {
        #expect(rows("名前,都市\n太郎,東京\nZoë,\"São Paulo\"\n😀,x") == [
            ["名前", "都市"], ["太郎", "東京"], ["Zoë", "São Paulo"], ["😀", "x"],
        ])
    }

    @Test("empty and blank text is an empty table")
    func empty() {
        let table = DelimitedText.parse("")
        #expect(table.recordCount == 0)
        #expect(table.columnCount == 0)
        #expect(table.columns.isEmpty)
        #expect(DelimitedText.parse("\n\r\n").recordCount == 0)
        #expect(DelimitedText.parse("only,header").rowCount == 0)
    }

    // MARK: Delimiter

    @Test("tab, semicolon and pipe are found from the first lines")
    func sniffing() {
        #expect(DelimitedText.parse("a\tb\tc\n1\t2\t3\n").delimiter == .tab)
        #expect(DelimitedText.parse("a;b;c\n1;2;3\n").delimiter == .semicolon)
        #expect(DelimitedText.parse("a|b|c\n1|2|3\n").delimiter == .pipe)
        #expect(DelimitedText.parse("a,b,c\n1,2,3\n").delimiter == .comma)
    }

    @Test("a semicolon file with decimal commas is a semicolon file")
    func decimalCommas() {
        let table = DelimitedText.parse("item;price\napple;1,5\npear;2,25\nplum;3,10\n", hint: .comma)
        #expect(table.delimiter == .semicolon)
        #expect(table.records[1] == ["apple", "1,5"])
    }

    @Test("delimiters inside quotes do not count")
    func sniffIgnoresQuoted() {
        let table = DelimitedText.parse("\"a;b;c\",\"d;e\"\n\"x;y;z\",\"1;2\"\n")
        #expect(table.delimiter == .comma)
        #expect(table.records == [["a;b;c", "d;e"], ["x;y;z", "1;2"]])
    }

    @Test("the declared delimiter breaks a tie, and a single column falls back to it")
    func declared() {
        #expect(DelimitedText.parse("a\nb\nc\n", hint: .tab).delimiter == .tab)
        #expect(DelimitedText.parse("a\nb\nc\n").delimiter == .comma)
        #expect(DelimitedText.parse("a,b\tc\n1,2\t3\n", hint: .tab).delimiter == .tab)
        #expect(DelimitedText.parse("a,b\tc\n1,2\t3\n", hint: .comma).delimiter == .comma)
    }

    @Test("names, MIME types and fence languages declare a delimiter")
    func declarations() {
        #expect(DelimitedText.declaredDelimiter(name: "data.CSV") == .comma)
        #expect(DelimitedText.declaredDelimiter(name: "data.tsv") == .tab)
        #expect(DelimitedText.declaredDelimiter(name: "export", mimeType: "text/csv; charset=utf-8") == .comma)
        #expect(DelimitedText.declaredDelimiter(name: "export", mimeType: "text/tab-separated-values") == .tab)
        #expect(DelimitedText.declaredDelimiter(name: "notes.txt", mimeType: "text/plain") == nil)
        #expect(DelimitedText.declaredDelimiter(language: "CSV") == .comma)
        #expect(DelimitedText.declaredDelimiter(language: "swift") == nil)
    }

    // MARK: Encodings

    @Test("bytes that are not UTF-8 read as Windows-1252")
    func windows1252() {
        let data = Data("name,city\nJos".utf8) + Data([0xE9]) + Data(",M".utf8) + Data([0xFC]) + Data("nchen\n".utf8)
        #expect(DelimitedText.parse(data: data).records[1] == ["José", "München"])
    }

    @Test("UTF-16 with a byte order mark is read")
    func utf16() throws {
        let data = try #require("a\tb\n1\t2\n".data(using: .utf16))
        #expect(DelimitedText.parse(data: data).records == [["a", "b"], ["1", "2"]])
    }

    @Test("a multi-byte character cut by the sampling window does not make a UTF-8 file look like Windows-1252")
    func cutCharacter() {
        var text = "a,b\n"
        while text.utf8.count < 64 * 1024 - 1 { text += "é,é\n" }
        text += "é,é\n"
        let table = DelimitedText.parse(data: Data(text.utf8))
        #expect(table.records[1] == ["é", "é"])
    }

    // MARK: Limits

    @Test("the row limit stops the scan and says so")
    func rowLimit() {
        let text = "n\n" + (1...50).map(String.init).joined(separator: "\n")
        let limited = DelimitedText.parse(text, limits: .init(rows: 10, columns: 8))
        #expect(limited.rowCount == 10)
        #expect(limited.isRowLimited)
        #expect(limited.value(record: 10, column: 0) == "10")
        let exact = DelimitedText.parse(text + "\n\n", limits: .init(rows: 50, columns: 8))
        #expect(exact.rowCount == 50)
        #expect(!exact.isRowLimited, "blank lines after the last row are not more rows")
    }

    @Test("the column limit drops the extra columns and says so")
    func columnLimit() {
        let table = DelimitedText.parse("a,b,c,d,e\n1,2,3,4,5\n", limits: .init(rows: 10, columns: 3))
        #expect(table.columnCount == 3)
        #expect(table.records == [["a", "b", "c"], ["1", "2", "3"]])
        #expect(table.isColumnLimited)
    }

    // MARK: Column facts

    @Test("a column of numbers (signs, currency, grouping, percent, exponents) is numeric, a column of words is not")
    func numericColumns() {
        let table = DelimitedText.parse("""
        id,price,name,share,when
        1,"$1,234.50",Ada,12%,2024-01-05
        2,-3.5,Grace,7.5%,2024-02-06
        3,1e6,12 Main St,0.1%,2024-03-07
        """)
        #expect(table.columns.map(\.isNumeric) == [true, true, false, true, false])
    }

    @Test("numbers: what counts")
    func numberShapes() {
        for text in ["42", "-42", "+4.5", "1,234,567", "1.234.567,89", "$9.99", "€ 10", "£5", "¥1000", "50%", "6.02e23", "1E-9", ".5"] {
            #expect(DelimitedText.looksNumeric(text), "\(text)")
        }
        for text in ["", "-", ".", "abc", "12 Main St", "10.0.0.1", "2024-01-05", "1e", "1,", "N/A", "0x1F"] {
            #expect(!DelimitedText.looksNumeric(text), "\(text)")
        }
    }

    @Test("the widest cells of a column are kept, longest first, for measuring")
    func widest() {
        let table = DelimitedText.parse("k,v\na,x\nbbb,y\ncc,zzzzzz\ndddd,\neeeee,q\n")
        #expect(table.columns[0].widest == ["eeeee", "dddd", "bbb"])
        #expect(table.columns[1].widest == ["zzzzzz", "x", "y"])
    }

    @Test("a mostly-empty column is numeric when what is filled is")
    func sparse() {
        let table = DelimitedText.parse("a,b\n1,\n2,x\n3,\n")
        #expect(table.columns[0].isNumeric)
        #expect(!table.columns[1].isNumeric)
    }

    // MARK: Size

    @Test("fifty thousand rows parse in well under a second")
    func large() {
        var text = "id,name,score,note\n"
        for i in 1...50_000 { text += "\(i),name \(i),\(Double(i) / 7),\"note, \(i)\"\n" }
        let start = ContinuousClock.now
        let table = DelimitedText.parse(text)
        let elapsed = ContinuousClock.now - start
        #expect(table.rowCount == 50_000)
        #expect(table.value(record: 50_000, column: 3) == "note, 50000")
        #expect(table.columns[2].isNumeric)
        #expect(elapsed < .seconds(2), "took \(elapsed)")
    }
}
