import Testing
import HermesMarkdown

@Suite("CodeTokenizer – config, shell and build files")
struct CodeTokenizerConfigTests {
    @Test("toml: tables, keys, strings, numbers, datetimes, booleans, inline tables")
    func toml() {
        let t = codeTokens(##"""
        # comment
        title = "TOML"
        [owner]
        name = 'Tom'
        dob = 1979-05-27T07:32:00-08:00
        [[products]]
        a.b."c d" = 1_000
        flag = true
        arr = [1, 2.5, -3, 0xFF,
          "x"]
        inline = { a = 1, b = "two" }
        ml = """
        text # not comment
        """
        lit = '''
        raw
        '''
        d = 1979-05-27 07:32:00
        f = inf
        """##, "toml")
        #expect(codeTexts(.comment, in: t) == ["# comment"])
        #expect(codeTexts(.keyword, in: t) == ["[owner]", "[[products]]", "true"])
        #expect(codeTexts(.type, in: t) == [
            "title", "name", "dob", "a.b.\"c d\"", "flag", "arr", "inline", "a", "b", "ml", "lit", "d", "f",
        ])
        #expect(codeTexts(.string, in: t) == [
            "\"TOML\"", "'Tom'", "\"x\"", "\"two\"", "\"\"\"\ntext # not comment\n\"\"\"", "'''\nraw\n'''",
        ])
        #expect(codeTexts(.number, in: t) == [
            "1979-05-27T07:32:00-08:00", "1_000", "1", "2.5", "-3", "0xFF", "1", "1979-05-27 07:32:00", "inf",
        ])
    }

    @Test("ini: sections, keys, comments, values")
    func ini() {
        let t = codeTokens("""
        ; comment
        # comment
        [section]
        key = value
        other=123
        flag = true
        path = "C:\\x" ; trailing
        Name[en]=Foo
        color = #fff
        url: http://x
        """, "ini")
        #expect(codeTexts(.comment, in: t) == ["; comment", "# comment", "; trailing"])
        #expect(codeTexts(.keyword, in: t) == ["[section]", "true"])
        #expect(codeTexts(.type, in: t) == ["key", "other", "flag", "path", "Name[en]", "color", "url"])
        #expect(codeTexts(.string, in: t) == ["\"C:\\x\""])
        #expect(codeTexts(.number, in: t) == ["123"])
    }

    @Test("ini: properties, desktop, editorconfig aliases highlight keys")
    func iniAliases() {
        for language in ["properties", "desktop", "editorconfig", "conf", "cfg"] {
            let t = codeTokens("[Desktop Entry]\nName=Hermes # c\nroot = true", language)
            #expect(codeTexts(.type, in: t) == ["Name", "root"], "\(language)")
            #expect(codeTexts(.keyword, in: t) == ["[Desktop Entry]", "true"], "\(language)")
            #expect(codeTexts(.comment, in: t) == ["# c"], "\(language)")
        }
    }

    @Test("fish: keywords, variables, strings, comments")
    func fish() {
        let t = codeTokens(#"""
        # comment
        function greet --argument name
            set -l greeting "Hello, $name"
            echo $greeting 'single \' $x'
            if test -n "$name"; and string match -q 'a*' $name
                abbr -a gco git checkout
            end
        end
        """#, "fish")
        #expect(codeTexts(.comment, in: t) == ["# comment"])
        for word in ["function", "set", "echo", "if", "test", "and", "string", "abbr", "end"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        #expect(codeTexts(.type, in: t).contains("$greeting"))
        #expect(codeTexts(.type, in: t).contains("$name"))
        #expect(codeTexts(.string, in: t).contains(#"'single \' $x'"#))
        #expect(codeTexts(.string, in: t).contains(#""Hello, $name""#))
    }

    @Test("powershell: comments, variables, cmdlets, parameters, here-strings, types")
    func powershell() {
        let t = codeTokens(##"""
        # comment
        <# block
        comment #>
        function Get-Thing {
            param([string]$Name, [int]$Count = 5)
            $x = $env:PATH
            Get-ChildItem -Path "C:\temp" -Recurse | Where-Object { $_.Length -gt 10 } | ForEach-Object { $_.Name }
            Write-Host "Value: $($x.Length) `"quoted`""
            $true; $null
            $a[0]; [System.IO.File]::ReadAllText('it''s')
            @"
        here $string
        "@
        }
        """##, "ps1")
        #expect(codeTexts(.comment, in: t) == ["# comment", "<# block\ncomment #>"])
        for word in ["function", "param", "-Path", "-Recurse", "-gt", "$true", "$null"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        for name in ["Get-Thing", "Get-ChildItem", "Where-Object", "ForEach-Object", "Write-Host", "$x", "$env:PATH",
                     "$_", "[string]", "[int]", "[System.IO.File]", "$Name"] {
            #expect(codeTexts(.type, in: t).contains(name), "\(name)")
        }
        #expect(codeTexts(.string, in: t) == [
            "\"C:\\temp\"", "\"Value: $($x.Length) `\"quoted`\"\"", "'it''s'", "@\"\nhere $string\n\"@",
        ])
        // `$a[0]` is an index, not a type literal.
        #expect(!codeTexts(.type, in: t).contains("[0]"))
        #expect(codeTexts(.number, in: t) == ["5", "10", "0"])
    }

    @Test("dockerfile: instructions, comments, variables, ARG/ENV keys, AS")
    func dockerfile() {
        let t = codeTokens(#"""
        # syntax=docker/dockerfile:1
        FROM golang:1.22 AS build
        ARG VERSION=1.0
        ENV A=b C="d e"
        WORKDIR /src
        COPY . .
        RUN go build -o /out/app \
            -ldflags "-X main.v=$VERSION" ./... # tail
        # comment inside the continuation
        EXPOSE 8080
        CMD ["/out/app", "--port", "${PORT}"]
        onbuild run echo $HOME ${HOME}
        """#, "docker")
        #expect(codeTexts(.comment, in: t) == [
            "# syntax=docker/dockerfile:1", "# tail", "# comment inside the continuation",
        ])
        #expect(codeTexts(.keyword, in: t) == [
            "FROM", "AS", "ARG", "ENV", "WORKDIR", "COPY", "RUN", "EXPOSE", "CMD", "onbuild", "run",
        ])
        #expect(codeTexts(.type, in: t) == ["build", "VERSION", "A", "C", "$HOME", "${HOME}"])
        #expect(codeTexts(.string, in: t).contains("\"-X main.v=$VERSION\""))
        #expect(codeTexts(.string, in: t).contains("\"d e\""))
        #expect(codeTexts(.number, in: t).contains("8080"))
    }

    @Test("dockerfile: instruction words on a continuation line are not keywords")
    func dockerfileContinuation() {
        let t = codeTokens("RUN apt-get update && \\\n    run something \\\n    from here\nUSER app", "containerfile")
        #expect(codeTexts(.keyword, in: t) == ["RUN", "USER"])
    }

    @Test("makefile: targets, assignments, directives, variables, recipes")
    func makefile() {
        let t = codeTokens(##"""
        CC := gcc
        CFLAGS ?= -O2 -Wall
        .PHONY: all clean
        all: app
        app: main.o util.o
        	$(CC) $(CFLAGS) -o $@ $^
        %.o: %.c
        	@echo "building $<" # comment
        	$(shell echo hi) $${HOME}
        include config.mk
        ifeq ($(OS),Linux)
          FOO = bar
        else ifdef BAR
        endif
        define HELP
        text
        endef
        # comment line
        """##, "make")
        #expect(codeTexts(.comment, in: t) == ["# comment", "# comment line"])
        #expect(codeTexts(.keyword, in: t) == [
            ".PHONY", "$(shell", "include", "ifeq", "else", "ifdef", "endif", "define", "endef",
        ])
        #expect(codeTexts(.type, in: t) == [
            "CC", "CFLAGS", "all", "app", "$(CC)", "$(CFLAGS)", "$@", "$^", "%.o", "$${HOME}", "$(OS)", "FOO", "BAR", "HELP",
        ])
        #expect(codeTexts(.string, in: t) == ["\"building $<\""])
    }

    @Test("makefile: a colon inside a recipe or assignment is not a target")
    func makefileColons() {
        let t = codeTokens("URL := http://x\nall:\n\techo a:b\ncc = $(shell echo x:y)", "mk")
        #expect(codeTexts(.type, in: t).first == "URL")
        #expect(codeTexts(.type, in: t).contains("all"))
        #expect(!codeTexts(.type, in: t).contains("echo a"))
        #expect(codeTexts(.type, in: t).contains("cc"))
    }
}
