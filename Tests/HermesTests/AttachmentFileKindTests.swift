import Testing
@testable import Hermes

@Suite("AttachmentFileKind")
struct AttachmentFileKindTests {
    @Test("documents are told apart by extension, case-insensitively")
    func kinds() {
        #expect(AttachmentFileKind.kind(forName: "report.pdf") == .pdf)
        #expect(AttachmentFileKind.kind(forName: "REPORT.PDF") == .pdf)
        #expect(AttachmentFileKind.kind(forName: "notes.docx") == .document)
        #expect(AttachmentFileKind.kind(forName: "plan.pages") == .document)
        #expect(AttachmentFileKind.kind(forName: "sheet.xlsx") == .spreadsheet)
        #expect(AttachmentFileKind.kind(forName: "data.csv") == .spreadsheet)
        #expect(AttachmentFileKind.kind(forName: "deck.pptx") == .presentation)
        #expect(AttachmentFileKind.kind(forName: "talk.key") == .presentation)
        #expect(AttachmentFileKind.kind(forName: "bundle.tar.gz") == .archive)
        #expect(AttachmentFileKind.kind(forName: "readme.md") == .text)
        #expect(AttachmentFileKind.kind(forName: "ada.vcf") == .contact)
        #expect(AttachmentFileKind.kind(forName: "TEAM.VCARD") == .contact)
        #expect(AttachmentFileKind.kind(forName: "blob") == .other)
        #expect(AttachmentFileKind.kind(forName: "") == .other)
    }

    @Test("every kind has a symbol and a label")
    func labels() {
        for name in ["a.pdf", "a.docx", "a.xlsx", "a.pptx", "a.zip", "a.txt", "a.vcf", "a.bin"] {
            let kind = AttachmentFileKind.kind(forName: name)
            #expect(!kind.symbol.isEmpty)
            #expect(!kind.label.isEmpty)
        }
    }
}
