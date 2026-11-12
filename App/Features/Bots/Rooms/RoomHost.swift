import SwiftUI

/// Builds a pushed room's view model once per screen (the navigation destination closure runs many times per push, so
/// the model is made by the first `body` and kept by `holder`, as `ChatScreen` does).
struct RoomHost: View {
    let route: RoomRoute
    let environment: RoomsEnvironment
    let session: AppSession
    let onDisbanded: @MainActor () -> Void
    @State private var holder = RoomModelHolder()

    var body: some View {
        RoomView(model: holder.model {
            session.makeRoomViewModel(for: route, in: environment, onDisbanded: onDisbanded)
        })
    }
}

/// Creates a pushed room's view model on first use and hands the same one back afterwards.
@MainActor
final class RoomModelHolder {
    private var created: RoomViewModel?

    func model(make: () -> RoomViewModel) -> RoomViewModel {
        if let created { return created }
        let model = make()
        created = model
        return model
    }
}
