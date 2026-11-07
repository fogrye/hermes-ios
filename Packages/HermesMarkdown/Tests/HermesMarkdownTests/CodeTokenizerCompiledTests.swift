import Testing
import HermesMarkdown

@Suite("CodeTokenizer – compiled languages added later")
struct CodeTokenizerCompiledTests {
    @Test("dart: nested comments, annotations, interpolation, triple and raw strings")
    func dart() {
        let t = codeTokens(##"""
        // comment
        /* outer /* nested */ still */
        @override
        class Foo extends Bar<String> {
          final int x = 0x1F;
          String name = 'hi $name and ${map['k']}';
          var m = '''multi
        line''';
          var r = r'raw\n';
        }
        """##, "dart")
        #expect(codeTexts(.comment, in: t) == ["// comment", "/* outer /* nested */ still */"])
        for word in ["@override", "class", "extends", "final", "var"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        for name in ["Foo", "Bar", "String", "int"] {
            #expect(codeTexts(.type, in: t).contains(name), "\(name)")
        }
        #expect(codeTexts(.string, in: t) == [
            "'hi $name and ${map['k']}'", "'''multi\nline'''", #"r'raw\n'"#,
        ])
        #expect(codeTexts(.number, in: t) == ["0x1F"])
    }

    @Test("scala: nested comments, annotations, interpolators, triple quotes, chars and symbols")
    func scala() {
        let t = codeTokens(##"""
        // c
        /* a /* nested */ b */
        @tailrec
        def f(x: Int): Option[String] = {
          val s = s"hi ${m("k")} $x"
          val q = """raw
        text"""
          val c = 'a'
          val sym = 'sym
          x match { case Some(v) => v; case _ => 0 }
        }
        case class P(name: String)
        """##, "sc")
        #expect(codeTexts(.comment, in: t) == ["// c", "/* a /* nested */ b */"])
        for word in ["@tailrec", "def", "val", "match", "case", "class"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        for name in ["Int", "Option", "String", "Some"] {
            #expect(codeTexts(.type, in: t).contains(name), "\(name)")
        }
        #expect(codeTexts(.string, in: t) == [
            #"s"hi ${m("k")} $x""#, "\"\"\"raw\ntext\"\"\"", "'a'", "'sym",
        ])
        #expect(codeTexts(.number, in: t) == ["0"])
    }

    @Test("zig: builtins, multiline strings, char literals, sized types")
    func zig() {
        let t = codeTokens(##"""
        const std = @import("std");
        // comment
        pub fn main() !void {
            const x: u32 = 0xFF;
            const s = "a\"b";
            const c = '\n';
            const ml =
                \\line one
                \\line two
            ;
            var i: usize = 0;
        }
        """##, "zig")
        #expect(codeTexts(.comment, in: t) == ["// comment"])
        for word in ["const", "@import", "pub", "fn", "var"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        for name in ["void", "u32", "usize"] {
            #expect(codeTexts(.type, in: t).contains(name), "\(name)")
        }
        #expect(codeTexts(.string, in: t) == [
            "\"std\"", #""a\"b""#, #"'\n'"#, #"\\line one"#, #"\\line two"#,
        ])
        #expect(codeTexts(.number, in: t) == ["0xFF", "0"])
    }

    @Test("protobuf: keywords, scalar and message types, field numbers")
    func protobuf() {
        let t = codeTokens("""
        syntax = "proto3";
        package foo.bar;
        // comment
        message Req { string name = 1; repeated int32 ids = 2; Timestamp ts = 3; }
        service Svc { rpc Get(Req) returns (stream Resp); }
        enum E { A = 0; }
        oneof x { bool b = 4; }
        """, "proto")
        #expect(codeTexts(.comment, in: t) == ["// comment"])
        for word in ["syntax", "package", "message", "repeated", "service", "rpc", "returns", "stream", "enum", "oneof"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        for name in ["string", "int32", "bool", "Req", "Timestamp", "Svc", "Resp"] {
            #expect(codeTexts(.type, in: t).contains(name), "\(name)")
        }
        #expect(codeTexts(.string, in: t) == ["\"proto3\""])
        #expect(codeTexts(.number, in: t) == ["1", "2", "3", "0", "4"])
    }
}
