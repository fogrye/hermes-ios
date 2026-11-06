import Foundation
import Testing
@testable import HermesCore

@Suite("Memory models")
struct MemoryModelsTests {
    @Test("the learning graph yields both files' entries in order, with the node ids the server mints")
    func graphEntries() throws {
        let graph = try Fixture.decode(MemoryGraph.self, from: "memory-graph")
        #expect(graph.entries.map(\.file) == [.memory, .memory, .memory, .memory, .user, .user])
        #expect(graph.entries[0].id == "memory:memory:0:0ceb977d5260")
        #expect(graph.entries[0].fingerprint == "0ceb977d5260")
        #expect(graph.entries[0].text == "The user's home server is called \"atlas\" and runs Debian 12.")
        #expect(graph.entries[4].id == "memory:profile:4:da0fccd79441")
        #expect(graph.entries[4].text == "Name: Yurii. Timezone: Europe/Prague.")
    }

    @Test("a multi-line entry keeps its lines; the title is the first one and the detail the rest")
    func multilineEntry() throws {
        let entry = try #require(Fixture.decode(MemoryGraph.self, from: "memory-graph").entries.first { $0.title == "Deploy checklist:" })
        #expect(entry.text == "Deploy checklist:\n1. Run scripts/test.sh packages\n2. Run scripts/lint.sh\n3. Tag the release")
        #expect(entry.detail == "1. Run scripts/test.sh packages 2. Run scripts/lint.sh 3. Tag the release")
        #expect(!entry.isTruncated)
    }

    @Test("skill nodes and their edges are ignored; cards pair with nodes by the digest in the id, not by position")
    func graphWithSkills() throws {
        let json = """
        {"nodes":[
          {"id":"apple-notes","label":"apple-notes","kind":"skill"},
          {"id":"memory:memory:1:bbbbbbbbbbbb","label":"B","kind":"memory","memorySource":"memory"},
          {"id":"memory:profile:2:cccccccccccc","label":"C","kind":"memory","memorySource":"profile"}],
         "edges":[{"source":"memory:memory:1:bbbbbbbbbbbb","target":"apple-notes"}],
         "memory":[
          {"source":"profile","title":"C","body":"C body","fingerprint":"cccccccccccc"},
          {"source":"memory","title":"B","body":"B body","fingerprint":"bbbbbbbbbbbb"}]}
        """
        let graph = try JSONDecoder().decode(MemoryGraph.self, from: Data(json.utf8))
        #expect(graph.entries.map(\.text) == ["B body", "C body"])
        #expect(graph.entries.map(\.file) == [.memory, .user])
    }

    @Test("an id without a digest (older server) pairs with the card at the same position")
    func legacyIDs() throws {
        let json = """
        {"nodes":[{"id":"memory:memory:0","kind":"memory"}],
         "memory":[{"source":"memory","title":"Only","body":"Only entry"}]}
        """
        let graph = try JSONDecoder().decode(MemoryGraph.self, from: Data(json.utf8))
        #expect(graph.entries.map(\.text) == ["Only entry"])
        #expect(graph.entries[0].fingerprint.isEmpty)
    }

    @Test("a graph without memory decodes to no entries")
    func emptyGraph() throws {
        let graph = try JSONDecoder().decode(MemoryGraph.self, from: Data(#"{"nodes":[],"edges":[],"clusters":[]}"#.utf8))
        #expect(graph.entries.isEmpty)
    }

    @Test("an entry the graph cut at its body limit is flagged for a full read")
    func truncation() {
        let long = MemoryEntry(id: "x", file: .memory, fingerprint: "f", text: String(repeating: "a", count: MemoryEntry.graphBodyLimit))
        #expect(long.isTruncated)
        #expect(!MemoryEntry(id: "y", file: .memory, fingerprint: "f", text: "short").isTruncated)
    }

    @Test("the title skips Markdown heading marks and blank lines")
    func titles() {
        #expect(MemoryEntry(id: "a", file: .memory, fingerprint: "", text: "## Setup\nbody").title == "Setup")
        #expect(MemoryEntry(id: "b", file: .memory, fingerprint: "", text: "\n\nsecond").title == "second")
        #expect(MemoryEntry(id: "c", file: .memory, fingerprint: "", text: "one line").detail == nil)
    }

    @Test("usage counts the entries the way the store does: joined by its delimiter")
    func usage() {
        #expect(MemoryText.characterCount(of: []) == 0)
        #expect(MemoryText.characterCount(of: ["ab"]) == 2)
        #expect(MemoryText.characterCount(of: ["ab", "cd"]) == 2 + MemoryText.delimiter.count + 2)
        let usage = MemoryUsage(texts: ["ab", "cd"], limit: 10)
        #expect(usage.used == 7)
        #expect(usage.fraction == 0.7)
        #expect(!usage.isFull)
        #expect(MemoryUsage(used: 9, limit: 10).isNearlyFull)
        #expect(MemoryUsage(used: 10, limit: 10).isFull)
        #expect(MemoryUsage(used: 5, limit: 0).fraction == 0)
    }

    @Test("a line of only § would split the entry; a § inside a line would not")
    func delimiterLines() {
        #expect(MemoryText.containsDelimiterLine("one\n§\ntwo"))
        #expect(MemoryText.containsDelimiterLine("one\n  § \ntwo"))
        #expect(!MemoryText.containsDelimiterLine("section § 4 applies"))
        #expect(MemoryText.normalized("  hi \n") == "hi")
    }

    @Test("settings come from the config's memory section, with the store's defaults for what it omits")
    func settings() throws {
        let settings = try Fixture.decode(MemorySettings.self, from: "config-memory")
        #expect(settings.memoryEnabled)
        #expect(settings.userProfileEnabled)
        #expect(!settings.writeApproval)
        #expect(settings.memoryCharacterLimit == 2200)
        #expect(settings.userCharacterLimit == 1375)
        #expect(settings.provider.isEmpty)
        #expect(settings.limit(of: .user) == 1375)

        let bare = try JSONDecoder().decode(MemorySettings.self, from: Data("{}".utf8))
        #expect(bare == MemorySettings())
        let changed = try JSONDecoder().decode(
            MemorySettings.self,
            from: Data(#"{"memory":{"memory_enabled":false,"write_approval":true,"memory_char_limit":4000,"provider":"honcho"}}"#.utf8)
        )
        #expect(!changed.isEnabled(.memory))
        #expect(changed.isEnabled(.user))
        #expect(changed.writeApproval)
        #expect(changed.limit(of: .memory) == 4000)
        #expect(changed.provider == "honcho")
    }

    @Test("switching a file off sends a partial config the server deep-merges")
    func configBody() throws {
        let body = MemorySettings.configBody(file: .user, enabled: false)
        #expect(body == ["config": .object(["memory": .object(["user_profile_enabled": .bool(false)])])])
        #expect(MemorySettings.configBody(file: .memory, enabled: true)["config"]?["memory"]?["memory_enabled"]?.boolValue == true)
    }

    @Test("memory status: the active provider, each provider's readiness and what it needs, and the file sizes")
    func status() throws {
        let status = try Fixture.decode(MemoryStatus.self, from: "memory-status")
        #expect(status.active.isEmpty)
        #expect(status.activeProvider == nil)
        #expect(status.fileSizes == [.memory: 306, .user: 99])
        let byterover = try #require(status.providers.first { $0.name == "byterover" })
        #expect(byterover.readiness == .unavailable)
        #expect(byterover.externalDependencies == ["brv"])
        #expect(byterover.description.hasPrefix("ByteRover"))
        let retaindb = try #require(status.providers.first { $0.name == "retaindb" })
        #expect(retaindb.readiness == .needsConfig)
        #expect(retaindb.requiredEnvironment == ["RETAINDB_API_KEY"])
    }

    @Test("a status with no providers, no files and an unknown readiness still decodes")
    func lenientStatus() throws {
        let json = #"{"active":"x","providers":[{"name":"x","status":"weird"}]}"#
        let status = try JSONDecoder().decode(MemoryStatus.self, from: Data(json.utf8))
        #expect(status.activeProvider?.readiness == .unknown)
        #expect(status.fileSizes == [.memory: 0, .user: 0])
    }

    @Test("a provider's form: kinds, secrets that are set but never sent back, and conditional fields")
    func providerConfig() throws {
        let config = try Fixture.decode(MemoryProviderConfig.self, from: "memory-provider-config")
        #expect(config.name == "retaindb")
        #expect(config.fields.map(\.kind) == [.secret, .text, .text])
        let key = config.fields[0]
        #expect(key.isRequired)
        #expect(!key.isSet)
        #expect(key.value.isEmpty)
        #expect(config.fields[1].value == "https://api.retaindb.com")
    }

    @Test("field values arrive as booleans, numbers or strings and are edited as text")
    func fieldValues() throws {
        let json = """
        {"name":"p","label":"P","fields":[
          {"key":"mode","label":"Mode","kind":"select","value":"cloud",
           "options":[{"value":"cloud","label":"Cloud"},{"value":"local","label":"Local"}]},
          {"key":"url","label":"URL","kind":"text","value":"http://x","when":{"mode":"local"}},
          {"key":"on","label":"On","kind":"boolean","value":true},
          {"key":"n","label":"N","kind":"integer","value":5,"minimum":1,"maximum":9},
          {"key":"r","label":"R","kind":"number","value":0.5}]}
        """
        let config = try JSONDecoder().decode(MemoryProviderConfig.self, from: Data(json.utf8))
        #expect(config.fields.map(\.value) == ["cloud", "http://x", "true", "5", "0.5"])
        #expect(config.fields[3].minimum == 1)
        #expect(config.fields[3].maximum == 9)
        #expect(config.fields[0].options.map(\.label) == ["Cloud", "Local"])
        #expect(config.fields[1].condition == ["mode": "local"])

        // The form shows the URL only while Mode reads "local" (what the form holds wins over the stored value).
        #expect(config.visibleFields(values: [:]).map(\.key) == ["mode", "on", "n", "r"])
        #expect(config.visibleFields(values: ["mode": "local"]).map(\.key) == ["mode", "url", "on", "n", "r"])
    }
}
