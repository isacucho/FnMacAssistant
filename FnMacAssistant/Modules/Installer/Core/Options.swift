import AppKit

nonisolated enum FnMacCompatibilityProfile: String, CaseIterable {
    case recommended, classic, legacy161 = "legacy-1.6.1", legacy162 = "legacy-1.6.2", legacy163 = "legacy-1.6.3", legacy164 = "legacy-1.6.4", continueRun = "continue-run"
    static let key = "CompatibilityProfile"
    var title: String {
        switch self {
        case .recommended: return "Recommended (current)"
        case .classic: return "Classic (1.6.0-style)"
        case .legacy161: return "1.6.1 (Temporary)"
        case .legacy162: return "1.6.2 (Temporary)"
        case .legacy163: return "1.6.3 (Temporary)"
        case .legacy164: return "1.6.4 (Temporary)"
        case .continueRun: return "Continue Run (1.6.5-style)"
        }
    }
    var detail: String {
        switch self {
        case .recommended: return "Adds the latest compatibility improvements."
        case .classic: return "Adds the core Mac compatibility feature set."
        case .legacy161: return "Adds the 1.6.1-style window refresh and native title-bar method for temporary testing."
        case .legacy162: return "Adds the 1.6.2-style window refresh and native title-bar method for temporary testing."
        case .legacy163: return "Adds the 1.6.3-style window refresh and transparent title-bar overlay for temporary testing."
        case .legacy164: return "Adds the 1.6.4-style window refresh method for temporary compatibility testing."
        case .continueRun: return "Adds the Continue Run / Infinites transition fix."
        }
    }
    var historicalWindowVersion: String? {
        switch self {
        case .legacy161: return "1.6.1"
        case .legacy162: return "1.6.2"
        case .legacy163: return "1.6.3"
        case .legacy164: return "1.6.4"
        default: return nil
        }
    }
    var legacyNativeTitleBar: Bool { self == .legacy161 || self == .legacy162 }
    var movieFallback: Bool { self == .recommended || self == .continueRun }
    static func selected(in store: UserDefaults) -> Self {
        Self(rawValue: store.string(forKey: key) ?? "") ?? .recommended
    }
    static func select(_ profile: Self, in store: UserDefaults) {
        store.set(profile.rawValue, forKey: key); store.synchronize()
    }
    func environment(framePacing _: Bool) -> [String: String] {
        ["FNMAC_COMPATIBILITY_PROFILE": rawValue,
         "FNMAC_CONTINUE_RUN": movieFallback ? "1" : "0",
         "FNMAC_WINDOW_REFRESH_POLICY": historicalWindowVersion ?? "current",
         "FNMAC_TITLEBAR_POLICY": legacyNativeTitleBar ? "legacy-native" : "overlay",
         "FNMAC_FRAME_PACING": "0"]
    }
}

nonisolated enum FnMacOptions {
    static let domain = "local.fnmacinstaller.options"
    static let titleBarKey = "ShowFortniteTitleBar"
    static let unfocusedKey = "KeepRunningWhenUnfocused"
    static let discordRPCKey = "DiscordRichPresenceEnabled"
    static let framePacingKey = "RecommendedFramePacingEnabled"
    static let untestedIPAKey = "AllowUntestedFortniteIPAs"
    static let keepPreviousAppKey = "KeepPreviousAppOnReplacement"
    static let settingsExplanation = "Installation options apply to the next install. Game options apply the next time you open Fortnite."
    static func preferenceStore(named name:String,
                                applicationID:String? = Bundle.main.bundleIdentifier,
                                standard:UserDefaults = .standard,
                                makeSuite:(String)->UserDefaults? = {UserDefaults(suiteName:$0)}) -> UserDefaults {
        if name == applicationID {return standard}
        return makeSuite(name) ?? standard
    }
    static var legacyDefaults: UserDefaults { preferenceStore(named:"local.fnmacinstaller.fortnite") }
    static var defaults: UserDefaults {
        let store=preferenceStore(named:domain)
        prepareDefaults(in:store,legacy:legacyDefaults)
        return store
    }
    struct Definition {
        let key: String
        let section: String
        let title: String
        let detail: String
        let defaultValue: Bool
    }
    static let definitions = [Definition(key: untestedIPAKey, section: "Installation",
        title: "Allow untested Fortnite IPAs (experimental)",
        detail: "Try newer or unrecognized Fortnite builds before an installer update. Compatibility is not guaranteed. ARM64, encryption, platform and unique patch-location checks still apply. Off uses tested builds only.", defaultValue: false),
        Definition(key: keepPreviousAppKey, section: "Installation",
        title: "Keep previous app when replacing",
        detail: "Keep the previous Fortnite.app after a successful replacement. This can use several GB. Off removes it after verification; failed replacements still restore the original app.", defaultValue: false),
        Definition(key: titleBarKey, section: "Fortnite Window",
        title: "Show macOS title bar and window buttons",
        detail: "Control the title and red, yellow and green buttons. Modern profiles overlay them; temporary 1.6.1/1.6.2 use their original reserved title area. Off hides them.", defaultValue: true),
        Definition(key: unfocusedKey, section: "Fortnite Window",
        title: "Keep running when switching apps in fullscreen",
        detail: "Keep the game running when another app or Space is in front. The cursor and keyboard remain with the active app. Hiding, minimizing, locking and system sleep retain normal behavior. Requires reopening Fortnite.", defaultValue: true),
        Definition(key: discordRPCKey, section: "Discord",
        title: "Enable Discord Rich Presence",
        detail: "Show your current game mode and lobby or match status in Discord while Fortnite is running.", defaultValue: true)]
    static func prepareDefaults(in store:UserDefaults, legacy:UserDefaults?) {
        var changed=false
        for definition in definitions where store.object(forKey:definition.key) as? Bool == nil {
            let previous = definition.key == discordRPCKey ? legacy?.object(forKey:discordRPCKey) as? Bool : nil
            store.set(previous ?? definition.defaultValue,forKey:definition.key)
            changed=true
        }
        if changed {store.synchronize()}
    }
    static func set(_ value:Bool, key:String, in store:UserDefaults, legacy:UserDefaults?) {
        guard definitions.contains(where:{$0.key == key}) else {return}
        store.set(value,forKey:key);store.synchronize()
        if key == discordRPCKey {legacy?.set(value,forKey:key);legacy?.synchronize()}
    }
    static func reset(in store:UserDefaults, legacy:UserDefaults?) {
        for definition in definitions {set(definition.defaultValue,key:definition.key,in:store,legacy:legacy)}
        FnMacCompatibilityProfile.select(.recommended, in: store)
    }
    static func value(_ definition: Definition, in store: UserDefaults = defaults) -> Bool {
        store.object(forKey: definition.key) as? Bool ?? definition.defaultValue
    }
    static var showTitleBar: Bool { value(definitions.first{$0.key == titleBarKey}!) }
    static var keepPreviousApp: Bool { value(definitions.first{$0.key == keepPreviousAppKey}!) }
    static var allowUntestedIPAs: Bool { value(definitions.first{$0.key == untestedIPAKey}!) }
    static func discordRPCEnabled(arguments:[String], in store:UserDefaults = defaults) -> Bool {
        !arguments.contains("--no-discord-rpc") && value(definitions.first{$0.key == discordRPCKey}!,in:store)
    }
    static var launchEnvironment: [String: String] {
        launchEnvironment(in: defaults)
    }
    static func launchEnvironment(in store:UserDefaults) -> [String:String] {
        var environment = FnMacCompatibilityProfile.selected(in: store).environment(framePacing:false)
        environment["FNMAC_SHOW_TITLEBAR"] = value(definitions.first{$0.key == titleBarKey}!, in: store) ? "1" : "0"
        return environment
    }
    static let borderlessKey = "fnmactweak.borderlessWindowEnabled"
    static func gameArguments(launchArguments: [String] = Array(CommandLine.arguments.dropFirst())) -> [String] {
        var arguments = ["-ApplePersistenceIgnoreState", "YES", "-windowed"]
        if let index = launchArguments.lastIndex(of: "-" + borderlessKey), index + 1 < launchArguments.count {
            let value = launchArguments[index + 1].uppercased()
            if ["YES", "NO", "1", "0", "TRUE", "FALSE"].contains(value) {
                arguments += ["-" + borderlessKey, ["YES", "1", "TRUE"].contains(value) ? "YES" : "NO"]
            }
        }
        return arguments
    }
}
