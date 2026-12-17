//
//  FAQView.swift
//  FnMacAssistant
//
//  Created by Isacucho on 02/04/26.
//

import SwiftUI

struct FAQView: View {
    @State private var expandedQuestionIDs: Set<String> = []
    @State private var searchText = ""

    private let discordURL = URL(string: "https://discord.gg/nfEBGJBfHD")

    private let items: [FAQItem] = [
        FAQItem(
            category: .start,
            question: "What do I need to play Fortnite on my Mac?",
            answer: """
- A Mac with an Apple silicon (M-series) chip. Fortnite for iOS does not run on Intel Macs.
- macOS 15.1 or later. Beta versions of macOS are usually not supported.
- An Apple ID to download Fortnite from the App Store or to sideload. Installing a decrypted IPA you already have with **Direct Install** doesn’t need one.

Open **Setup…** on **Home** to choose an installation method and get the tools it needs.
"""
        ),
        FAQItem(
            category: .start,
            question: "Which IPA and tweaks should I use?",
            answer: """
On **Home**, the **IPA** menu chooses the source:
- **Latest from the App Store**: downloads the current version with IPATool and decrypts it with UnfairPlay.
- **Saved IPA**: a copy you saved earlier with **Save This IPA for Reinstalling**.
- **Choose IPA File…**: a decrypted IPA you already have. You can also drop an IPA on the window or press **Command + O**.

The **Tweaks** tab lists tweaks from the FnMacAssistant catalogue. The recommended tweaks are selected by default; FnMacTweak adds pointer lock with Left Option, a 120 FPS option, graphics presets and the P options menu.
"""
        ),
        FAQItem(
            category: .start,
            question: "How do I install Fortnite?",
            answer: """
1. Open **Home** and click **Setup…** to choose an installation method:
   - **Direct Install**: prepares Fortnite for this Mac and signs it locally.
   - **Sideload**: signs with your Apple ID through Sidelight.
   - **Export IPA**: creates a patched IPA for external signing tools.
2. Choose the IPA source and the tweaks you want.
3. Click **Install**. Progress appears in the status bar at the bottom of the window.
4. Open Fortnite with **Fortnite > Play Fortnite** (**Shift + Command + P**). It downloads its game data the first time it opens.
"""
        ),
        FAQItem(
            category: .start,
            question: "Setup or install fails with “FairPlay model registry has no model for selector”.",
            answer: """
This means UnfairPlay cannot decrypt the Fortnite IPA on this macOS build yet. The message usually says “portable-validation-required” for your macOS version.

1. Restart the Mac and open **FnMacAssistant** again.
2. Open **Setup…** and finish the UnfairPlay step.
3. Click **Install** again.
4. If the error comes back, update macOS to the latest version (macOS 27.4 or later has been validated) and repeat steps 2 and 3.
"""
        ),
        FAQItem(
            category: .start,
            question: "How do I update Fortnite?",
            answer: """
**Home** shows the installed version next to the latest App Store version. When a newer one is available, choose **Latest from the App Store** (or a newer IPA file) and click **Install** again. Your game data is kept.

Sideloaded copies: install the new IPA with the same Apple ID you used before.

Follow the Discord server to know when a game update is supported.
"""
        ),
        FAQItem(
            category: .start,
            question: "How much storage does Fortnite need?",
            answer: """
The app itself is about 500 MB. The game data Fortnite downloads on first launch is around 15 GB, and around 30 GB with HD textures. You can see what it uses in the **Data** tab.
"""
        ),
        FAQItem(
            category: .launch,
            question: "macOS says “FnMacAssistant is damaged and can’t be opened”.",
            answer: """
macOS shows this for apps downloaded outside the App Store that are not notarized. Move FnMacAssistant to Applications, then run this command in Terminal:

`xattr -dr com.apple.quarantine /Applications/FnMacAssistant.app`
"""
        ),
        FAQItem(
            category: .launch,
            question: "“Fortnite” cannot be opened because the developer did not intend for it to run on this Mac.",
            answer: """
This happens with sideloaded copies. Free Apple ID signing expires after 7 days. To fix it:

1. Delete Fortnite.app from Applications, and any duplicates such as Fortnite-1.
2. Reinstall the IPA with Sidelight, Sideloadly or PlumeImpactor.
3. Open Fortnite once and let it close by itself.
4. Apply the patch in FnMacAssistant, then open Fortnite again.

Copies installed with **Direct Install** are signed on your Mac and don’t expire.
"""
        ),
        FAQItem(
            category: .launch,
            question: "Fortnite crashes when I open it.",
            answer: """
- Update macOS to the latest supported release and restart your Mac. An unsupported macOS version is the most common cause.
- macOS betas are often not supported until a fix is released.
- Sideloaded copies: open Fortnite once before patching, then apply the patch and try again.
"""
        ),
        FAQItem(
            category: .launch,
            question: "Patching fails with “Operation not permitted”.",
            answer: """
FnMacAssistant needs permission to modify other apps:

1. Open System Settings > Privacy & Security > App Management.
2. Add FnMacAssistant and turn it on.
3. Quit and reopen FnMacAssistant, then apply the patch again.

If macOS blocks Fortnite afterwards, click **Open Anyway** in Privacy & Security.
"""
        ),
        FAQItem(
            category: .launch,
            question: "FnMacAssistant can’t find Fortnite’s container.",
            answer: """
1. Give FnMacAssistant Full Disk Access in System Settings > Privacy & Security > Full Disk Access, then reopen it.
2. Open Fortnite once, then quit it.
3. In Settings > Fortnite Container, click **Find Automatically**. If it is still missing, click **Select Manually…** and choose the Fortnite folder inside ~/Library/Containers. Its name may be a long ID.

A new container is usually created only when you sideload with a different Apple ID.
"""
        ),
        FAQItem(
            category: .gameplay,
            question: "Keyboard and mouse don’t work well, or the cursor disappears.",
            answer: """
Install with **FnMacTweak** selected in the **Tweaks** tab:
- Press **Left Option** to lock or unlock the pointer.
- Press **P** to open the options menu, for example to change mouse sensitivity.

Recent versions of the tweak need a short first-time setup. Follow the [FnMacTweak setup guide](https://fnmacassistant.gitbook.io/fnmacassistant-docs/fnmactweak-v4.0.0/first-time-setup).

Key bindings can’t be changed in game. Third-party tools such as Karabiner-Elements can remap keys.
"""
        ),
        FAQItem(
            category: .gameplay,
            question: "I can’t press the login button or close a popup.",
            answer: """
Controllers don’t work on the login screen, the terms screen or some popups. Use one of these:
- Press **Command + ,** in Fortnite, turn on **Touch Alternatives**, then hold **Option** to use your trackpad as a touchscreen.
- Install with FnMacTweak, which lets the mouse click mobile buttons.

If a notifications popup won’t close, quit and reopen Fortnite.
"""
        ),
        FAQItem(
            category: .gameplay,
            question: "The game is stuck at 30 FPS.",
            answer: """
The lobby always runs at 30 FPS. In a match, choose 60 or 120 FPS in Fortnite’s graphics settings. 120 FPS needs a 120 Hz display. If the option is missing, install with FnMacTweak, which unlocks it.
"""
        ),
        FAQItem(
            category: .data,
            question: "The in-game download fails or shows “Unable to connect to Epic servers” (ESP-CON-000).",
            answer: """
- Keep Fortnite open until the first download finishes.
- If it keeps failing, quit Fortnite and let the download continue in the background, then reopen the game when it is done.
- Check the storage in use in the **Data** tab.

If the problem started after a game update, ask on the Discord server. Fixes for new updates are shared there first.
"""
        ),
        FAQItem(
            category: .data,
            question: "Can I keep the game data on an external drive?",
            answer: """
Yes, when Fortnite is installed with FnMacTweak 1.0.3 or later.

1. Open Fortnite at least once after installing.
2. In Fortnite, press **P**, open the 🔗 tab, click **Select Fortnite data Folder** and choose an empty folder or one that already has Fortnite data.
3. In the **Data** tab, click **Select Folder and Move** and choose the same folder.

Use a fast drive. Slow drives can make Fortnite download files again or crash. If the drive is not connected, FnMacAssistant warns you at startup.
"""
        )
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerSection
                searchField

                if filteredItems.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)
                        Text("No answers match “\(searchText)”.")
                            .font(.headline)
                        Text("Try other words, or ask on Discord.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)
                } else {
                    ForEach(FAQCategory.allCases) { category in
                        let group = filteredItems.filter { $0.category == category }
                        if !group.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(category.title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 4)
                                ForEach(group) { item in
                                    FAQCard(item: item, isExpanded: isExpanded(item)) {
                                        toggle(item)
                                    }
                                }
                            }
                        }
                    }
                }

                footer
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    private var filteredItems: [FAQItem] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return items }
        return items.filter {
            $0.question.localizedCaseInsensitiveContains(query) || $0.answer.localizedCaseInsensitiveContains(query)
        }
    }

    private func isExpanded(_ item: FAQItem) -> Bool {
        expandedQuestionIDs.contains(item.id) || (!searchText.trimmingCharacters(in: .whitespaces).isEmpty && filteredItems.count <= 3)
    }

    private func toggle(_ item: FAQItem) {
        withAnimation(.easeInOut(duration: 0.2)) {
            if expandedQuestionIDs.contains(item.id) {
                expandedQuestionIDs.remove(item.id)
            } else {
                expandedQuestionIDs.insert(item.id)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search questions", text: $searchText)
                .textFieldStyle(.plain)
                .accessibilityLabel("Search the FAQ")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.08)))
    }

    @ViewBuilder
    private var footer: some View {
        if let discordURL {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text("Didn’t find your answer?")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Link("Ask on Discord", destination: discordURL)
                        .font(.callout.weight(.semibold))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Didn’t find your answer?")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Link("Ask on Discord", destination: discordURL)
                        .font(.callout.weight(.semibold))
                }
            }
            .padding(.top, 4)
            .padding(.leading, 4)
        }
    }
}

private enum FAQCategory: String, CaseIterable, Identifiable {
    case start
    case launch
    case gameplay
    case data

    var id: String { rawValue }

    var title: String {
        switch self {
        case .start: return "Getting started"
        case .launch: return "Opening and patching"
        case .gameplay: return "Controls and performance"
        case .data: return "Game data and storage"
        }
    }
}

private struct FAQItem: Identifiable {
    let id: String
    let category: FAQCategory
    let question: String
    let answer: String

    init(category: FAQCategory, question: String, answer: String) {
        self.id = question
        self.category = category
        self.question = question
        self.answer = answer
    }
}

private struct FAQCard: View {
    let item: FAQItem
    let isExpanded: Bool
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onToggle) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(item.question)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint(isExpanded ? "Hides the answer" : "Shows the answer")

            if isExpanded {
                Text(LocalizedStringKey(item.answer))
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.08))
        )
    }
}

private extension FAQView {
    var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "questionmark.circle.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 40, height: 40)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text("FAQ")
                    .font(.title2.weight(.bold))
                Text("Answers to the questions the community asks most.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer()
        }
    }
}
