import SwiftUI

/// Settings › Privacy › Website Notifications: every site you've answered, allowed or not. Remove
/// one and the site asks again the next time it wants to show notifications.
struct NotificationSitesSection: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        Section {
            let sites = browser.settings.notificationSites
                .map { (origin: $0.key, name: SiteNotifications.displayName($0.key), allowed: $0.value) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if sites.isEmpty {
                Text("No sites have asked to show notifications.").foregroundStyle(Theme.textSecondary)
            } else {
                ForEach(sites, id: \.origin) { site in
                    HStack {
                        Text(site.name)
                        Spacer()
                        Text(site.allowed ? "Allowed" : "Not allowed").foregroundStyle(Theme.textSecondary)
                        Button("Remove") { SiteNotifications.shared?.forget(site.origin) }
                            .controlSize(.small)
                    }
                }
            }
        } header: {
            Text("Website Notifications")
        } footer: {
            Text("Sites like Gmail and Calendar ask before showing notifications. Remove a site and it asks again. Clicking a notification opens its tab.")
                .foregroundStyle(Theme.textSecondary)
        }
    }
}
