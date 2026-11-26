// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum Labels {
    /// The label to file a new address under when the user is on `pageURL`:
    /// the site's host without "www.", e.g. "news.example.com". nil for pages
    /// that aren't websites (file:, about:, the browser's own pages).
    public static func label(forPage pageURL: String) -> String? {
        guard let components = URLComponents(string: pageURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = components.host?.lowercased(), !host.isEmpty
        else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// Used when there is no page or app to name the address after.
    public static func fallback(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "OneClick \(formatter.string(from: date))"
    }
}
