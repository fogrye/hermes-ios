import HermesCore
import Observation
import UIKit

/// Why a picture could not be shown.
enum PictureLoadError: Error, Equatable {
    /// The bytes arrived but are not an image the system can decode.
    case undecodable
}

/// The state of one picture's load, for every place that draws a picture the host has: a thumbnail in the transcript and the
/// artifact page. A picture is never a bare grey box: while it loads there is a spinner, and when it cannot be had there
/// is the reason and a Retry. The view owns one of these (`@State`), runs `run()` from `.task(id: attempt)` and bumps
/// `attempt` for a retry, so leaving the screen cancels the load and a retry starts a new one.
@MainActor
@Observable
final class PictureLoad {
    enum Phase: Equatable {
        case loading
        case loaded(UIImage)
        /// The reason, in words for the person.
        case failed(String)

        var image: UIImage? {
            if case let .loaded(image) = self { image } else { nil }
        }

        var isFailed: Bool {
            if case .failed = self { true } else { false }
        }
    }

    private(set) var phase: Phase
    @ObservationIgnored private let fetch: @MainActor () async throws -> UIImage

    /// `cached`: a picture already decoded (drawn in the very first frame, nothing is fetched).
    init(cached: UIImage? = nil, fetch: @escaping @MainActor () async throws -> UIImage) {
        phase = cached.map(Phase.loaded) ?? .loading
        self.fetch = fetch
    }

    /// The file behind the picture changed: the next `run()` loads it again.
    func invalidate() {
        phase = .loading
    }

    /// Loads the picture unless it is there already. A cancelled load (the view went away) leaves the state alone: the
    /// next appearance loads again.
    func run() async {
        if case .loaded = phase { return }
        phase = .loading
        do {
            let image = try await fetch()
            guard !Task.isCancelled else { return }
            phase = .loaded(image)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(Self.describe(error))
        }
    }

    /// The words under a failed picture.
    nonisolated static func describe(_ error: any Error) -> String {
        if error as? PictureLoadError == .undecodable { return "This picture can't be shown." }
        if case DashboardError.notFound = error { return "The picture is no longer on the host." }
        if case let DashboardError.http(status, _) = error, status == 404 { return "The picture is no longer on the host." }
        if let files = error as? FilesError {
            switch files {
            case .notFound: return "The picture is no longer on the host."
            case .denied, .outsideRoot: return "The host doesn't share this picture."
            default: break
            }
        }
        return ErrorText.describe(error, subject: "picture")
    }
}
