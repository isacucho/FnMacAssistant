//
//  HomeView.swift
//  FnMacAssistant
//
//  Created by Isacucho on 03/02/26.
//

import SwiftUI
import AppKit

struct HomeView: View {
    private let githubURL = URL(string: "https://github.com/isacucho/FnMacAssistant")
    private let discordURL = URL(string: "https://discord.gg/nfEBGJBfHD")
    private let creditColumns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
    private let credits: [(name: String, role: String)] = [
        ("isacucho", "Main Developer"),
        ("rt2746 & Inventor", "FnMacTweak"),
        ("Sneakyf1shy", "fort-dl"),
        ("altermine", "Update Assistant"),
        ("VictorWads", "External drive support"),
        ("Jasonsika", "App icon")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                topSection
                supportSection
                creditsSection
            }
            .padding(24)
            .frame(maxWidth: 980, alignment: .leading)
        }
    }

    private var topSection: some View {
        HStack(alignment: .center, spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: 132, height: 132)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                Text("FnMacAssistant")
                    .font(.system(size: 42, weight: .bold))

                Text("Fortnite for Apple Silicon Macs.")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    if let discordURL {
                        socialLinkButton(
                            title: "Join the Discord",
                            systemImage: "person.2.fill",
                            tint: .blue,
                            destination: discordURL
                        )
                    }

                    if let githubURL {
                        socialLinkButton(
                            title: "Open GitHub",
                            systemImage: "chevron.left.forwardslash.chevron.right",
                            tint: .gray,
                            destination: githubURL
                        )
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.08))
        )
    }

    private var creditsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Credits")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.secondary)

            LazyVGrid(columns: creditColumns, alignment: .leading, spacing: 10) {
                ForEach(Array(credits.enumerated()), id: \.offset) { _, credit in
                    discreteCreditCell(name: credit.name, role: credit.role)
                }
            }
        }
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func discreteCreditCell(name: String, role: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Text(role)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.08))
        )
    }

    private var supportSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.green.opacity(0.16))
                        .frame(width: 24, height: 24)
                    Image(systemName: "heart.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.green)
                }

                Text("Support Development")
                    .font(.system(size: 18, weight: .semibold))
            }

            Text("If you appreciate FnMacAssistant, consider supporting continued development and support by using my creator code in the Item Shop or the Epic Games Store.")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text("Creator code")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)

                Text("ISACUCHO")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.green.opacity(0.14))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(Color.green.opacity(0.35), lineWidth: 1)
                    )
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.08))
        )
    }

    private func socialLinkButton(
        title: String,
        systemImage: String,
        tint: Color,
        destination: URL
    ) -> some View {
        Link(destination: destination) {
            HStack(spacing: 9) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.16))
                        .frame(width: 22, height: 22)
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint.opacity(0.95))
                }

                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.ultraThinMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(tint.opacity(0.28), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
