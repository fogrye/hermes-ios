import Foundation

/// Specs for data, configuration, markup, shell and build-file languages.
extension CodeLanguages {
    static let json = LanguageSpec(
        family: .json,
        keywords: words("true false null"),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22]
    )

    static let yaml = LanguageSpec(
        family: .yaml,
        keywords: words("true false null yes no on off True False Null Yes No On Off TRUE FALSE NULL ~"),
        lineComments: [bytes("#")],
        quotes: [0x22, 0x27],
        wordBoundaryComments: true,
        doubledQuotes: true
    )

    static let toml = LanguageSpec(
        family: .toml,
        keywords: words("true false"),
        lineComments: [bytes("#")],
        quotes: [0x22, 0x27],
        tripleQuotes: true
    )

    static let ini = LanguageSpec(
        family: .ini,
        keywords: words("true false yes no on off null none"),
        caseInsensitive: true,
        lineComments: [bytes(";"), bytes("#")],
        quotes: [0x22, 0x27]
    )

    static let markup = LanguageSpec(family: .markup, quotes: [0x22, 0x27])

    static let markdown = LanguageSpec(family: .markdown)

    static let diff = LanguageSpec(family: .diff)

    static let sql = LanguageSpec(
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
        quotes: [0x27],
        doubledQuotes: true
    )

    static let bash = LanguageSpec(
        family: .bash,
        keywords: words("""
        if then else elif fi for while until do done case esac in function select time return exit break \
        continue local export readonly declare typeset unset set shift source alias unalias eval exec trap \
        cd echo printf read test true false sudo
        """),
        lineComments: [bytes("#")],
        quotes: [0x22, 0x27, 0x60],
        shellVariables: true,
        wordBoundaryComments: true,
        heredoc: .shell
    )

    static let fish = LanguageSpec(
        family: .bash,
        keywords: words("""
        function end set abbr alias and begin break builtin case command continue contains count echo else \
        emit eval exec exit for functions history if in math not or printf random read return set_color \
        source status string switch test time trap true false type ulimit wait while
        """),
        lineComments: [bytes("#")],
        quotes: [0x22, 0x27],
        shellVariables: true,
        wordBoundaryComments: true,
        singleQuoteEscapes: true
    )

    static let powershell = LanguageSpec(
        family: .powershell,
        keywords: words("""
        begin break catch class continue data do dynamicparam else elseif end enum exit filter finally for \
        foreach from function hidden if in inlinescript param parallel process return sequence static switch \
        throw trap try until using var while workflow
        """),
        caseInsensitive: true,
        lineComments: [bytes("#")],
        blockComment: (bytes("<#"), bytes("#>")),
        quotes: [0x22, 0x27],
        multilineQuotes: [0x22, 0x27],
        shellVariables: true,
        scopedVariables: true,
        wordBoundaryComments: true,
        doubledQuotes: true,
        interpolation: LanguageSpec.Interpolation(marker: 0x24, open: 0x28, close: 0x29, quotes: [0x22])
    )

    /// Instructions are `keywords` (matched case-insensitively at the start of a line).
    static let dockerfile = LanguageSpec(
        family: .dockerfile,
        keywords: words("""
        from run cmd label maintainer expose env add copy entrypoint volume user workdir arg onbuild stopsignal \
        healthcheck shell
        """),
        caseInsensitive: true,
        lineComments: [bytes("#")],
        quotes: [0x22, 0x27]
    )

    /// `keywords` are directives; `types` are built-in make functions (`$(shell …)`).
    static let makefile = LanguageSpec(
        family: .makefile,
        keywords: words("""
        include -include sinclude ifeq ifneq ifdef ifndef else endif define endef undefine export unexport \
        override private vpath load
        """),
        types: words("""
        subst patsubst strip findstring filter filter-out sort word wordlist words firstword lastword dir \
        notdir suffix basename addsuffix addprefix join wildcard realpath abspath if or and foreach file call \
        value eval origin flavor shell error warning info let guile
        """),
        lineComments: [bytes("#")],
        quotes: [0x22, 0x27]
    )

    private static let cssKeywords = "and or not only"

    static let css = LanguageSpec(
        family: .css,
        keywords: words(cssKeywords),
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27]
    )

    private static let sassKeywords = cssKeywords + " true false null from through to if else in"

    static let scss = LanguageSpec(
        family: .css,
        keywords: words(sassKeywords),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27],
        cssDialect: .scss
    )

    static let sass = LanguageSpec(
        family: .css,
        keywords: words(sassKeywords),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27],
        cssDialect: .sass
    )

    static let less = LanguageSpec(
        family: .css,
        keywords: words(cssKeywords + " true when"),
        lineComments: [bytes("//")],
        blockComment: (bytes("/*"), bytes("*/")),
        quotes: [0x22, 0x27],
        cssDialect: .less
    )
}
