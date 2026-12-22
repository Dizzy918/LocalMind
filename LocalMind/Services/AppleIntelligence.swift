//
//  AppleIntelligence.swift
//  LocalMind
//

import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

nonisolated enum AppleIntelligence {
    /// How many tokens Apple's on-device model reads at once, prompt and
    /// answer together: what macOS says, since later models take more than
    /// the first one's 4,096, which used to be assumed for all of them.
    static let contextWindow: Int = {
        // `contextSize` came with Xcode 26.4 and works back to macOS 26.0.
        #if canImport(FoundationModels) && compiler(>=6.3)
        if #available(macOS 26.0, *) {
            let size = SystemLanguageModel.default.contextSize
            if size > 0 { return size }
        }
        #endif
        return 4096
    }()
}
