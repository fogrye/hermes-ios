import Foundation

/// Specs for scripting and functional languages.
extension CodeLanguages {
    static let python = LanguageSpec(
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

    static let javascript = LanguageSpec(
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
        dollarIdentifiers: true,
        interpolation: LanguageSpec.Interpolation(marker: 0x24, open: 0x7B, close: 0x7D, quotes: [0x60])
    )

    static let ruby = LanguageSpec(
        family: .ruby,
        keywords: words("""
        alias and begin BEGIN break case class def do else elsif end END ensure false for if in module \
        next nil not or redo rescue retry return self super then true undef unless until when while yield \
        __FILE__ __method__ require require_relative include extend prepend attr_accessor attr_reader \
        attr_writer raise private protected public module_function lambda proc puts loop
        """),
        lineComments: [bytes("#")],
        quotes: [0x22, 0x27, 0x60],
        multilineQuotes: [0x22, 0x27, 0x60],
        capitalizedTypes: true,
        shellVariables: true,
        interpolation: LanguageSpec.Interpolation(marker: 0x23, open: 0x7B, close: 0x7D, quotes: [0x22, 0x60]),
        heredoc: .ruby
    )

    static let php = LanguageSpec(
        family: .php,
        keywords: words("""
        abstract and array as break callable case catch class clone const continue declare default do echo else \
        elseif empty enddeclare endfor endforeach endif endswitch endwhile enum extends final finally fn for \
        foreach function global goto if implements include include_once instanceof insteadof interface isset \
        list match namespace new or print private protected public readonly require require_once return static \
        switch throw trait try unset use var while xor yield true false null self parent
        """),
        types: words("int float string bool array object mixed void iterable callable never null"),
        caseInsensitive: true,
        lineComments: [bytes("#"), bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27, 0x60],
        multilineQuotes: [0x22, 0x27, 0x60],
        capitalizedTypes: true,
        shellVariables: true,
        heredoc: .php
    )

    static let lua = LanguageSpec(
        family: .lua,
        keywords: words("""
        and break do else elseif end false for function goto if in local nil not or repeat return then true \
        until while
        """),
        quotes: [0x22, 0x27]
    )

    static let rLanguage = LanguageSpec(
        family: .rLang,
        keywords: words("""
        if else repeat while function for next break in return TRUE FALSE NULL NA NA_integer_ NA_real_ \
        NA_character_ NA_complex_ Inf NaN library require source
        """),
        lineComments: [bytes("#")],
        quotes: [0x22, 0x27],
        multilineQuotes: [0x22, 0x27],
        identDots: true
    )

    static let elixir = LanguageSpec(
        family: .elixir,
        keywords: words("""
        def defp defmodule defmacro defmacrop defstruct defprotocol defimpl defdelegate defguard defexception \
        defoverridable do end fn if else unless case cond when with for try catch rescue after raise throw \
        receive import require alias use quote unquote nil true false and or not in
        """),
        types: words("IO URI UUID"),
        lineComments: [bytes("#")],
        quotes: [0x22, 0x27],
        multilineQuotes: [0x22, 0x27],
        tripleQuotes: true,
        capitalizedTypes: true,
        atAttributes: true,
        interpolation: LanguageSpec.Interpolation(marker: 0x23, open: 0x7B, close: 0x7D, quotes: [0x22, 0x27])
    )

    static let haskell = LanguageSpec(
        family: .haskell,
        keywords: words("""
        case class data default deriving do else foreign if import in infix infixl infixr instance let module \
        newtype of then type where forall qualified as hiding family mdo rec proc
        """),
        types: words("Int Integer Double Float Bool Char String Maybe Either IO Word Ordering"),
        blockComment: (bytes("{-"), bytes("-}")),
        nestedBlockComments: true,
        quotes: [0x22],
        capitalizedTypes: true,
        charLiterals: true,
        identPrime: true
    )

    static let nix = LanguageSpec(
        family: .nix,
        keywords: words("""
        let in if then else with rec inherit assert or import true false null
        """),
        lineComments: [bytes("#")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22],
        multilineQuotes: [0x22],
        interpolation: LanguageSpec.Interpolation(marker: 0x24, open: 0x7B, close: 0x7D, quotes: [0x22]),
        identDash: true,
        identPrime: true
    )

    static let graphql = LanguageSpec(
        keywords: words("""
        query mutation subscription fragment on type interface union enum input scalar schema extend directive \
        implements repeatable true false null
        """),
        types: words("Int Float String Boolean ID"),
        lineComments: [bytes("#")],
        quotes: [0x22],
        tripleQuotes: true,
        capitalizedTypes: true,
        atAttributes: true,
        shellVariables: true
    )
}
