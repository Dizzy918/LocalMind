import Foundation

/// Which note the Notes window should show, and which notes chats can answer
/// from: those are also among the documents, and are read again as they change.
@Observable
final class NotesDesk {
    static let shared = NotesDesk()

    /// To be shown by the window: a note, or a text to make one of.
    var wanted: UUID?
    var wantedText: String?
    /// Being read into the documents.
    private(set) var reading: Set<UUID> = []
    var failure: String?
    @ObservationIgnored private var changed: Set<UUID> = []

    private var library: KnowledgeBaseStore { .shared }

    /// Its document is what says so: taken out in Your Documents, it's out.
    func document(of note: Note) -> KnowledgeDocument? {
        library.documents.first { $0.webAddress == note.address }
    }

    func setInDocuments(_ isIn: Bool, _ note: Note, dataStore: DataStore? = nil) {
        failure = nil
        guard isIn, let dataStore else {
            changed.remove(note.id)
            if let document = document(of: note) { library.removeDocument(document) }
            return
        }
        guard !reading.contains(note.id), document(of: note) == nil else { return }
        reading.insert(note.id)
        Task {
            let isAdded = await read(note, over: nil)
            reading.remove(note.id)
            if !isAdded {
                failure = "This note couldn’t be read into your documents. Try again in a moment."
            } else if !dataStore.notes.contains(where: { $0.id == note.id }) {
                // Deleted while it was read.
                setInDocuments(false, note)
            } else {
                noteChanged(note.id, in: dataStore)
            }
        }
    }

    /// Reads a note that's among the documents again, once it's been left
    /// alone for a moment.
    func noteChanged(_ id: UUID, in dataStore: DataStore) {
        guard let note = dataStore.notes.first(where: { $0.id == id }), let known = document(of: note),
              known.fileModifiedAt != note.updatedAt else { return }
        changed.insert(id)
        guard !reading.contains(id) else { return }
        reading.insert(id)
        Task {
            defer { reading.remove(id) }
            // One reading at a time: a second one would find its document
            // already replaced, and drop the later text.
            while changed.contains(id) {
                try? await Task.sleep(for: .seconds(3))
                changed.remove(id)
                guard let note = dataStore.notes.first(where: { $0.id == id }), let document = document(of: note) else { return }
                if await !read(note, over: document) { return }
            }
        }
    }

    /// Notes changed just before the app quit.
    func catchUp(_ dataStore: DataStore) {
        for note in dataStore.notes { noteChanged(note.id, in: dataStore) }
    }

    private func read(_ note: Note, over document: KnowledgeDocument?) async -> Bool {
        await library.addDocument(
            name: note.title, text: note.page.text, collection: document == nil ? "Notes" : nil,
            fileModifiedAt: note.updatedAt, webAddress: note.address, updating: document?.id
        ) > 0
    }
}
