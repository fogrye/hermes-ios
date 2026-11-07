import Testing
import HermesMarkdown

@Suite("CodeTokenizer – scripting languages")
struct CodeTokenizerScriptingTests {
    @Test("ruby: keywords, symbols, ivars, hash keys, interpolation, =begin, heredoc, %w")
    func ruby() {
        let t = codeTokens(##"""
        # comment
        class Foo < Bar
          attr_accessor :name
          def initialize(name, opts = {})
            @name = name
            @@count += 1
            puts "hi #{opts["x"]} there" if $DEBUG
            h = { key: 1, "s" => :sym }
            arr = %w[a b c]
            Foo::Bar.new
          end
        end
        =begin
        block comment
        =end
        text = <<~EOS
          heredoc #{x}
        EOS
        puts 1_000 + 0x1F
        """##, "ruby")
        for word in ["class", "def", "end", "attr_accessor", "puts", "if"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        #expect(codeTexts(.type, in: t).contains("Foo"))
        #expect(codeTexts(.type, in: t).contains("Bar"))
        #expect(codeTexts(.type, in: t).contains("@name"))
        #expect(codeTexts(.type, in: t).contains("@@count"))
        #expect(codeTexts(.type, in: t).contains("$DEBUG"))
        #expect(codeTexts(.comment, in: t) == ["# comment", "=begin\nblock comment\n=end"])
        let strings = codeTexts(.string, in: t)
        #expect(strings.contains(":name"))
        #expect(strings.contains(":sym"))
        #expect(strings.contains("key:"))
        #expect(strings.contains(#""s""#))
        #expect(strings.contains(##""hi #{opts["x"]} there""##))
        #expect(strings.contains("%w[a b c]"))
        #expect(strings.contains("<<~EOS"))
        #expect(strings.contains("  heredoc #{x}\nEOS"))
        #expect(codeTexts(.number, in: t) == ["1", "1", "1_000", "0x1F"])
    }

    @Test("ruby: ternary colon and scope operator are not symbols")
    func rubyTernary() {
        let t = codeTokens("x = cond ? a : b\nFoo::Bar", "rb")
        #expect(codeTexts(.string, in: t).isEmpty)
        #expect(codeTexts(.type, in: t) == ["Foo", "Bar"])
    }

    @Test("php: tags, variables, comments, attributes, heredoc")
    func php() {
        let t = codeTokens(#"""
        <?php
        // c1
        # c2
        /* c3 */
        namespace App;
        #[Attribute]
        class User extends Model {
            public function name(): string { return "a $b {$c}" . 'x'; }
        }
        $x = 5; echo $x;
        $h = <<<EOT
        heredoc $x
        EOT;
        ?>
        """#, "php")
        #expect(codeTexts(.keyword, in: t).contains("<?php"))
        #expect(codeTexts(.keyword, in: t).contains("?>"))
        #expect(codeTexts(.keyword, in: t).contains("#[Attribute"))
        for word in ["namespace", "class", "extends", "public", "function", "return", "echo"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        #expect(codeTexts(.comment, in: t) == ["// c1", "# c2", "/* c3 */"])
        #expect(codeTexts(.type, in: t).contains("$x"))
        #expect(codeTexts(.type, in: t).contains("User"))
        #expect(codeTexts(.type, in: t).contains("string"))
        #expect(codeTexts(.string, in: t).contains(#""a $b {$c}""#))
        #expect(codeTexts(.string, in: t).contains("'x'"))
        #expect(codeTexts(.string, in: t).contains("<<<EOT"))
        #expect(codeTexts(.string, in: t).contains("heredoc $x\nEOT"))
        #expect(codeTexts(.number, in: t) == ["5"])
    }

    @Test("php: keywords are case-insensitive")
    func phpCase() {
        let t = codeTokens("<?php IF ($a) { RETURN TRUE; }", "php")
        #expect(codeTexts(.keyword, in: t).contains("IF"))
        #expect(codeTexts(.keyword, in: t).contains("RETURN"))
        #expect(codeTexts(.keyword, in: t).contains("TRUE"))
    }

    @Test("lua: comments, long brackets, strings, keywords")
    func lua() {
        let t = codeTokens(#"""
        -- line comment
        --[[ block
        comment ]]
        --[==[ long
        ]==]
        local s = [[long
        string]]
        local t = [==[a]]b]==]
        local function f(a, b) return a .. "x" .. 'y' end
        if x ~= nil and 0xFF > 3.5e2 then print(1) end
        """#, "lua")
        #expect(codeTexts(.comment, in: t) == ["-- line comment", "--[[ block\ncomment ]]", "--[==[ long\n]==]"])
        #expect(codeTexts(.string, in: t) == ["[[long\nstring]]", "[==[a]]b]==]", "\"x\"", "'y'"])
        for word in ["local", "function", "return", "end", "if", "nil", "and", "then"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        #expect(codeTexts(.number, in: t) == ["0xFF", "3.5e2", "1"])
    }

    @Test("lua: an index expression is not a long bracket")
    func luaIndex() {
        let t = codeTokens("a[b[1]] = t[ [[x]] ]", "lua")
        #expect(codeTexts(.string, in: t) == ["[[x]]"])
    }

    @Test("r: comments, assignment arrows, operators, literals")
    func r() {
        let t = codeTokens(#"""
        # comment
        x <- c(1, 2L, 3.5)
        y = x %in% z %>% f()
        f <- function(a, b = TRUE) { if (is.na(a)) NULL else a -> w }
        s <- "str"; d.f <- data.frame(a = NA_integer_)
        """#, "r")
        #expect(codeTexts(.comment, in: t) == ["# comment"])
        #expect(codeTexts(.keyword, in: t).contains("<-"))
        #expect(codeTexts(.keyword, in: t).contains("->"))
        #expect(codeTexts(.keyword, in: t).contains("%in%"))
        #expect(codeTexts(.keyword, in: t).contains("%>%"))
        for word in ["function", "TRUE", "if", "NULL", "else", "NA_integer_"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        #expect(codeTexts(.string, in: t) == ["\"str\""])
        #expect(codeTexts(.number, in: t) == ["1", "2L", "3.5"])
    }

    @Test("elixir: atoms, sigils, heredocs, attributes, interpolation, keyword keys")
    func elixir() {
        let t = codeTokens(##"""
        # comment
        defmodule Foo.Bar do
          @moduledoc """
          Docs "here"
          """
          @attr 1
          def run(a, b \\ 1) when is_integer(a) do
            x = :ok
            y = :"quoted atom"
            z = ~r/ab+c/i
            w = ~w(a b c)a
            s = "hi #{inspect(a["k"])}"
            [do: 1, name: "n"]
            Enum.map(list, fn x -> x end)
            1_000 + 0x1F
            nil
          end
        end
        """##, "elixir")
        for word in ["defmodule", "def", "do", "end", "fn", "when", "nil", "@moduledoc", "@attr"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        #expect(codeTexts(.comment, in: t) == ["# comment"])
        #expect(codeTexts(.type, in: t).contains("Foo"))
        #expect(codeTexts(.type, in: t).contains("Enum"))
        let strings = codeTexts(.string, in: t)
        #expect(strings.contains(":ok"))
        #expect(strings.contains(#":"quoted atom""#))
        #expect(strings.contains("~r/ab+c/i"))
        #expect(strings.contains("~w(a b c)a"))
        #expect(strings.contains(##""hi #{inspect(a["k"])}""##))
        #expect(strings.contains("do:"))
        #expect(strings.contains("name:"))
        #expect(strings.contains("\"\"\"\n  Docs \"here\"\n  \"\"\""))
        #expect(codeTexts(.number, in: t) == ["1", "1", "1", "1_000", "0x1F"])
    }

    @Test("haskell: nested comments, pragma, operators with dashes, types, char literals")
    func haskell() {
        let t = codeTokens(#"""
        {-# LANGUAGE OverloadedStrings #-}
        -- line comment
        {- block {- nested -} still -}
        module Main where
        import qualified Data.Map as M
        data Foo = Foo { bar :: Int } deriving (Show)
        main :: IO ()
        main = do
          let x' = 1.5e-3 + 0xFF
          putStrLn "hi\nthere" >> print 'c'
          a --> b
        """#, "hs")
        #expect(codeTexts(.keyword, in: t).contains("{-# LANGUAGE OverloadedStrings #-}"))
        #expect(codeTexts(.comment, in: t) == ["-- line comment", "{- block {- nested -} still -}"])
        for word in ["module", "where", "import", "qualified", "as", "data", "deriving", "do", "let"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        for name in ["Main", "Data", "Map", "Foo", "Int", "Show", "IO"] {
            #expect(codeTexts(.type, in: t).contains(name), "\(name)")
        }
        #expect(codeTexts(.string, in: t) == [#""hi\nthere""#, "'c'"])
        #expect(codeTexts(.number, in: t) == ["1.5e-3", "0xFF"])
    }

    @Test("nix: indented strings, interpolation, comments, keywords")
    func nix() {
        let t = codeTokens(#"""
        # comment
        { pkgs ? import <nixpkgs> {}, ... }:
        let
          name = "hello-${pkgs.lib.version}";
          s = ''
            indented ${name} ''${literal} '''quote'''
          '';
          n = 42;
        in pkgs.stdenv.mkDerivation rec {
          inherit name;
          /* block */
          buildInputs = [ pkgs.foo-bar ];
          b = true;
        }
        """#, "nix")
        #expect(codeTexts(.comment, in: t) == ["# comment", "/* block */"])
        for word in ["let", "in", "rec", "inherit", "import", "true"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        let strings = codeTexts(.string, in: t)
        #expect(strings.count == 2)
        #expect(strings.first == "\"hello-${pkgs.lib.version}\"")
        #expect(strings.last == "''\n    indented ${name} ''${literal} '''quote'''\n  ''")
        #expect(codeTexts(.number, in: t) == ["42"])
    }

    @Test("graphql: comments, variables, directives, descriptions")
    func graphql() {
        let t = codeTokens(#"""
        # comment
        query GetUser($id: ID!, $n: Int = 5) @cached {
          user(id: $id) { ...F name }
        }
        """
        Description
        """
        type User implements Node { id: ID! "inline" name: String }
        """#, "gql")
        #expect(codeTexts(.comment, in: t) == ["# comment"])
        for word in ["query", "type", "implements", "@cached"] {
            #expect(codeTexts(.keyword, in: t).contains(word), "\(word)")
        }
        #expect(codeTexts(.type, in: t).contains("$id"))
        #expect(codeTexts(.type, in: t).contains("$n"))
        for name in ["GetUser", "ID", "Int", "User", "Node", "String"] {
            #expect(codeTexts(.type, in: t).contains(name), "\(name)")
        }
        #expect(codeTexts(.string, in: t) == ["\"\"\"\nDescription\n\"\"\"", "\"inline\""])
        #expect(codeTexts(.number, in: t) == ["5"])
    }

    @Test("string interpolation keeps nested quotes inside the string")
    func interpolation() {
        #expect(codeTexts(.string, in: codeTokens(#"let a = "x \(f("y")) z" + "w""#, "swift"))
            == [#""x \(f("y")) z""#, "\"w\""])
        #expect(codeTexts(.string, in: codeTokens(#"val s = "a ${m["k"]} $x""#, "kotlin"))
            == [#""a ${m["k"]} $x""#])
        #expect(codeTexts(.string, in: codeTokens("const t = `a ${ x ? `b` : \"c\" } d`;", "js"))
            == ["`a ${ x ? `b` : \"c\" } d`"])
    }

    @Test("nested block comments: swift, rust, kotlin, scala, dart")
    func nestedComments() {
        for language in ["swift", "rust", "kotlin", "scala", "dart"] {
            let t = codeTokens("/* a /* b */ c */ x", language)
            #expect(codeTexts(.comment, in: t) == ["/* a /* b */ c */"], "\(language)")
        }
        // Languages without nesting end at the first closer.
        #expect(codeTexts(.comment, in: codeTokens("/* a /* b */ c */", "c")) == ["/* a /* b */"])
    }

    @Test("bash here-documents")
    func bashHeredoc() {
        let t = codeTokens("cat <<EOF > out\nhello $x\nEOF\ncat <<-'END'\n\ttab\n\tEND\necho $((1<<2)) <<< \"here\"\n", "bash")
        #expect(codeTexts(.string, in: t) == ["<<EOF", "hello $x\nEOF", "<<-'END'", "\ttab\n\tEND", "\"here\""])
        #expect(codeTexts(.number, in: t) == ["1", "2"])
    }
}
