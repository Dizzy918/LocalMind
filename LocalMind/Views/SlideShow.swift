import AppKit
import SwiftUI

/// Slides over the whole screen. With a second screen the slides go there,
/// and the notes, the next slide and the time stay on the Mac's own.
@MainActor @Observable
final class SlideShow {
    static let shared = SlideShow()

    private(set) var deck: Presentation?
    private(set) var place = 0
    private(set) var startedAt = Date()
    var showsNotes = false

    @ObservationIgnored private var windows: [NSWindow] = []
    @ObservationIgnored private var keys: Any?
    @ObservationIgnored private var options: NSApplication.PresentationOptions = []

    private final class ShowWindow: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    func start(_ deck: Presentation, at place: Int = 0) {
        guard self.deck == nil, !deck.slides.isEmpty, let own = NSApp.keyWindow?.screen ?? NSScreen.main else { return }
        self.deck = deck
        self.place = min(max(place, 0), deck.slides.count - 1)
        startedAt = Date()
        showsNotes = false
        let other = NSScreen.screens.first { $0 != own }
        open(SlideShowPage(show: self), on: other ?? own)
        if other != nil { open(SpeakerPage(show: self), on: own) }
        options = NSApp.presentationOptions
        NSApp.presentationOptions = [.autoHideDock, .autoHideMenuBar]
        NSCursor.setHiddenUntilMouseMoves(true)
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.windows.contains(where: { $0 == event.window }) else { return event }
            return self.press(event) ? nil : event
        }
    }

    private func open(_ page: some View, on screen: NSScreen) {
        let window = ShowWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .mainMenu + 1
        window.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces]
        window.backgroundColor = .black
        window.title = "Slide Show"
        // Inside a plain view: as the window's own content it resizes it.
        let holder = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        let hosting = NSHostingView(rootView: page)
        hosting.frame = holder.bounds
        hosting.autoresizingMask = [.width, .height]
        holder.addSubview(hosting)
        window.contentView = holder
        window.setFrame(screen.frame, display: true)
        window.makeKeyAndOrderFront(nil)
        windows.append(window)
    }

    private func press(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 53: end()
        case 124, 125, 49, 36, 121: move(by: 1)
        case 123, 126, 51, 116: move(by: -1)
        case 115: place = 0
        case 119: place = (deck?.slides.count ?? 1) - 1
        case 45: showsNotes.toggle()
        default: return false
        }
        return true
    }

    func move(by step: Int) {
        guard let deck else { return }
        // Past the last one it's over.
        if place + step >= deck.slides.count { return end() }
        place = max(0, place + step)
    }

    func end() {
        guard deck != nil else { return }
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        NSApp.presentationOptions = options
        for window in windows { window.orderOut(nil) }
        windows = []
        deck = nil
    }
}

private struct SlideShowPage: View {
    let show: SlideShow

    var body: some View {
        if let deck = show.deck, deck.slides.indices.contains(show.place) {
            let slide = deck.slides[show.place]
            VStack(spacing: 0) {
                FittedSlide(slide: slide, layout: deck.layout(at: show.place), look: deck.look)
                    .id(slide.id)
                    .transition(.opacity)
                if show.showsNotes, !slide.notes.isEmpty {
                    Text(slide.notes)
                        .font(.system(size: 20))
                        .foregroundStyle(.white)
                        .padding(24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(white: 0.12))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: show.place)
            .background(Color(slideHex: deck.look.background))
            .contentShape(Rectangle())
            .onTapGesture { show.move(by: 1) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Slide \(show.place + 1) of \(deck.slides.count)")
        }
    }
}

/// What the speaker sees while the slides are on another screen.
private struct SpeakerPage: View {
    let show: SlideShow

    var body: some View {
        if let deck = show.deck, deck.slides.indices.contains(show.place) {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Text("Slide \(show.place + 1) of \(deck.slides.count)")
                    Spacer()
                    Text(show.startedAt, style: .timer).monospacedDigit()
                    Button("End Show") { show.end() }
                }
                .font(.title2)
                HStack(alignment: .top, spacing: 24) {
                    FittedSlide(slide: deck.slides[show.place], layout: deck.layout(at: show.place), look: deck.look)
                    VStack(alignment: .leading) {
                        Text("Next").foregroundStyle(.secondary)
                        if deck.slides.indices.contains(show.place + 1) {
                            FittedSlide(slide: deck.slides[show.place + 1], layout: deck.layout(at: show.place + 1), look: deck.look)
                        } else {
                            Text("The end").font(.title2)
                        }
                    }
                    .frame(maxWidth: 420)
                }
                ScrollView {
                    Text(deck.slides[show.place].notes)
                        .font(.system(size: 26))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 280)
            }
            .padding(36)
            .background(Color(white: 0.1))
            .environment(\.colorScheme, .dark)
        }
    }
}
