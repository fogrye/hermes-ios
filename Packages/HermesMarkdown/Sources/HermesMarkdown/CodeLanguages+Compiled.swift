import Foundation

/// Specs for the compiled / C-like languages.
extension CodeLanguages {
    static let swift = LanguageSpec(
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
        nestedBlockComments: true,
        quotes: [0x22],
        tripleQuotes: true,
        capitalizedTypes: true,
        atAttributes: true,
        hashDirectives: true,
        interpolation: LanguageSpec.Interpolation(marker: 0x5C, open: 0x28, close: 0x29, quotes: [0x22])
    )

    static let go = LanguageSpec(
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

    static let rust = LanguageSpec(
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
        nestedBlockComments: true,
        quotes: [0x22],
        stringPrefixes: words("b"),
        capitalizedTypes: true,
        charLiterals: true,
        lifetimeKind: .type
    )

    private static let cKeywords = """
        auto break case const continue default do else enum extern for goto if inline register restrict \
        return sizeof static struct switch typedef union volatile while true false NULL
        """
    private static let cTypes = """
        int char long float double short signed unsigned void bool _Bool size_t ssize_t ptrdiff_t FILE \
        uint8_t uint16_t uint32_t uint64_t int8_t int16_t int32_t int64_t intptr_t uintptr_t
        """

    static let c = LanguageSpec(
        keywords: words(cKeywords),
        types: words(cTypes),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27],
        hashDirectives: true
    )

    static let cpp = LanguageSpec(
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

    static let objc = LanguageSpec(
        keywords: words(cKeywords + " self super nil Nil YES NO in out inout bycopy byref oneway"),
        types: words(cTypes + " id SEL IMP BOOL Class instancetype NSString NSInteger NSUInteger CGFloat"),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27],
        capitalizedTypes: true,
        atAttributes: true,
        hashDirectives: true
    )

    static let java = LanguageSpec(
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

    static let kotlin = LanguageSpec(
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
        nestedBlockComments: true,
        quotes: [0x22, 0x27],
        tripleQuotes: true,
        capitalizedTypes: true,
        atAttributes: true,
        interpolation: LanguageSpec.Interpolation(marker: 0x24, open: 0x7B, close: 0x7D, quotes: [0x22])
    )

    static let csharp = LanguageSpec(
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

    static let dart = LanguageSpec(
        keywords: words("""
        abstract as assert async await base break case catch class const continue covariant default deferred \
        do dynamic else enum export extends extension external factory false final finally for get hide if \
        implements import in interface is late library mixin new null on operator part required rethrow \
        return sealed set show static super switch sync this throw true try typedef var void when while with \
        yield
        """),
        types: words("int double num bool String List Map Set Future Stream Iterable Object Null Never Function Type"),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        nestedBlockComments: true,
        quotes: [0x22, 0x27],
        tripleQuotes: true,
        stringPrefixes: words("r"),
        capitalizedTypes: true,
        atAttributes: true,
        interpolation: LanguageSpec.Interpolation(marker: 0x24, open: 0x7B, close: 0x7D, quotes: [0x22, 0x27])
    )

    static let scala = LanguageSpec(
        keywords: words("""
        abstract case catch class def do else enum export extends extension false final finally for forSome \
        given if implicit import inline lazy match new null object opaque override package private protected \
        return sealed super then this throw trait transparent true try type using val var while with yield end
        """),
        types: words("""
        Int Long Double Float Boolean Byte Short Char String Unit Any AnyRef AnyVal Nothing Null Option Some \
        None List Seq Map Set Vector Either Left Right Future Array
        """),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        nestedBlockComments: true,
        quotes: [0x22],
        tripleQuotes: true,
        stringPrefixes: words("s f raw"),
        capitalizedTypes: true,
        atAttributes: true,
        interpolation: LanguageSpec.Interpolation(marker: 0x24, open: 0x7B, close: 0x7D, quotes: [0x22]),
        charLiterals: true,
        lifetimeKind: .string
    )

    static let zig = LanguageSpec(
        family: .zig,
        keywords: words("""
        addrspace align allowzero and anyframe anytype asm async await break callconv catch comptime const \
        continue defer else enum errdefer error export extern fn for if inline linksection noalias noinline \
        nosuspend opaque or orelse packed pub resume return struct suspend switch test threadlocal try union \
        unreachable usingnamespace var volatile while true false null undefined
        """),
        types: words("""
        i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f16 f32 f64 f80 f128 bool void type noreturn \
        anyerror anyopaque c_char c_short c_int c_long c_longlong c_uint c_ulong comptime_int comptime_float
        """),
        lineComments: [bytes("//")],
        quotes: [0x22],
        capitalizedTypes: true,
        atAttributes: true,
        charLiterals: true
    )

    static let protobuf = LanguageSpec(
        keywords: words("""
        syntax edition package import option message enum service rpc returns stream oneof map extend \
        extensions reserved to max repeated optional required public weak group true false
        """),
        types: words("""
        double float int32 int64 uint32 uint64 sint32 sint64 fixed32 fixed64 sfixed32 sfixed64 bool string bytes
        """),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27],
        capitalizedTypes: true
    )
}
