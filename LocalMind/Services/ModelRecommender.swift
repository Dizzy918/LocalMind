//
//  ModelRecommender.swift
//  LocalMind
//
//  Picks a sensible first Ollama model for this Mac's hardware, so new
//  users don't have to research quantization and parameter counts before
//  their first conversation.
//

import Foundation

nonisolated enum ModelRecommender {

    struct Recommendation: Sendable, Equatable {
        /// The Ollama model tag to pull, e.g. "qwen3.5:9b".
        let modelID: String
        /// Approximate download size, shown before pulling.
        let downloadSize: String
        /// One-line justification shown next to the suggestion.
        let reason: String
    }

    /// What runs the model. Speed is set by memory bandwidth as much as by
    /// memory size, and Ollama has no GPU on Intel Macs.
    enum Processor: Sendable, Equatable {
        /// Runs on the CPU, several times slower than Apple silicon.
        case intel
        /// M1, M2, M3, M4 …: a big model fits in memory but answers slowly.
        case appleSiliconBase
        /// Pro, Max and Ultra chips, with the bandwidth for larger models.
        case appleSiliconPro
    }

    /// Reads the processor from its brand string ("Apple M2 Pro",
    /// "Intel(R) Core(TM) i7-8850H CPU @ 2.60GHz").
    static func processor(fromBrand brand: String, isAppleSilicon: Bool) -> Processor {
        guard isAppleSilicon else { return .intel }
        let words = brand.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { $0.lowercased() }
        return words.contains(where: { ["pro", "max", "ultra"].contains($0) }) ? .appleSiliconPro : .appleSiliconBase
    }

    /// The chip's marketing name, e.g. "Apple M2 Pro"; nil if unreadable.
    static var chipName: String? {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0 else { return nil }
        let name = bytes.withUnsafeBufferPointer { buffer in
            buffer.baseAddress.map { String(cString: $0) } ?? ""
        }.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// True on Apple silicon, including an Intel build running under Rosetta.
    static var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        var translated: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0) == 0 && translated == 1
        #endif
    }

    static var thisProcessor: Processor {
        processor(fromBrand: chipName ?? "", isAppleSilicon: isAppleSilicon)
    }

    /// The installed physical memory, in whole gigabytes.
    static var installedMemoryGB: Int {
        Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)
    }

    /// How many tokens models read at once until it's chosen in Settings.
    /// The space is taken when a model is loaded, about 1 GB for every 8K
    /// with the models suggested below. A chip that reads slowly gets no more
    /// than 8K, as a long chat would keep it reading before every answer.
    static func contextLength(forMemoryGB memoryGB: Int, processor: Processor) -> Int {
        guard processor != .intel, memoryGB >= 16 else { return 4096 }
        guard processor == .appleSiliconPro, memoryGB >= 32 else { return 8192 }
        return memoryGB >= 64 ? 32768 : 16384
    }

    static var contextLengthForThisMac: Int {
        contextLength(forMemoryGB: installedMemoryGB, processor: thisProcessor)
    }

    /// Maps installed RAM to a first model that runs comfortably — roughly
    /// half of memory left free for the system and other apps — then caps it
    /// by what the processor can run quickly. All of them read pictures and
    /// use tools: checked against ollama.com in December 2026. Conservative on purpose: a fast
    /// good-enough first answer beats a slow great one.
    static func recommendation(forMemoryGB memoryGB: Int, processor: Processor = .appleSiliconPro) -> Recommendation {
        switch processor {
        case .intel:
            return Recommendation(
                modelID: "qwen3.5:4b",
                downloadSize: "up to 4 GB",
                reason: "On an Intel Mac models run on the processor alone, so a small one keeps answers quick."
            )
        case .appleSiliconBase where memoryGB >= 24:
            return Recommendation(
                modelID: "qwen3.5:9b",
                downloadSize: "up to 7.6 GB",
                reason: "Larger models fit in \(memoryGB) GB but answer slowly on this chip; this one stays fast."
            )
        case .appleSiliconBase, .appleSiliconPro:
            break
        }
        switch memoryGB {
        case ..<16:
            return Recommendation(
                modelID: "qwen3.5:4b",
                downloadSize: "up to 4 GB",
                reason: "Small and quick — the right fit for \(memoryGB) GB of memory."
            )
        case ..<24:
            return Recommendation(
                modelID: "qwen3.5:9b",
                downloadSize: "up to 7.6 GB",
                reason: "The sweet spot for \(memoryGB) GB of memory — capable and fast."
            )
        case ..<48:
            return Recommendation(
                modelID: "gemma4:12b",
                downloadSize: "8 GB",
                reason: "Your \(memoryGB) GB of memory runs this larger model comfortably."
            )
        default:
            return Recommendation(
                modelID: "qwen3.6:35b",
                downloadSize: "23 GB",
                reason: "With \(memoryGB) GB of memory this Mac handles a heavyweight model."
            )
        }
    }

    /// Convenience for the current machine.
    static func recommendationForThisMac() -> Recommendation {
        recommendation(forMemoryGB: installedMemoryGB, processor: thisProcessor)
    }

    /// "Apple M2, 16 GB memory", or just the memory when the chip is unknown.
    static var thisMacDescription: String {
        let memory = "\(installedMemoryGB) GB memory"
        guard let chip = chipName.map(displayName(forBrand:)), !chip.isEmpty else { return memory }
        return "\(chip), \(memory)"
    }

    /// The brand string without trademark marks or clock speed:
    /// "Intel(R) Core(TM) i7-8850H CPU @ 2.60GHz" → "Intel Core i7-8850H".
    static func displayName(forBrand brand: String) -> String {
        var name = brand
            .replacingOccurrences(of: "(R)", with: "")
            .replacingOccurrences(of: "(TM)", with: "")
        if let cut = name.range(of: " CPU") ?? name.range(of: " @") {
            name = String(name[..<cut.lowerBound])
        }
        return name.split(separator: " ").joined(separator: " ")
    }
}
