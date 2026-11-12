extension AppSession {
    /// A group chat screen model. A share that opened this group chat is handed to it here: its text is in the composer
    /// from the first frame and its files load as attachments (see `RoomViewModel.prefill`).
    func makeRoomViewModel(
        for route: RoomRoute, in environment: RoomsEnvironment, onDisbanded: @escaping @MainActor () -> Void = {}
    ) -> RoomViewModel {
        let model = environment.makeRoomViewModel(for: route, onDisbanded: onDisbanded)
        if let share = shareInbox.take(forRoom: route.roomID) {
            let inbox = shareInbox
            model.prefill(with: share) { inbox.finish(share.shareID) }
        }
        return model
    }
}
