import SwiftUI
import AppKit

/// The Passwords window's card state (this toolchain has no `@State`): which half is showing, and
/// the Add/Edit sheet's draft. One per run of Sail, like the other window models.
@MainActor @Observable
final class CardsWindowModel {
    static let shared = CardsWindowModel()

    /// The Cards tab of the Passwords window.
    var showsCards = false
    /// The Add/Edit sheet.
    var editorOpen = false
    /// The saved card the sheet is changing, or nil when adding one.
    var editingID: UUID?
    var draft = Draft()

    struct Draft {
        var nickname = ""
        var holder = ""
        /// Digits only; the field shows them in groups of four.
        var number = ""
        var expMonth = 1
        var expYear = Calendar.current.component(.year, from: .now)
        var cvv = ""
    }

    /// Opens the sheet on a card, or empty for a new one.
    func openEditor(_ card: CardStore.Card?) {
        let now = Calendar.current.dateComponents([.year, .month], from: .now)
        editingID = card?.id
        draft = Draft(nickname: card?.nickname ?? "", holder: card?.holder ?? "",
                      number: card?.number ?? "", expMonth: card?.expMonth ?? now.month ?? 1,
                      expYear: card?.expYear ?? now.year ?? 0, cvv: card?.cvv ?? "")
        editorOpen = true
    }

    /// Closes the sheet and drops the draft, which holds a card number and its code.
    func closeEditor() {
        editorOpen = false
        editingID = nil
        draft = Draft()
    }

    /// This year through 20 more, or the card's own year when it's older (an expired card).
    var years: [Int] {
        let thisYear = Calendar.current.component(.year, from: .now)
        return Array(min(thisYear, draft.expYear)...(thisYear + 20))
    }
}

/// "Save card?" above the page after you pay with a new card. The same bar as SavePasswordBar, and
/// never on screen with it: one bar at a time.
struct SaveCardBar: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let pending = browser.pendingCardSave, browser.pendingSave == nil,
           !browser.focusOverlayOpen,
           browser.visibleTabs.contains(where: { $0.id == pending.tabID }) {
            HStack(spacing: Theme.Spacing.l) {
                Image(systemName: "creditcard.fill")
                    .font(Theme.Icons.font)
                    .foregroundStyle(Theme.mark(browser.space.color, scheme))
                    .accessibilityHidden(true)
                Text(pending.isUpdate ? "Update card?" : "Save card?")
                    .font(Theme.Fonts.rowEmphasis)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                // Only the brand and last four ever leave the vault.
                Text("\(pending.card.brand.displayName) •••• \(pending.card.last4) · \(pending.card.expiryText)")
                    .font(Theme.Fonts.detail)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                TextField("Nickname (optional)", text: Binding(
                    get: { browser.pendingCardSave?.card.nickname ?? "" },
                    set: { browser.pendingCardSave?.card.nickname = $0 }))
                    .textFieldStyle(.plain)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, Theme.Spacing.m)
                    .frame(width: 180, height: Theme.Icons.button - Theme.Spacing.xxs)
                    .wellSurface(radius: Theme.Radius.control)
                    .help("A name for this card, like “my debit card”")
                Spacer(minLength: 0)
                Button("Never for This Site") { browser.neverSaveCardsForPendingSite() }
                    .buttonStyle(.key)
                Button("Not Now") { browser.dismissCardSave() }
                    .buttonStyle(.key)
                // The deep (light-mode) mark keeps the white label readable in both appearances.
                Button(pending.isUpdate ? "Update" : "Save") {
                    browser.saveCardPending(nickname: browser.pendingCardSave?.card.nickname ?? "")
                }
                .buttonStyle(.key(prominent: Theme.markFill(browser.space.color)))
                .keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.m)
            .panelSurface(radius: Theme.Radius.sheet, elevation: 1)
            .padding(Theme.Spacing.l)
            .transition(Theme.Motion.slide(.top))
            .onAppear { prefillNickname(pending) }
            .onChange(of: pending.id) { _, _ in prefillNickname(pending) }
        }
    }

    /// An update starts with the nickname the saved card already has.
    private func prefillNickname(_ pending: Cards.PendingSave) {
        guard pending.isUpdate, (browser.pendingCardSave?.card.nickname ?? "").isEmpty,
              let existing = browser.cards.matching(number: pending.card.number) else { return }
        browser.pendingCardSave?.card.nickname = existing.nickname
    }
}

/// The Cards half of the Passwords window. Touch ID or your Mac password comes before every copy
/// or edit of a card; nothing here shows a number or a code.
struct CardsSection: View {
    @Environment(Browser.self) private var browser
    /// The window's search text; empty shows every card.
    let query: String

    private var model: CardsWindowModel { .shared }

    var body: some View {
        let _ = browser.cardsRevision  // a save or delete redraws the list
        let cards = filtered
        Group {
            if cards.isEmpty {
                emptyState
            } else {
                // On the tray colour with a hairline between rows, as the logins list is.
                List(cards) { card in
                    row(card)
                        .listRowBackground(Theme.tray)
                        .listRowSeparatorTint(Theme.hairline)
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: Binding(
            get: { model.editorOpen },
            set: { if !$0 { model.closeEditor() } }
        )) {
            CardEditor()
        }
    }

    private var filtered: [CardStore.Summary] {
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        let all = browser.cards.summaries()
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.nickname.lowercased().contains(query) || $0.holder.lowercased().contains(query)
                || $0.brand.displayName.lowercased().contains(query)
                || $0.label.lowercased().contains(query) || $0.last4.contains(query)
        }
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Spacing.s) {
            Text(query.isEmpty ? "No saved cards" : "No matches")
                .font(Theme.Fonts.heading)
                .foregroundStyle(Theme.text)
            Text("Sail offers to save a card after you pay with it, or add one here.")
                .font(Theme.Fonts.body).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ card: CardStore.Summary) -> some View {
        HStack(spacing: Theme.Spacing.l) {
            Image(systemName: "creditcard.fill")
                .font(Theme.Icons.font)
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(card.label).font(Theme.Fonts.row).foregroundStyle(Theme.text)
                HStack(spacing: Theme.Spacing.s) {
                    if !card.holder.isEmpty { Text(card.holder) }
                    Text(expired(card) ? "Expired" : "Expires \(card.expiryText)")
                        .monospacedDigit()
                        .foregroundStyle(expired(card) ? Theme.danger : Theme.textSecondary)
                }
                .font(Theme.Fonts.detail)
                .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Button("Copy Number") { copyNumber(card) }
                .buttonStyle(KeyButtonStyle(radius: Theme.Radius.control))
            Button("Edit…") { edit(card) }
                .buttonStyle(KeyButtonStyle(radius: Theme.Radius.control))
            Button(role: .destructive) { delete(card) } label: {
                Image(systemName: "trash").font(Theme.Icons.font).foregroundStyle(Theme.danger)
            }
            .buttonStyle(KeyButtonStyle(radius: Theme.Radius.control))
            .help("Delete this saved card")
            .accessibilityLabel("Delete this saved card")
        }
        .controlSize(.small)
        .padding(.vertical, Theme.Spacing.xs)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy Number") { copyNumber(card) }
            Button("Edit…") { edit(card) }
            Divider()
            Button("Delete…") { delete(card) }
        }
    }

    /// Copies the digits, then clears the pasteboard after a minute unless something else replaced it.
    private func copyNumber(_ card: CardStore.Summary) {
        Task { @MainActor in
            guard await browser.authenticateForCards(reason: "copy your card number") else { return }
            guard let number = browser.cards.card(id: card.id)?.number else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(number, forType: .string)
            let changeCount = pasteboard.changeCount
            try? await Task.sleep(for: .seconds(60))
            if NSPasteboard.general.changeCount == changeCount { NSPasteboard.general.clearContents() }
        }
    }

    /// The card's secrets come back only after Touch ID or the Mac password.
    private func edit(_ card: CardStore.Summary) {
        Task { @MainActor in
            guard await browser.authenticateForCards(reason: "edit your card") else { return }
            guard let saved = browser.cards.card(id: card.id) else { return }
            model.openEditor(saved)
        }
    }

    private func delete(_ card: CardStore.Summary) {
        let alert = NSAlert()
        alert.messageText = "Delete the saved card \(card.brand.displayName) •••• \(card.last4)?"
        alert.informativeText = "This can't be undone."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn {
            browser.cards.delete(id: card.id)
            browser.cardsChanged()
        }
    }

    /// A card is good through the end of its expiry month.
    private func expired(_ card: CardStore.Summary) -> Bool {
        let now = Calendar.current.dateComponents([.year, .month], from: .now)
        let year = now.year ?? 0, month = now.month ?? 1
        return card.expYear < year || (card.expYear == year && card.expMonth < month)
    }
}

/// Adds a card or changes one. Save stays off until the number passes the Luhn check, the expiry
/// is in the future and the code is 3 or 4 digits.
struct CardEditor: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @Bindable var model = CardsWindowModel.shared

    var body: some View {
        let problem = problem
        VStack(alignment: .leading, spacing: Theme.Spacing.l + Theme.Spacing.xxs) {
            Text(model.editingID == nil ? "Add Card" : "Edit Card")
                .font(Theme.Fonts.heading)
                .foregroundStyle(Theme.text)
            Form {
                LabeledContent("Nickname") {
                    TextField("Nickname", text: $model.draft.nickname, prompt: Text("Optional"))
                        .labelsHidden()
                        .settingsField()
                }
                LabeledContent("Name on Card") {
                    TextField("Name on Card", text: $model.draft.holder, prompt: Text("A. Patel"))
                        .labelsHidden()
                        .settingsField()
                }
                LabeledContent("Card Number") {
                    HStack(spacing: Theme.Spacing.m) {
                        TextField("Card Number", text: number, prompt: Text("4242 4242 4242 4242"))
                            .labelsHidden()
                            .settingsField()
                            .font(Theme.Fonts.body.monospacedDigit())
                        // The brand fills in as you type, from the leading digits.
                        Text(model.draft.number.isEmpty ? "" : brand.displayName)
                            .font(Theme.Fonts.detail)
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 118, alignment: .leading)
                    }
                }
                LabeledContent("Expiry") {
                    HStack(spacing: Theme.Spacing.m) {
                        Picker("Month", selection: $model.draft.expMonth) {
                            ForEach(1...12, id: \.self) { Text(String(format: "%02d", $0)).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 84)
                        Picker("Year", selection: $model.draft.expYear) {
                            ForEach(model.years, id: \.self) { Text(String($0)).tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 96)
                    }
                }
                LabeledContent("Security Code") {
                    SecureField("Security Code", text: code, prompt: Text("123"))
                        .labelsHidden()
                        .settingsField()
                }
            }
            .foregroundStyle(Theme.text)
            HStack(spacing: Theme.Spacing.xs) {
                // Not by colour alone: a problem gets a warning sign.
                if problem != nil {
                    Image(systemName: "exclamationmark.triangle.fill").font(Theme.Icons.small)
                }
                Text(problem ?? "The number and code are kept only in the encrypted card vault on this Mac.")
            }
            .font(Theme.Fonts.caption)
            .foregroundStyle(problem != nil ? Theme.danger : Theme.textSecondary)
            HStack(spacing: Theme.Spacing.m) {
                Spacer()
                Button("Cancel", role: .cancel) { model.closeEditor() }
                    .keyboardShortcut(.cancelAction)
                // The default action: its title in the Space's mark colour.
                Button(action: save) {
                    Text(model.editingID == nil ? "Add" : "Save")
                        .foregroundStyle(Theme.markText(browser.space.color, scheme))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isComplete)
            }
            .buttonStyle(.key)
        }
        .padding(SettingsLayout.margin)
        .frame(width: 440)
        .background(Theme.desk)
        .tint(Theme.mark(browser.space.color, scheme))
    }

    private var brand: CardStore.Brand { CardStore.Brand.of(model.draft.number) }

    /// What's wrong, or nil. Shown only for something typed: a half-typed number isn't an error yet.
    private var problem: String? {
        if model.draft.number.count >= 12 && !CardStore.luhnValid(model.draft.number) {
            return "Check the card number."
        }
        if isPastExpiry { return "This card's expiry date has passed." }
        if !model.draft.cvv.isEmpty && !(3...4).contains(model.draft.cvv.count) {
            return "The security code is 3 or 4 digits."
        }
        return nil
    }

    private var isPastExpiry: Bool {
        let now = Calendar.current.dateComponents([.year, .month], from: .now)
        let year = now.year ?? 0, month = now.month ?? 1
        return model.draft.expYear < year || (model.draft.expYear == year && model.draft.expMonth < month)
    }

    private var isComplete: Bool {
        CardStore.luhnValid(model.draft.number) && !isPastExpiry && (3...4).contains(model.draft.cvv.count)
    }

    /// The number stays as digits; the field shows it in groups of four.
    private var number: Binding<String> {
        Binding(get: { Self.grouped(model.draft.number) },
                set: { model.draft.number = String(CardStore.digits($0).prefix(19)) })
    }

    private var code: Binding<String> {
        Binding(get: { model.draft.cvv },
                set: { model.draft.cvv = String(CardStore.digits($0).prefix(4)) })
    }

    private static func grouped(_ digits: String) -> String {
        stride(from: 0, to: digits.count, by: 4).map { offset in
            let start = digits.index(digits.startIndex, offsetBy: offset)
            let end = digits.index(start, offsetBy: 4, limitedBy: digits.endIndex) ?? digits.endIndex
            return String(digits[start..<end])
        }
        .joined(separator: " ")
    }

    private func save() {
        var card = CardStore.makeCard(nickname: model.draft.nickname, holder: model.draft.holder,
                                      number: model.draft.number, expMonth: model.draft.expMonth,
                                      expYear: model.draft.expYear, cvv: model.draft.cvv)
        // Editing keeps the card's identity: the vault updates it rather than adding a second one.
        if let id = model.editingID, let existing = browser.cards.card(id: id) {
            card.id = existing.id
            card.created = existing.created
            card.modified = existing.modified
            card.lastUsed = existing.lastUsed
        }
        browser.cards.save(card)
        browser.cardsChanged()
        model.closeEditor()
    }
}
