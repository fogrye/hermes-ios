import Foundation
import HermesCore

// Screenshot fixtures (`-WatchDemo <board>`): fixed data, no network, no WatchConnectivity, timers that do not move.
extension WatchAppModel {
    private static let dockerQuestion = "How much space do the old docker images take on the NAS right now?"
    private static let dockerAnswer =
        "Unused images take 38 GB. Pruning anything older than 30 days frees about 31 GB. Want me to do it?"
    private static let dockerCommand = #"docker image prune -a --filter "until=720h""#
    private static let dockerReason = "Flagged as destructive: removes images, can't be undone."

    /// The model a launch with `-WatchDemo <screen>` shows: the agents Hermes, Ops, Researcher and Writer, Ops for new chats,
    /// the docker-prune conversation of the boards.
    public static func demo(_ screen: DemoScreen) -> WatchAppModel { // swiftlint:disable:this function_body_length - a fixture per board
        let model = WatchAppModel()
        let now = Date()
        model.demoScreen = screen
        model.demoClock = now

        let hermes = WatchAgent(
            profile: "default", title: "Hermes", model: "sonnet-4.5",
            look: AgentLook(seed: "default", name: "Hermes", isHermes: true)
        )
        let ops = WatchAgent(
            profile: "ops", title: "Ops", model: "sonnet-4.5",
            look: AgentLook(seed: "ops", name: "Ops", shapeWire: "circle", colorHex: "#0EA5A4")
        )
        let researcher = WatchAgent(
            profile: "researcher", title: "Researcher", model: "opus-4.5",
            look: AgentLook(seed: "researcher", name: "Researcher", shapeWire: "squircle", colorHex: "#7C5CFA")
        )
        let writer = WatchAgent(
            profile: "writer", title: "Writer", model: "haiku-4.5",
            look: AgentLook(seed: "writer", name: "Writer", shapeWire: "hexagon", colorHex: "#E0457B")
        )

        model.agents = [hermes, ops, researcher, writer]
        model.models = ["sonnet-4.5", "opus-4.5", "haiku-4.5", "gpt-5"]
        model.voices = [
            WatchVoiceChoice(identifier: nil, name: "System voice"),
            WatchVoiceChoice(identifier: "com.apple.voice.compact.en-US.Samantha", name: "Samantha"),
            WatchVoiceChoice(identifier: "com.apple.voice.compact.en-GB.Daniel", name: "Daniel"),
            WatchVoiceChoice(identifier: "com.apple.voice.compact.en-AU.Karen", name: "Karen"),
        ]
        model.settings = WatchSettings(newChatProfile: "ops", newChatModel: "sonnet-4.5")
        model.recentChats = [
            WatchChat(
                key: SessionKey(id: "demo-docker", profile: "ops"), title: "Prune old docker images", agent: ops,
                lastActive: now.addingTimeInterval(-300), waitingForYou: true
            ),
            WatchChat(
                key: SessionKey(id: "demo-nous", profile: "researcher"), title: "Nous release notes", agent: researcher,
                lastActive: now.addingTimeInterval(-3600), waitingForYou: false
            ),
        ]
        model.connection = screen == .signIn ? .lookingForPhone : .signedIn
        if screen == .signIn {
            model.agents = []
            model.recentChats = []
        }

        func voice(
            _ phase: WatchVoicePhase,
            seconds: TimeInterval,
            caption: String,
            tone: WatchVoiceState.CaptionTone = .primary,
            canSendNow: Bool = false,
            approval: WatchApproval? = nil
        ) -> WatchVoiceState {
            WatchVoiceState(
                agent: ops, key: SessionKey(id: "demo-docker", profile: "ops"), startedAt: now.addingTimeInterval(-seconds),
                phase: phase, caption: caption, captionTone: tone, canSendNow: canSendNow, approval: approval
            )
        }
        let approval = WatchApproval(
            id: "demo-approval", agent: ops, key: SessionKey(id: "demo-docker", profile: "ops"), tool: "terminal",
            command: dockerCommand, reason: dockerReason
        )

        switch screen {
        case .home, .agents, .signIn, .settings, .settingsMore:
            break
        case .listening:
            model.voice = voice(.listening, seconds: 12, caption: dockerQuestion, canSendNow: true)
            model.waveform = Self.bars([6, 10, 16, 22, 14, 8, 12, 20, 24, 18, 10, 6, 9, 15])
        case .thinking:
            model.voice = voice(.thinking(tool: "terminal"), seconds: 19, caption: dockerQuestion, tone: .secondary)
            model.waveform = Self.flatWaveform
        case .speaking:
            model.voice = voice(.speaking, seconds: 31, caption: dockerAnswer)
            model.waveform = Self.bars([8, 14, 20, 12, 18, 24, 16, 10, 14, 22, 18, 12, 8, 16])
            model.volume = 0.7
        case .muted:
            model.voice = voice(.muted, seconds: 44, caption: WatchVoiceText.muted, tone: .tertiary)
            model.waveform = Self.flatWaveform
        case .paused:
            model.voice = voice(.paused, seconds: 72, caption: WatchVoiceText.paused, tone: .secondary)
            model.waveform = Self.flatWaveform
        case .offline:
            model.voice = voice(.offline, seconds: 100, caption: WatchVoiceText.offline, tone: .secondary)
            model.waveform = Self.flatWaveform
        case .approval, .approvalMore, .approvalDetails:
            model.voice = voice(.listening, seconds: 23, caption: dockerQuestion, approval: approval)
            model.waveform = Self.bars([6, 10, 16, 22, 14, 8, 12, 20, 24, 18, 10, 6, 9, 15])
        }
        model.isInVoice = model.voice != nil
        return model
    }

    /// Bar heights in points of the boards' 26 pt waveform box, as 0…1.
    private static func bars(_ heights: [Double]) -> [Double] {
        heights.map { $0 / 26 }
    }
}
