import Foundation

struct ReleaseNote: Identifiable, Hashable {
    enum Tag: String, Hashable {
        case new = "New"
        case update = "Update"
        case bugFix = "Bug fix"
    }

    struct Entry: Hashable {
        let tag: Tag
        let text: String
    }

    let product: String
    let version: String
    let date: String?
    let isUnreleased: Bool
    let entries: [Entry]

    var id: String { product + " " + version }

    var parsedDate: Date? {
        guard let date else { return nil }
        return Self.isoFormatter.date(from: date)
    }

    var displayDate: String? {
        guard let parsedDate else { return nil }
        return Self.displayFormatter.string(from: parsedDate)
    }

    var groupTitle: String {
        if isUnreleased { return "Unreleased" }
        guard let parsedDate else { return "Undated" }
        return Self.monthFormatter.string(from: parsedDate)
    }

    private static let isoFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let displayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "MMM d, yyyy"
        return formatter
    }()

    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "MMMM yyyy"
        return formatter
    }()
}

struct ReleaseGroup: Identifiable {
    let title: String
    let releases: [ReleaseNote]

    var id: String { title }
}

enum ReleaseNotes {
    static var groups: [ReleaseGroup] {
        var result: [ReleaseGroup] = []
        for release in all {
            if let last = result.last, last.title == release.groupTitle {
                result[result.count - 1] = ReleaseGroup(title: last.title, releases: last.releases + [release])
            } else {
                result.append(ReleaseGroup(title: release.groupTitle, releases: [release]))
            }
        }
        return result
    }

    static let all: [ReleaseNote] = [
        ReleaseNote(
            product: "FnMacAssistant",
            version: "3.0.0",
            date: nil,
            isUnreleased: true,
            entries: [
                .init(tag: .new, text: "New top bar layout with a brand menu, back and forward navigation and section tabs. It replaces the side navigation rail."),
                .init(tag: .new, text: "Dashboard with the guided setup for IPATool, UnfairPlay, Direct Install and Sidelight. It replaces the separate Install section."),
                .init(tag: .new, text: "A release notes window opens at launch when a new version is available or when this version's notes have not been shown yet."),
                .init(tag: .update, text: "Home, Dashboard and Data are the main tabs and the app opens on Home. Home shows the installed and App Store versions with one button to play, install or update, plus the FAQ shortcut, community links and credits. The Versions tab has been removed."),
                .init(tag: .bugFix, text: "Setup is only marked complete when UnfairPlay is enrolled for App Store downloads and, for sideloading, Sidelight is signed in. The setup sheet reopens at the missing step at launch."),
                .init(tag: .new, text: "Credits and community links (Discord, GitHub, guide and the creator code) are on Home and in a Credits popover at the bottom of the window."),
                .init(tag: .update, text: "The Dashboard IPA choice is a single menu: latest App Store version, a saved IPA or an IPA file. Install IPA from File… (Command-O) and dropping an IPA on the window use it."),
                .init(tag: .update, text: "The FAQ is searchable and covers the most common install, launch, controls and storage questions."),
                .init(tag: .new, text: "Releases timeline with the version history grouped by month."),
                .init(tag: .update, text: "Update Assistant and Game Assets have been removed."),
                .init(tag: .update, text: "Dashboard progress appears in the bottom status bar."),
                .init(tag: .bugFix, text: "The Releases tab no longer reappears on every launch. It is shown only while release notes are open.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.1.4",
            date: "2026-12-12",
            isUnreleased: false,
            entries: [
                .init(tag: .update, text: "The base compatibility library is pinned to FnMacBypass V44.11.2. Its SHA-256 is read from the release checksum and verified before the library is staged; a missing or mismatching checksum stops the installation."),
                .init(tag: .update, text: "The library is still installed as Frameworks/FnMacBypass-V44.10.1.dylib, the name the game executable links. Installation and Repair Base Library use the same verified download."),
                .init(tag: .new, text: "V44.11.2 adds the PC profile option. Its voice-site redirect currently fails at runtime and the rest of this bypass has not been verified in game.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.1.3",
            date: "2026-12-10",
            isUnreleased: false,
            entries: [
                .init(tag: .new, text: "Settings → Installer updates → Check Runtime Updates… checks the selected Fortnite against the latest signed public release, independently of the installer check."),
                .init(tag: .update, text: "A runtime check can run while the game is open. Installing requires confirmation and a closed game, replaces only runtime components transactionally and keeps the previous app as a backup."),
                .init(tag: .update, text: "Automatic installer and startup-runtime update checks are eligible every two hours instead of six. Manual checks bypass the interval."),
                .init(tag: .bugFix, text: "A failed or unverified manifest check no longer advances the last-successful-check timestamp.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.1.2",
            date: "2026-12-10",
            isUnreleased: false,
            entries: [
                .init(tag: .new, text: "Tested IPA identities are fetched from the signed TestedIPAs registry, with a verified bundled seed and last-good cache as offline fallback."),
                .init(tag: .new, text: "Keep running when switching apps in fullscreen, enabled by default. A live fullscreen game-switch test is still pending."),
                .init(tag: .update, text: "Exact game-version and SHA-256 pairs remain mandatory unless experimental installation is enabled. Invalid, tampered or older registry revisions do not broaden acceptance."),
                .init(tag: .update, text: "The updated catalog KBM 44.00.1 executable was validated for installer preparation."),
                .init(tag: .update, text: "The installer VSync and frame-pacing checkbox and automatic startup INI changes were removed. Change these settings inside Fortnite.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.1.1",
            date: "2026-12-10",
            isUnreleased: false,
            entries: [
                .init(tag: .new, text: "Settings → Repair installed Fortnite updates the base library of an existing managed Fortnite.app without an IPA or asset redownload, keeping the previous app as a hidden backup."),
                .init(tag: .update, text: "The managed base library replaces Frameworks/FnMacBypass-V44.10.1.dylib. User-selected Advanced dylibs stay separate in Frameworks/FnMacOptional/."),
                .init(tag: .bugFix, text: "Corrects the 2.1.0 merge: the base library download from the fixed HTTPS URL is active again, with SHA-256, size and ARM64 validation and no silent fallback.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.1.0",
            date: "2026-12-10",
            isUnreleased: false,
            entries: [
                .init(tag: .new, text: "Use my IPA → Advanced lets you add your own local ARM64 dylibs before installing. There is no predefined dylib catalog or automatic download."),
                .init(tag: .new, text: "Selected dylibs are copied into Frameworks/FnMacOptional/, linked and locally signed. Up to eight libraries, 64 MiB each and 128 MiB in total."),
                .init(tag: .update, text: "Integrates AlexGRDev's v2.0.9 source while preserving the Glass Tabs interface and signed auto-update support."),
                .init(tag: .update, text: "Advanced, Compatibility profile, Diagnostics and Installer updates share a native disclosure header with a full-width click area and keyboard activation."),
                .init(tag: .update, text: "The enlarged Glass Tabs interface uses real font, control and layout metrics, keeping text sharp.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.0.9",
            date: "2026-12-10",
            isUnreleased: false,
            entries: [
                .init(tag: .new, text: "Tools/SyncBypass.sh publishes the latest verified bypass from FnMacNativePort as a bypass-VX.Y.Z release. The bypass published at the time (V44.10.2) had not been verified in game."),
                .init(tag: .update, text: "Signed update manifests are accepted when they validate with either embedded Ed25519 key."),
                .init(tag: .bugFix, text: "The title bar and its traffic-light buttons stay visible by default. The KBM tweak no longer forces borderless mode at launch.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.0.8",
            date: "2026-12-10",
            isUnreleased: false,
            entries: [
                .init(tag: .update, text: "Update Assets is temporarily removed until it is ready."),
                .init(tag: .update, text: "Install Fortnite, Use my IPA, Settings, compatibility profiles and signed auto-updates remain available. Existing game downloads and data are untouched.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.0.7",
            date: "2026-12-10",
            isUnreleased: false,
            entries: [
                .init(tag: .new, text: "Local-network usage text, controller support metadata and the games category are added to the Fortnite launcher template."),
                .init(tag: .update, text: "The launcher template, installed outer app and game signing now use consistent sandbox, network and library-validation entitlements.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.0.6",
            date: "2026-12-10",
            isUnreleased: false,
            entries: [
                .init(tag: .update, text: "The installation and data-folder disclosure is now a full-width button."),
                .init(tag: .bugFix, text: "Update Assets detects managed game-data folders from its display log when container metadata is unavailable, offers a chooser for ambiguous folders and remembers the selection."),
                .init(tag: .bugFix, text: "Update Assets follows startup log rotation and truncation instead of stopping.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.0.5",
            date: "2026-12-10",
            isUnreleased: false,
            entries: [
                .init(tag: .new, text: "Update Assets for requested game-resource downloads, with pause, cancel and closed-game batch application. Based on FnMacAssistant's Update Assistant."),
                .init(tag: .bugFix, text: "The active named com.epicgames.FortniteGame container is discovered as well as UUID containers."),
                .init(tag: .bugFix, text: "The session bridge connection grace period is limited to process startup. Later calls fail promptly and recover when the listener returns.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.0.4",
            date: "2026-12-10",
            isUnreleased: false,
            entries: [
                .init(tag: .new, text: "Manual Apply Profile can refresh the window component from an earlier same-build preview without downloading the IPA again."),
                .init(tag: .update, text: "A smaller landscape game window keeps its current size on startup."),
                .init(tag: .update, text: "Discord Rich Presence skips unrelated log messages, reducing launcher CPU work.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.0.3",
            date: "2026-12-10",
            isUnreleased: false,
            entries: [
                .init(tag: .new, text: "Install Fortnite, Use my IPA and Settings use the Glass Tabs layout. Download & Install has a dedicated transfer screen with progress, pause, resume and cancel."),
                .init(tag: .update, text: "Title-bar and control changes are coalesced once per run-loop turn, and temporary profiles refresh the drawable only on window events.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.0.2",
            date: "2026-12-09",
            isUnreleased: false,
            entries: [
                .init(tag: .new, text: "Tested Fortnite 44.00.1 Regular, Tweaked and KBM installation support."),
                .init(tag: .new, text: "Allow untested Fortnite IPAs (experimental) in Settings, off by default."),
                .init(tag: .new, text: "Optional Launch & Record, Mark Stutter, Stop & Save and Show Report diagnostics."),
                .init(tag: .update, text: "Signed compatibility updates declare the game versions they support, and Apply Profile can refresh older bundled runtime components."),
                .init(tag: .update, text: "The Latest Version label keeps hotfix components such as 44.00.1."),
                .init(tag: .bugFix, text: "The IPA drop-area icon is correctly sized and proportional.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.0.1",
            date: "2026-12-09",
            isUnreleased: false,
            entries: [
                .init(tag: .new, text: "1.6.1, 1.6.2 and 1.6.3 (Temporary) window-method profiles, for seven profile choices in total."),
                .init(tag: .update, text: "Profile schema 3 enables the native title-area choices through a component-only update."),
                .init(tag: .bugFix, text: "The download bar fills proportionally to the received bytes and matches the percentage label. Unknown-size transfers use a spinner.")
            ]
        ),
        ReleaseNote(
            product: "FnMacInstaller",
            version: "2.0.0",
            date: "2026-12-09",
            isUnreleased: false,
            entries: [
                .init(tag: .new, text: "Redesigned Install Fortnite, Use your IPA and Settings interface."),
                .init(tag: .new, text: "Direct catalog downloads with progress, pause and cancel controls."),
                .init(tag: .new, text: "Tested Regular, Tweaked and KBM variants and compatibility profiles, including 1.6.4 (Temporary).")
            ]
        )
    ]
}
