import Foundation

nonisolated enum FortniteInstallKind: Equatable {
    case none
    case installer(URL)
    case sideload(URL)

    static let installerBundleIdentifier = "local.fnmacinstaller.fortnite"
    static let primaryPath = "/Applications/Fortnite.app"
    static let sideloadCandidatePaths = [
        "/Applications/Fortnite.app",
        "/Applications/Fortnite-1.app",
        "/Applications/FortniteClient-IOS-Shipping.app",
        "/Applications/iOS/Fortnite.app",
        "/Applications/iOS/FortniteClient-IOS-Shipping.app"
    ]

    var appURL: URL? {
        switch self {
        case .none: return nil
        case .installer(let url), .sideload(let url): return url
        }
    }

    var isInstaller: Bool {
        if case .installer = self { return true }
        return false
    }

    var isSideload: Bool {
        if case .sideload = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .none: return "Not installed"
        case .installer: return "Installed with FnMacAssistant"
        case .sideload: return "Sideloaded"
        }
    }

    static func detect(fileManager: FileManager = .default) -> FortniteInstallKind {
        let primary = URL(fileURLWithPath: primaryPath, isDirectory: true)
        if isInstallerApp(primary) {
            return .installer(primary)
        }
        for path in sideloadCandidatePaths {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                return .sideload(URL(fileURLWithPath: path, isDirectory: true))
            }
        }
        return .none
    }

    static func isInstallerApp(_ app: URL) -> Bool {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return false
        }
        return info["CFBundleIdentifier"] as? String == installerBundleIdentifier
    }

    var gameVersion: String? {
        guard let app = appURL else { return nil }
        let candidates: [String]
        switch self {
        case .installer:
            candidates = ["Contents/Resources/Fortnite.app/Info.plist"]
        default:
            candidates = [
                "Wrapper/FortniteClient-IOS-Shipping.app/Info.plist",
                "Info.plist",
                "Contents/Info.plist"
            ]
        }
        for relative in candidates {
            let url = app.appendingPathComponent(relative)
            if let data = try? Data(contentsOf: url),
               let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let version = info["CFBundleShortVersionString"] as? String {
                return version
            }
        }
        return nil
    }
}
