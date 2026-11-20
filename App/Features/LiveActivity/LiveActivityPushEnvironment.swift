import Foundation
import HermesCore

/// Which APNs host this build's Live Activity push tokens belong to, and the id the server keys this device by.
///
/// A token only works at the host it was issued for: development-signed builds (Xcode, ad hoc development) get sandbox tokens,
/// TestFlight and App Store builds get production ones. The build configuration cannot tell (a Release build run from Xcode is
/// still development-signed), so the answer is read from the provisioning profile embedded in the app: its `aps-environment`
/// entitlement. A build without a profile (the App Store removes it) is production; the simulator is sandbox.
nonisolated enum LiveActivityPushEnvironment {
    static var current: PushEnvironment {
        #if targetEnvironment(simulator)
        return .sandbox
        #else
        let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
        return detect(provisioningProfile: profile)
        #endif
    }

    static func detect(provisioningProfile: Data?) -> PushEnvironment {
        guard let provisioningProfile, let value = apsEnvironment(in: provisioningProfile) else { return .production }
        return value == "development" ? .sandbox : .production
    }

    /// The profile is a CMS envelope around an XML property list: find the list and read `Entitlements.aps-environment`.
    static func apsEnvironment(in profile: Data) -> String? {
        guard let start = profile.range(of: Data("<?xml".utf8)), let end = profile.range(of: Data("</plist>".utf8)),
              start.lowerBound < end.upperBound,
              let plist = try? PropertyListSerialization.propertyList(from: profile[start.lowerBound..<end.upperBound], format: nil),
              let root = plist as? [String: Any], let entitlements = root["Entitlements"] as? [String: Any]
        else { return nil }
        return entitlements["aps-environment"] as? String
    }

    /// A random id per install: the server keeps a device's push-to-start token and foreground lease under it.
    static func deviceID(defaults: UserDefaults) -> String {
        let key = "liveActivity.deviceID"
        if let existing = defaults.string(forKey: key), !existing.isEmpty { return existing }
        let fresh = UUID().uuidString
        defaults.set(fresh, forKey: key)
        return fresh
    }
}
