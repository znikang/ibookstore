import Foundation

/// 「掃 QR Code 設定書單」的連結格式：
///
///     ibookstore://setup?catalog=<書單網址（URL 編碼）>
///
/// 用 iPhone 相機 App 掃到這種 QR Code 會直接打開 I我家書架。
/// App 內的掃描器也接受直接是 https 書單網址的 QR Code。
enum SetupLink {
    static let scheme = "ibookstore"

    /// 從 QR Code 的文字內容取出書單網址；不是書單設定就回傳 nil。
    static func catalogURL(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return nil }
        return catalogURL(from: url)
    }

    /// 從開啟 App 的網址（或一般網址）取出書單網址。
    static func catalogURL(from url: URL) -> String? {
        if url.scheme?.lowercased() == scheme {
            guard url.host?.lowercased() == "setup",
                  let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?
                    .first(where: { $0.name == "catalog" })?
                    .value
            else { return nil }
            return validatedWebURL(value)
        }
        return validatedWebURL(url.absoluteString)
    }

    /// 只接受 http / https 且有主機名稱的網址。
    private static func validatedWebURL(_ string: String) -> String? {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty
        else { return nil }
        return url.absoluteString
    }

    /// 是不是 Wi-Fi 的 QR Code（WIFI:T:WPA;S:...;P:...;;）。
    static func isWiFiCode(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("WIFI:")
    }
}
