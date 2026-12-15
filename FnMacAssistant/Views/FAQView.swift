//
//  FAQView.swift
//  FnMacAssistant
//
//  Created by Isacucho on 02/04/26.
//

import SwiftUI

struct FAQView: View {
    @State private var expandedQuestionIDs: Set<String> = []

    private let items: [FAQItem] = [
        FAQItem(
            question: "I'm getting a connection or storage error when opening Fortnite.",
            answer: """
Fortnite downloads its game data in game the first time it opens.

1. Make sure Fortnite is installed from the Install section or patched in the Patch section.
2. Open Fortnite and let it finish downloading its content. Keep the window open until the download completes.
3. If the error persists, use "Repair installed Fortnite" in the Install section (installer copies) or apply the patch again (sideloaded copies).
"""
        ),
        FAQItem(
            question: "How do I update the game?",
            answer: """
Follow these steps to update Fortnite:

Installer copies (Install section):
1. Download the updated IPA from the Install section.
2. Click 'Install IPA'. The existing Fortnite.app is replaced and game data is kept.

Sideloaded copies (Patch section):
1. Download the updated IPA.
2. Install it through Sidelight, PlumeImpactor or Sideloadly using the same Apple ID you used previously.
3. On FnMacAssistant, go to the 'Patch' section and click on 'Apply Patch'.
4. If prompted, go to 'System Settings > Privacy & Security', scroll down and click on 'Open Anyway'.
"""
        ),
        FAQItem(
            question: "“Fortnite” cannot be opened because the developer did not intend for it to be run on this Mac.",
            answer: """
This error might appear 7 days after you first installed. This happens because sideloaded apps expire every 7 days. To fix this: 

1. Delete Fortnite.app from Applications.
2. Reinstall the IPA using Sideloadly or Sidelight.
3. Patch using FnMacAssistant.
4. Open Fortnite.
"""
        ),
        FAQItem(
            question: "FnMacAssistant cannot find Fortnite's container",
            answer: """
Launch Fortnite once, then quit it. In setup, click Check Again. If the container is still missing, click Select Fortnite Container and choose the individual Fortnite folder inside ~/Library/Containers. Its name may be a UUID.
"""
        ),
        FAQItem(
            question: "Fortnite keeps crashing even after patching",
            answer: """
This usually means your macOS version isn't supported. Update macOS and try again.
"""
        ),
        FAQItem(
            question: "Where do I get a Fortnite IPA?",
            answer: """
You can see what each IPA contains when selecting it in the Install section. You can also open the V3 Dashboard to install the App Store version with IPATool, or choose Import IPA to use a local file, selecting compatible tweaks before installing.
"""
        )
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection

                Text("Quick answers to common setup and troubleshooting questions.")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)

                ForEach(items) { item in
                    FAQCard(
                        item: item,
                        isExpanded: expandedQuestionIDs.contains(item.id)
                    ) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if expandedQuestionIDs.contains(item.id) {
                                expandedQuestionIDs.remove(item.id)
                            } else {
                                expandedQuestionIDs.insert(item.id)
                            }
                        }
                    }
                }

                Spacer()
            }
            .padding(24)
        }
    }
}

private struct FAQItem: Identifiable {
    let id: String
    let question: String
    let answer: String

    init(question: String, answer: String) {
        self.id = question
        self.question = question
        self.answer = answer
    }
}

private struct FAQCard: View {
    let item: FAQItem
    let isExpanded: Bool
    let onToggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(item.question)
                    .font(.headline)
                    .foregroundColor(.primary)
                Spacer()
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .foregroundColor(.secondary)
            }

            if isExpanded {
                Text(item.answer)
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(0.1))
        )
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture(perform: onToggle)
        .accessibilityAddTraits(.isButton)
    }
}

private extension FAQView {
    var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.15))
                    .frame(width: 42, height: 42)
                Image(systemName: "questionmark.circle.fill")
                    .foregroundColor(.accentColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("FAQ")
                    .font(.largeTitle)
                    .bold()
                Text("Common answers")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()
        }
    }
}
