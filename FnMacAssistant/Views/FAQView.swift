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
- An Apple ID only if you sideload or download from the App Store in the Dashboard. Installing from Versions doesn’t need one.

On macOS 26.4 or later, use a Regular or Tweak IPA. The Clean IPA does not work there.
"""
        ),
        FAQItem(
            category: .start,
            question: "Which version should I pick?",
            answer: """
Open **Versions** and pick the one marked **Recommended**. It is the newest build tested with FnMacAssistant. Builds marked **Untested** may not work.

Builds come in different types. The type is shown next to each version, and its notes explain what it includes. The most common are:
- **Regular**: macOS fullscreen patch and no device restriction.
- **Tweak**: everything in Regular plus FnMacTweak (pointer lock with Left Option, 120 FPS option, graphics presets and the P options menu).
- **Clean**: the unmodified IPA. Useful for debugging; it may show black bars.
"""
        ),
        FAQItem(
            category: .start,
            question: "How do I install Fortnite?",
            answer: """
1. Open **Versions**, select a version and click **Download**.
2. When the download finishes, click **Install**. The Home button does the same for the selected version.
3. Click **Play** on Home. Fortnite downloads its game data the first time it opens.

The Dashboard offers other methods: **Sideload** (signs with your Apple ID through Sidelight), **Direct Install** (downloads from the App Store with IPATool) and **Export IPA** (for external signing tools).
"""
        ),
        FAQItem(
            category: .start,
            question: "How do I update Fortnite?",
            answer: """
When a newer recommended version is available, Home shows **Update to …**. Click it to download and install the update. Your game data is kept.

Sideloaded copies: install the new IPA with the same Apple ID you used before, then open **Patch** and click **Apply Patch**.

New versions appear after each game update once they have been prepared and tested. Follow the Discord server to know when they are ready.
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

Copies installed from Versions are signed on your Mac and don’t expire.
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
Use the **Tweak** IPA. It includes FnMacTweak:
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
- Use the Tweak IPA, which lets the mouse click mobile buttons.

If a notifications popup won’t close, quit and reopen Fortnite.
"""
        ),
        FAQItem(
            category: .gameplay,
            question: "The game is stuck at 30 FPS.",
            answer: """
The lobby always runs at 30 FPS. In a match, choose 60 or 120 FPS in Fortnite’s graphics settings. 120 FPS needs a 120 Hz display. If the option is missing, use the Tweak IPA, which unlocks it.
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
Yes, with an IPA that includes FnMacTweak 1.0.3 or later (Tweak IPAs after 39.11).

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
            .padding(24)
            .frame(maxWidth: 860, alignment: .leading)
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
            HStack(spacing: 8) {
                Text("Didn’t find your answer?")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Link("Ask on Discord", destination: discordURL)
                    .font(.callout.weight(.semibold))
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
            }

            Spacer()
        }
    }
}
