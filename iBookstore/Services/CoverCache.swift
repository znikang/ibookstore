import SwiftUI
import UIKit
import CryptoKit

/// 封面圖片快取：下載一次就存到本機，之後離線也看得到。
/// 以網址當鍵值；要換封面圖時請換檔名或加上 `?v=2` 之類的參數。
actor CoverCache {
    static let shared = CoverCache()

    private let memory = NSCache<NSURL, UIImage>()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private let directory: URL

    init() {
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var dir = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        memory.countLimit = 200
    }

    func image(for url: URL) async -> UIImage? {
        if let cached = memory.object(forKey: url as NSURL) { return cached }

        let file = directory.appendingPathComponent(Self.key(for: url))
        if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
            memory.setObject(image, forKey: url as NSURL)
            return image
        }

        if let running = inFlight[url] { return await running.value }

        let task = Task<UIImage?, Never> {
            guard let result = try? await URLSession.shared.data(from: url) else { return nil }
            let (data, response) = result
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            guard let image = UIImage(data: data) else { return nil }
            try? data.write(to: file, options: .atomic)
            return image
        }
        inFlight[url] = task
        let image = await task.value
        inFlight[url] = nil
        if let image { memory.setObject(image, forKey: url as NSURL) }
        return image
    }

    private static func key(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

/// 顯示快取過的封面；還沒載入或載入失敗時是透明的（底下會露出自動產生的封面）。
struct CachedCoverImage: View {
    let url: URL
    var book: RemoteBook? = nil
    @State private var image: UIImage? = nil

    var body: some View {
        ZStack {
            if let image {
                if let book, !IconCover.isBookShaped(image) {
                    // 方形、小圖：當成圖示放在色塊中間
                    IconCover(image: image, book: book).transition(.opacity)
                } else {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                }
            }
        }
        .task(id: url) {
            let loaded = await CoverCache.shared.image(for: url)
            withAnimation(.easeOut(duration: 0.2)) { image = loaded }
        }
    }
}
