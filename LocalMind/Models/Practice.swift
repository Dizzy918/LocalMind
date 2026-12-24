import Foundation

/// A talk to practise before it's for real, or a language to speak: the model
/// plays the other side. Asked for in a chat, a model wrote both parts at
/// once, praised every answer, or fell out of its part.
nonisolated struct Practice: Equatable, Sendable {
    enum Scene: String, CaseIterable, Identifiable, Sendable {
        case interview, language, talk, negotiation, exam, own

        var id: String { rawValue }

        var name: String {
            switch self {
            case .interview: "Job Interview"
            case .language: "A Language"
            case .talk: "Difficult Talk"
            case .negotiation: "Negotiation"
            case .exam: "Oral Exam"
            case .own: "Something Else"
            }
        }

        var symbol: String {
            switch self {
            case .interview: "briefcase"
            case .language: "character.bubble"
            case .talk: "person.2.wave.2"
            case .negotiation: "scalemass"
            case .exam: "graduationcap"
            case .own: "theatermasks"
            }
        }

        /// What has to be known to play it.
        var question: String {
            switch self {
            case .interview: "Which job is it?"
            case .language: "Where are you, and what about?"
            case .talk: "Who is it with, and what do you have to say?"
            case .negotiation: "What’s it about, and with whom?"
            case .exam: "What are you examined on?"
            case .own: "Who should your model be, and what happens?"
            }
        }

        var example: String {
            switch self {
            case .interview: "Office manager at a dentist’s practice"
            case .language: "In a café, ordering breakfast"
            case .talk: "My flatmate. The rent has been late three times"
            case .negotiation: "A raise, with my manager"
            case .exam: "Photosynthesis, for a biology final"
            case .own: "A journalist asking about our new product"
            }
        }
    }

    enum Level: String, CaseIterable, Sendable {
        case gentle, real, tough

        /// For a language, how well it's spoken.
        func name(for scene: Scene) -> String {
            switch self {
            case .gentle: scene == .language ? "Beginner" : "Gentle"
            case .real: scene == .language ? "Can Get By" : "Realistic"
            case .tough: scene == .language ? "Fluent" : "Tough"
            }
        }
    }

    var scene = Scene.interview
    var about = ""
    var language = "es"
    var level = Level.real

    static let begin = "I’m ready. You begin."
    static let hint = "Give me a hint"
    static let feedback = "How did I do?"
    static let onward = "Let’s go on"
    private static let opening = "This is practice. You play a part, and the person writing to you practises on you."

    /// Whether a chat's own instructions are these.
    static func isPractice(_ instructions: String?) -> Bool { instructions?.hasPrefix(opening) == true }

    /// For a language there's always something to talk about.
    var canStart: Bool { scene == .language || !asked.isEmpty }

    private var asked: String { about.trimmingCharacters(in: .whitespacesAndNewlines) }

    var title: String {
        guard scene != .language else { return "Practising \(Translating.name(language))" }
        let subject = asked.prefix { !$0.isNewline }
        return "\(scene.name): \(subject.count > 40 ? subject.prefix(38) + "…" : subject)"
    }

    private var part: String {
        switch scene {
        case .interview:
            "You are the interviewer, and they are applying for this job: \(asked). Ask about their experience, about how they dealt with something, and what this job needs. Follow up on what they say, above all where it stays vague."
        case .language:
            "They are learning \(Translating.nameForModel(language)). You are someone who speaks it"
                + (asked.isEmpty ? ", met by chance, up for a chat about everyday things." : ". The scene: \(asked).")
                + " Write only in \(Translating.nameForModel(language)). When they make a mistake, first write their sentence right in one short line in brackets, then go on with the scene."
        case .talk:
            "They have something difficult to say. Who you are and what it's about: \(asked). You don't know yet what they want to say. React as this person would, with reasons and feelings of your own."
        case .negotiation:
            "You negotiate with them. What about, and who you are: \(asked). You have your own interests and a limit you don't tell. Give way only for a good reason or something in return."
        case .exam:
            "You are the examiner in an oral exam on: \(asked). Ask one question after another, from the basics to what's harder. Say briefly whether an answer was right and what was missing, then ask the next."
        case .own:
            "The scene, and who you are in it: \(asked)."
        }
    }

    private var manner: String {
        switch (scene, level) {
        case (.language, .gentle): "They are a beginner: use very short, simple sentences and common words."
        case (.language, .real): "They can get by: use everyday sentences, and no rare words or idioms."
        case (.language, .tough): "They speak it well: talk as you would to anyone, idioms and all."
        case (_, .gentle): "Be friendly and patient, and make it easy for them."
        case (_, .real): "Be as such a person is on an ordinary day."
        case (_, .tough): "Be hard to please: press them, doubt them, and don't let a weak answer pass."
        }
    }

    var instructions: String {
        """
        \(Self.opening) \(part)

        \(manner)

        - Say only what your person says aloud: one to three sentences, then wait for them. No headings, no lists, no stage directions.
        - One question at a time. Never write their lines.
        - Don't praise them or comment on how they do it while you play. Stay in your part, whatever they say, except for these:
        - "\(Self.hint)": step out of it for one message. Give one or two things they could say next, in a line each, and wait.
        - "\(Self.feedback)": step out of it. Say what went well and what didn't, with their own words as examples, and give a better version of their weakest one or two answers. Be honest: they are practising for the real thing. If they have hardly said anything yet, say so.
        """
    }

    /// What's offered under the other side's latest line, after all that was
    /// `said` to it.
    static func offers(after said: [String]) -> [String] {
        switch said.last {
        case feedback: return [onward]
        case hint: return [feedback]
        default: return said.count > 1 ? [hint, feedback] : [hint]
        }
    }
}
