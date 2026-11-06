import SwiftUI

/// Builds a pushed room's view model once per screen (the navigation destination closure runs many times per push).
struct RoomHost: View {
    @State private var model: RoomViewModel

    init(route: RoomRoute, environment: RoomsEnvironment, onDisbanded: @escaping @MainActor () -> Void) {
        _model = State(initialValue: environment.makeRoomViewModel(for: route, onDisbanded: onDisbanded))
    }

    var body: some View {
        RoomView(model: model)
    }
}
