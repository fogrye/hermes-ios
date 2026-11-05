import Foundation

/// Declarative description of a language for `CodeLexer`.
struct LanguageSpec: Sendable {
    enum Family: Sendable {
        case generic, json, yaml, markup, bash, python, rust, sql
    }

    var family: Family = .generic
    var keywords: Set<String> = []
    var types: Set<String> = []
    var caseInsensitive = false
    var lineComments: [[UInt8]] = []
    var blockComment: (open: [UInt8], close: [UInt8])?
    /// String delimiters (`"`, `'`, `` ` ``).
    var quotes: [UInt8] = []
    /// Delimiters whose strings may span lines.
    var multilineQuotes: [UInt8] = []
    var tripleQuotes = false
    /// Lowercased string prefixes (`f`, `rb`, …) recognised right before a quote.
    var stringPrefixes: Set<String> = []
    /// Capitalised identifiers containing a lowercase letter are types.
    var capitalizedTypes = false
    /// `@name` is an attribute/decorator/annotation.
    var atAttributes = false
    /// `#name` is a preprocessor directive / compiler directive.
    var hashDirectives = false
    var dollarIdentifiers = false
}

enum CodeLanguages {
    static func spec(for language: String?) -> LanguageSpec? {
        guard var name = language?.lowercased().trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        if name.hasPrefix("language-") { name = String(name.dropFirst("language-".count)) }
        guard let id = aliases[name] else { return nil }
        return specs[id]
    }

    private enum ID: Hashable {
        case swift, python, javascript, json, bash, go, rust, yaml, markup, sql
        case c, cpp, objc, java, kotlin, csharp
    }

    private static let aliases: [String: ID] = [
        "swift": .swift,
        "python": .python, "py": .python, "python3": .python, "py3": .python,
        "javascript": .javascript, "js": .javascript, "jsx": .javascript, "mjs": .javascript, "cjs": .javascript,
        "node": .javascript, "typescript": .javascript, "ts": .javascript, "tsx": .javascript,
        "json": .json, "jsonc": .json, "json5": .json, "jsonl": .json,
        "bash": .bash, "sh": .bash, "zsh": .bash, "shell": .bash, "shellscript": .bash, "console": .bash,
        "go": .go, "golang": .go,
        "rust": .rust, "rs": .rust,
        "yaml": .yaml, "yml": .yaml,
        "html": .markup, "xml": .markup, "svg": .markup, "xhtml": .markup, "htm": .markup,
        "sql": .sql, "postgres": .sql, "postgresql": .sql, "mysql": .sql, "sqlite": .sql, "psql": .sql,
        "c": .c, "h": .c,
        "cpp": .cpp, "c++": .cpp, "cc": .cpp, "cxx": .cpp, "hpp": .cpp, "hh": .cpp,
        "objc": .objc, "objective-c": .objc, "objectivec": .objc, "m": .objc, "mm": .objc,
        "java": .java,
        "kotlin": .kotlin, "kt": .kotlin, "kts": .kotlin,
        "csharp": .csharp, "c#": .csharp, "cs": .csharp,
    ]

    private static func words(_ s: String) -> Set<String> {
        Set(s.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
    }

    private static func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    private static let specs: [ID: LanguageSpec] = [
        .swift: swift, .python: python, .javascript: javascript, .json: json, .bash: bash, .go: go,
        .rust: rust, .yaml: yaml, .markup: markup, .sql: sql, .c: c, .cpp: cpp, .objc: objc, .java: java,
        .kotlin: kotlin, .csharp: csharp,
    ]

    private static let swift = LanguageSpec(
        keywords: words("""
        associatedtype class deinit enum extension fileprivate func import init inout internal let open operator \
        private precedencegroup protocol public rethrows static struct subscript typealias var break case catch \
        continue default defer do else fallthrough for guard if in repeat return throw switch where while as \
        Any await async await is nil self Self super throws throw try true false some any actor nonisolated \
        isolated mutating nonmutating override final lazy weak unowned required convenience indirect get set \
        willSet didSet macro consuming borrowing each package
        """),
        types: words("""
        Int Int8 Int16 Int32 Int64 UInt UInt8 UInt16 UInt32 UInt64 Float Double Bool String Character Array \
        Dictionary Set Optional Result Void Never Data Date URL UUID Error Sendable AnyObject Codable \
        Encodable Decodable Hashable Equatable Comparable Identifiable
        """),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22],
        tripleQuotes: true,
        capitalizedTypes: true,
        atAttributes: true,
        hashDirectives: true
    )

    private static let python = LanguageSpec(
        family: .python,
        keywords: words("""
        False None True and as assert async await break class continue def del elif else except finally for \
        from global if import in is lambda nonlocal not or pass raise return try while with yield match case \
        self cls print
        """),
        types: words("int str float bool list dict set tuple bytes bytearray frozenset object complex type range"),
        lineComments: [bytes("#")],
        quotes: [0x22, 0x27],
        tripleQuotes: true,
        stringPrefixes: words("f r b u rb br fr rf"),
        capitalizedTypes: true,
        atAttributes: true
    )

    private static let javascript = LanguageSpec(
        keywords: words("""
        async await break case catch class const continue debugger default delete do else export extends \
        finally for from function if import in instanceof let new of return static super switch this throw \
        try typeof var void while with yield true false null undefined NaN Infinity as type interface enum \
        implements namespace declare abstract readonly private public protected keyof is get set satisfies \
        override
        """),
        types: words("""
        string number boolean any unknown never void object symbol bigint Array Map Set Promise Record \
        Partial Required Readonly Date RegExp Error
        """),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27, 0x60],
        multilineQuotes: [0x60],
        capitalizedTypes: true,
        dollarIdentifiers: true
    )

    private static let json = LanguageSpec(
        family: .json,
        keywords: words("true false null"),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22]
    )

    private static let bash = LanguageSpec(
        family: .bash,
        keywords: words("""
        if then else elif fi for while until do done case esac in function select time return exit break \
        continue local export readonly declare typeset unset set shift source alias unalias eval exec trap \
        cd echo printf read test true false sudo
        """),
        lineComments: [bytes("#")],
        quotes: [0x22, 0x27, 0x60]
    )

    private static let go = LanguageSpec(
        keywords: words("""
        break case chan const continue default defer else fallthrough for func go goto if import interface \
        map package range return select struct switch type var true false nil iota
        """),
        types: words("""
        bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint \
        uint8 uint16 uint32 uint64 uintptr any comparable
        """),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27, 0x60],
        multilineQuotes: [0x60],
        capitalizedTypes: true
    )

    private static let rust = LanguageSpec(
        family: .rust,
        keywords: words("""
        as async await break const continue crate dyn else enum extern false fn for if impl in let loop match \
        mod move mut pub ref return self Self static struct super trait true type unsafe use where while \
        union macro_rules
        """),
        types: words("""
        bool char str i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 String Vec Option Result \
        Box Rc Arc HashMap HashSet BTreeMap Some None Ok Err
        """),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22],
        stringPrefixes: words("b"),
        capitalizedTypes: true
    )

    private static let yaml = LanguageSpec(
        family: .yaml,
        keywords: words("true false null yes no on off True False Null Yes No On Off TRUE FALSE NULL ~"),
        lineComments: [bytes("#")],
        quotes: [0x22, 0x27]
    )

    private static let markup = LanguageSpec(family: .markup, quotes: [0x22, 0x27])

    private static let sql = LanguageSpec(
        family: .sql,
        keywords: words("""
        select from where and or not in is null like between exists insert into values update set delete \
        create alter drop table index view database schema join inner outer left right full cross on as \
        group by order having limit offset union all distinct case when then else end asc desc primary \
        key foreign references default unique constraint check add column begin commit rollback \
        transaction with recursive returning using truncate grant revoke if replace trigger function \
        procedure return returns declare cascade explain analyze true false
        """),
        types: words("""
        int integer bigint smallint tinyint serial bigserial decimal numeric real double float boolean bool \
        char varchar text blob date time timestamp timestamptz datetime interval json jsonb uuid bytea \
        money binary varbinary
        """),
        caseInsensitive: true,
        lineComments: [bytes("--")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x27]
    )

    private static let cKeywords = """
        auto break case const continue default do else enum extern for goto if inline register restrict \
        return sizeof static struct switch typedef union volatile while true false NULL
        """
    private static let cTypes = """
        int char long float double short signed unsigned void bool _Bool size_t ssize_t ptrdiff_t FILE \
        uint8_t uint16_t uint32_t uint64_t int8_t int16_t int32_t int64_t intptr_t uintptr_t
        """

    private static let c = LanguageSpec(
        keywords: words(cKeywords),
        types: words(cTypes),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27],
        hashDirectives: true
    )

    private static let cpp = LanguageSpec(
        keywords: words(cKeywords + """
         alignas alignof and catch class concept consteval constexpr constinit const_cast co_await co_return \
        co_yield decltype delete dynamic_cast explicit export final friend mutable namespace new noexcept \
        not nullptr operator or override private protected public reinterpret_cast requires static_assert \
        static_cast template this thread_local throw try typeid typename using virtual
        """),
        types: words(cTypes + " string wstring char8_t char16_t char32_t wchar_t auto"),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27],
        capitalizedTypes: true,
        hashDirectives: true
    )

    private static let objc = LanguageSpec(
        keywords: words(cKeywords + " self super nil Nil YES NO in out inout bycopy byref oneway"),
        types: words(cTypes + " id SEL IMP BOOL Class instancetype NSString NSInteger NSUInteger CGFloat"),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27],
        capitalizedTypes: true,
        atAttributes: true,
        hashDirectives: true
    )

    private static let java = LanguageSpec(
        keywords: words("""
        abstract assert break case catch class const continue default do else enum extends final finally for \
        goto if implements import instanceof interface native new package permits private protected public \
        record return sealed static strictfp super switch synchronized this throw throws transient try var \
        volatile while yield true false null non-sealed
        """),
        types: words("boolean byte char double float int long short void String Object"),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27],
        tripleQuotes: true,
        capitalizedTypes: true,
        atAttributes: true
    )

    private static let kotlin = LanguageSpec(
        keywords: words("""
        abstract actual annotation as break by catch class companion const constructor continue crossinline \
        data delegate do dynamic else enum expect external false final finally for fun get if import in \
        infix init inline inner interface internal is lateinit noinline null object open operator out \
        override package private protected public reified return sealed set super suspend tailrec this throw \
        true try typealias typeof val value var vararg when where while
        """),
        types: words("Int Long Double Float Boolean Byte Short Char String Unit Any Nothing"),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27],
        tripleQuotes: true,
        capitalizedTypes: true,
        atAttributes: true
    )

    private static let csharp = LanguageSpec(
        keywords: words("""
        abstract as async await base break case catch checked class const continue default delegate do else \
        enum event explicit extern false finally fixed for foreach get goto if implicit in init interface \
        internal is lock namespace new null operator out override params partial private protected public \
        readonly record ref return sealed set sizeof stackalloc static struct switch this throw true try \
        typeof unchecked unsafe using var virtual volatile where while yield
        """),
        types: words("""
        bool byte char decimal double float int long nint nuint object sbyte short string uint ulong ushort \
        void dynamic
        """),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27],
        tripleQuotes: true,
        capitalizedTypes: true,
        hashDirectives: true
    )
}
