import SwiftUI

/// File → Import from Arc…: shows what will be imported, then imports on request.
struct ArcImportView: View {
    @Environment(Browser.self) private var browser
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Import from Arc").font(.title2.weight(.semibold))

            if let done = browser.arcImportResult {
                Label(done, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Sign in to your sites again: logins and cookies stay in Arc.")
                    .foregroundStyle(.secondary)
                HStack { Spacer(); Button("Done") { dismissWindow(id: "arc-import") }.keyboardShortcut(.defaultAction) }
            } else if let error = browser.arcImportError {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                HStack { Spacer(); Button("Close") { dismissWindow(id: "arc-import") } }
            } else if let plan = browser.arcImportPlan {
                preview(plan)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onAppear { browser.loadArcImportPlan() }
    }

    @ViewBuilder private func preview(_ plan: ArcImport) -> some View {
        Text("These Spaces will be added to Sail with their pinned tabs, folders, Today tabs, split views and tab names:")
            .foregroundStyle(.secondary)
        VStack(spacing: 6) {
            ForEach(Array(plan.spaces.enumerated()), id: \.offset) { _, space in
                HStack(spacing: 10) {
                    Image(systemName: SpaceSymbol.from(space.icon))
                        .foregroundStyle(Color(hex: space.colorHex))
                        .frame(width: 28, height: 28)
                        .background(Color(hex: space.colorHex).opacity(0.3), in: RoundedRectangle(cornerRadius: 7))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(space.name).font(.headline)
                        Text(summary(space, plan: plan)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if space.profileKey != "default" {
                        Text("Profile: Arc \(space.profileKey)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        VStack(alignment: .leading, spacing: 4) {
            Text(browser.arcImportReplacesSpaces
                 ? "Sail's current Spaces are empty, so they'll be replaced."
                 : "Your current Sail Spaces stay; these are added after them.")
            Text("Not imported: logins and cookies (Arc keeps them encrypted, so you'll sign in again)"
                 + (plan.skippedEasels > 0 ? ", and \(plan.skippedEasels) easel\(plan.skippedEasels == 1 ? "" : "s")." : "."))
            Text("Arc's own files aren't changed.")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        HStack {
            Button("Cancel") { dismissWindow(id: "arc-import") }
            Spacer()
            Button("Import") { browser.runArcImport() }.keyboardShortcut(.defaultAction)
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
