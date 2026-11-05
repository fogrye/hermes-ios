#if canImport(UIKit)
import SwiftUI
import UIKit

/// Full-screen camera capture. Present it from `fullScreenCover`; it dismisses itself after a shot or on cancel.
public struct CameraPicker: UIViewControllerRepresentable {
    private let onImage: (UIImage) -> Void

    public init(onImage: @escaping (UIImage) -> Void) {
        self.onImage = onImage
    }

    public static var isAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onImage: onImage)
    }

    public func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        context.coordinator.dismiss = context.environment.dismiss
        return picker
    }

    public func updateUIViewController(_ controller: UIImagePickerController, context: Context) {
        context.coordinator.onImage = onImage
        context.coordinator.dismiss = context.environment.dismiss
    }

    public final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var onImage: (UIImage) -> Void
        var dismiss: DismissAction?

        init(onImage: @escaping (UIImage) -> Void) {
            self.onImage = onImage
        }

        public func imagePickerController(
            _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage { onImage(image) }
            dismiss?()
        }

        public func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            dismiss?()
        }
    }
}
#endif
