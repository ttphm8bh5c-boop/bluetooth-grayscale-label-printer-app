import PhotosUI
import SwiftUI
import UIKit

/// In-memory-only photo picker wrapping `PHPickerViewController`.
/// Never writes selected photo bytes or metadata to disk or logs.
struct PhotoPickerView: UIViewControllerRepresentable {
    let onBeginLoading: () -> Void
    let onImagePicked: (CGImage) -> Void
    let onCancelled: () -> Void
    let onError: (String) -> Void

    init(
        onBeginLoading: @escaping () -> Void = {},
        onImagePicked: @escaping (CGImage) -> Void,
        onCancelled: @escaping () -> Void = {},
        onError: @escaping (String) -> Void = { _ in }
    ) {
        self.onBeginLoading = onBeginLoading
        self.onImagePicked = onImagePicked
        self.onCancelled = onCancelled
        self.onError = onError
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onBeginLoading: onBeginLoading,
            onImagePicked: onImagePicked,
            onCancelled: onCancelled,
            onError: onError
        )
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.selectionLimit = 1
        configuration.filter = .images
        configuration.preferredAssetRepresentationMode = .current

        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let onBeginLoading: () -> Void
        private let onImagePicked: (CGImage) -> Void
        private let onCancelled: () -> Void
        private let onError: (String) -> Void

        init(
            onBeginLoading: @escaping () -> Void,
            onImagePicked: @escaping (CGImage) -> Void,
            onCancelled: @escaping () -> Void,
            onError: @escaping (String) -> Void
        ) {
            self.onBeginLoading = onBeginLoading
            self.onImagePicked = onImagePicked
            self.onCancelled = onCancelled
            self.onError = onError
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let first = results.first else {
                onCancelled()
                return
            }

            let provider = first.itemProvider
            guard provider.canLoadObject(ofClass: UIImage.self) else {
                onError("無法讀取所選影像格式，請改選其他照片。")
                return
            }

            onBeginLoading()

            provider.loadObject(ofClass: UIImage.self) { [onImagePicked, onError] object, error in
                if error != nil {
                    DispatchQueue.main.async {
                        onError("載入相簿照片失敗，請確認照片已下載至本機後再試。")
                    }
                    return
                }

                guard let uiImage = object as? UIImage,
                      let normalized = PhotoPrintProcessor.normalizedCGImage(from: uiImage) else {
                    DispatchQueue.main.async {
                        onError("無法解析照片像素資料，請改選其他照片。")
                    }
                    return
                }

                DispatchQueue.main.async {
                    onImagePicked(normalized)
                }
            }
        }
    }
}
