import ScreenCaptureKit
import SwiftUI

/// A picture of a window or a screen, picked in macOS's own picker. What's
/// picked there needs no Screen Recording access, which a screenshot does.
@MainActor
final class WindowPicture: NSObject, SCContentSharingPickerObserver {
    static let shared = WindowPicture()

    private var picked: ((Result<Data, Error>) -> Void)?

    /// Shows the picker; `done` isn't called if it's cancelled.
    func pick(_ done: @escaping (Result<Data, Error>) -> Void) {
        let picker = SCContentSharingPicker.shared
        var choices = SCContentSharingPickerConfiguration()
        choices.allowedPickerModes = [.singleWindow, .singleDisplay]
        choices.allowsChangingSelectedContent = false
        picker.defaultConfiguration = choices
        if picked == nil { picker.add(self) }
        picked = done
        picker.isActive = true
        picker.present()
    }

    private func finish(_ result: Result<Data, Error>?) {
        let done = picked
        picked = nil
        let picker = SCContentSharingPicker.shared
        picker.remove(self)
        // Otherwise its item stays in the menu bar.
        picker.isActive = false
        // The window picked from is in front now.
        NSApp.activate()
        if let result { done?(result) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        let settings = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        settings.width = max(Int(filter.contentRect.width * scale), 1)
        settings.height = max(Int(filter.contentRect.height * scale), 1)
        settings.showsCursor = false
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: settings) { image, error in
            let picture = image.flatMap { ModelImage.jpegData(from: $0) }
            Task { @MainActor in
                WindowPicture.shared.finish(picture.map { .success($0) } ?? .failure(error ?? CocoaError(.fileReadUnknown)))
            }
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in WindowPicture.shared.finish(nil) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in WindowPicture.shared.finish(.failure(error)) }
    }
}

/// Beside the paperclip: "what does this error mean?" about another app took
/// a screenshot, finding it and dragging it in.
struct WindowPictureButton: View {
    let add: (Data) -> Void
    @State private var failure: String?

    var body: some View {
        HoverIconButton(systemName: "macwindow", size: 16, helpText: "Attach a picture of a window or the screen") {
            WindowPicture.shared.pick { result in
                switch result {
                case .success(let picture): add(picture)
                case .failure(let error): failure = error.localizedDescription
                }
            }
        }
        .alert("The picture couldn't be taken", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
    }
}
