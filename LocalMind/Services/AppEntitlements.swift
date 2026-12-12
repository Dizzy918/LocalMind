//
//  AppEntitlements.swift
//  LocalMind
//
//  What the running build was signed to do.
//

import Foundation
import Security

nonisolated enum AppEntitlements {
    /// Whether this build carries Sign in with Apple. It's a restricted
    /// entitlement: only a build signed with a provisioning profile that
    /// grants it has it, and without it Apple answers every sign-in with
    /// error 1000. The sign-in screen offers the button only when it works.
    static let signInWithApple: Bool = has("com.apple.developer.applesignin")

    private static func has(_ entitlement: String) -> Bool {
        guard let task = SecTaskCreateFromSelf(kCFAllocatorDefault) else { return false }
        return SecTaskCopyValueForEntitlement(task, entitlement as CFString, nil) != nil
    }
}
