import HermesMedia

extension AppSession {
    /// A group chat screen model. A share that opened this group chat is handed to it here: its text is in the composer
    /// from the first frame and its files load as attachments (see `RoomViewModel.prefill`). The model is also the open
    /// screen for the room, so a share that arrives while it is on screen goes straight to it (`ShareInbox.attach`).
    func makeRoomViewModel(
        for route: RoomRoute, in environment: RoomsEnvironment, onDisbanded: @escaping @MainActor () -> Void = {}
    ) -> RoomViewModel {
        let model = environment.makeRoomViewModel(for: route, onDisbanded: onDisbanded)
        model.uploadFailed = keepUploadFailure
        model.attachFailed = keepAttachFailure
        if let share = shareInbox.take(forRoom: route.roomID) {
            let inbox = shareInbox
            model.prefill(with: share) { inbox.finish(share.shareID) }
        }
        shareInbox.attach(model, key: ShareOpening.key(ofRoom: route.roomID))
        return model
    }

    /// Where a failed upload of a chat or group chat is kept (Settings → Diagnostics).
    var keepUploadFailure: @MainActor (UploadFailure) -> Void {
        let store = settings.diagnostics
        return { failure in Task { await store?.record(failure) } }
    }

    /// Where the reason an attachment could not be loaded is kept; other errors (too large) say all there is to say.
    var keepAttachFailure: @MainActor (any Error) -> Void {
        let store = settings.diagnostics
        return { error in
            guard let failure = error as? AttachmentLoadFailure else { return }
            Task { await store?.record(failure) }
        }
    }
}
