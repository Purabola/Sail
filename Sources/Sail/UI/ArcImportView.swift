import SwiftUI

/// File → Import from Arc…: shows what will be imported, then imports on request.
struct ArcImportView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.colorScheme) private var scheme

    /// The current Space's mark: the default button's title and the progress indicator.
    private var mark: Color { Theme.mark(browser.space.color, scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
            Text("Import from Arc")
                .font(Theme.Fonts.display())
                .foregroundStyle(Theme.text)

            if let done = browser.arcImportResult {
                Label(done, systemImage: "checkmark.circle.fill")
                    .font(Theme.Fonts.rowEmphasis)
                    .foregroundStyle(Theme.success)
                Text("Sign in to your sites again: logins and cookies stay in Arc.")
                    .foregroundStyle(Theme.textSecondary)
                HStack {
                    Spacer()
                    Button { dismissWindow(id: "arc-import") } label: { Text("Done").foregroundStyle(Theme.markText(browser.space.color, scheme)) }
                        .keyboardShortcut(.defaultAction)
                }
            } else if let error = browser.arcImportError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.Fonts.rowEmphasis)
                    .foregroundStyle(Theme.warning)
                HStack { Spacer(); Button("Close") { dismissWindow(id: "arc-import") } }
            } else if let plan = browser.arcImportPlan {
                preview(plan)
            } else {
                ProgressView().tint(mark).frame(maxWidth: .infinity)
            }
        }
        .font(Theme.Fonts.body)
        .buttonStyle(.key)
        .padding(ArcImportLayout.margin)
        .frame(width: ArcImportLayout.width)
        .background(Theme.desk)
        .onAppear { browser.loadArcImportPlan() }
    }

    @ViewBuilder private func preview(_ plan: ArcImport) -> some View {
        Text("These Spaces will be added to Sail with their pinned tabs, folders, Today tabs, split views and tab names:")
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        // The Spaces as rows in a tray; each Space's colour only marks its icon.
        VStack(spacing: 0) {
            ForEach(Array(plan.spaces.enumerated()), id: \.offset) { index, space in
                let color = Theme.mark(Color(hex: space.colorHex), scheme)
                if index > 0 {
                    Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, ArcImportLayout.rowInset)
                }
                HStack(spacing: Theme.Spacing.m + Theme.Spacing.xxs) {
                    Image(systemName: SpaceSymbol.from(space.icon))
                        .font(Theme.Icons.font)
                        .foregroundStyle(color)
                        .frame(width: Theme.Icons.button, height: Theme.Icons.button)
                        .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: Theme.Radius.key, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(space.name).font(Theme.Fonts.rowEmphasis).foregroundStyle(Theme.text)
                        Text(summary(space, plan: plan)).font(Theme.Fonts.caption).monospacedDigit().foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    if space.profileKey != "default" {
                        Text("Profile: Arc \(space.profileKey)").font(Theme.Fonts.caption).foregroundStyle(Theme.textSecondary)
                    }
                }
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, Theme.Spacing.s)
            }
        }
        .traySurface()
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(browser.arcImportReplacesSpaces
                 ? "Sail's current Spaces are empty, so they'll be replaced."
                 : "Your current Sail Spaces stay; these are added after them.")
            Text("Not imported: logins and cookies (Arc keeps them encrypted, so you'll sign in again)"
                 + (plan.skippedEasels > 0 ? ", and \(plan.skippedEasels) easel\(plan.skippedEasels == 1 ? "" : "s")." : "."))
            Text("Arc's own files aren't changed.")
        }
        .font(Theme.Fonts.detail)
        .foregroundStyle(Theme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        HStack {
            Button("Cancel") { dismissWindow(id: "arc-import") }
            Spacer()
            Button { browser.runArcImport() } label: { Text("Import").foregroundStyle(Theme.markText(browser.space.color, scheme)) }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func summary(_ space: ArcImport.Space, plan: ArcImport) -> String {
        var pinnedTabs = 0, folders = 0
        for node in space.pinned {
            switch node {
            case .tab: pinnedTabs += 1
            case .folder(_, let tabs): folders += 1; pinnedTabs += tabs.count
            }
        }
        var parts = ["\(pinnedTabs) pinned", "\(space.today.count) in Today"]
        if folders > 0 { parts.append("\(folders) folder\(folders == 1 ? "" : "s")") }
        if !space.splits.isEmpty { parts.append("\(space.splits.count) split view\(space.splits.count == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}

/// Sizes in the Import from Arc window.
private enum ArcImportLayout {
    static let width: CGFloat = 460
    /// Window margin (22 before; on the 4 pt grid now).
    static let margin = Theme.Spacing.xxl
    /// Hairlines start under the row's text, past the icon.
    static let rowInset = Theme.Spacing.m + Theme.Icons.button + Theme.Spacing.m + Theme.Spacing.xxs
}

extension Browser {
    func loadArcImportPlan() {
        arcImportResult = nil
        arcImportError = nil
        do {
            arcImportPlan = try ArcImport.load()
            if arcImportPlan?.spaces.isEmpty == true { arcImportError = "Arc has no Spaces to import." }
        } catch {
            arcImportError = error.localizedDescription
        }
    }

    func runArcImport() {
        guard let plan = arcImportPlan else { return }
        let (spaceCount, tabCount) = importFromArc(plan)
        arcImportResult = "Imported \(spaceCount) Space\(spaceCount == 1 ? "" : "s") and \(tabCount) tabs."
        arcImportPlan = nil
    }
}
