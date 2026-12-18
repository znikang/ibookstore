import SwiftUI
import UIKit
import ImageIO
import CryptoKit

/// 封面圖片快取：下載一次就存到本機，之後離線也看得到。
/// 以網址當鍵值；要換封面圖時請換檔名或加上 `?v=2` 之類的參數。
///
/// 記憶體：進 RAM 的那張一律降採樣到 `maxCoverPixel` 上限（書架是小格子，不需要原解析度），
/// 磁碟仍存原圖。NSCache 依「位元組成本」淘汰，不只依張數。
actor CoverCache {
    static let shared = CoverCache()

    /// 進記憶體的封面長邊上限（像素）。手機 6 欄、iPad 10 欄的小縮圖，400 px 已足夠銳利。
    private static let maxCoverPixel: CGFloat = 400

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
        memory.totalCostLimit = 40 * 1024 * 1024   // 約 40 MB：依記憶體淘汰，壓力大時自動清
    }

    func image(for url: URL) async -> UIImage? {
        if let cached = memory.object(forKey: url as NSURL) { return cached }

        let file = directory.appendingPathComponent(Self.key(for: url))
        if let data = try? Data(contentsOf: file), let image = Self.downsample(data) {
            memory.setObject(image, forKey: url as NSURL, cost: Self.cost(image))
            return image
        }

        if let running = inFlight[url] { return await running.value }

        let task = Task<UIImage?, Never> {
            guard let result = try? await URLSession.shared.data(from: url) else { return nil }
            let (data, response) = result
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
            guard let image = Self.downsample(data) else { return nil }
            try? data.write(to: file, options: .atomic)   // 磁碟存原圖
            return image
        }
        inFlight[url] = task
        let image = await task.value
        inFlight[url] = nil
        if let image { memory.setObject(image, forKey: url as NSURL, cost: Self.cost(image)) }
        return image
    }

    /// 用 ImageIO 直接解碼成不超過 `maxCoverPixel` 的縮圖，不把原圖全解析度載進記憶體。
    private static func downsample(_ data: Data, maxPixel: CGFloat = maxCoverPixel) -> UIImage? {
        let srcOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOptions) else {
            return UIImage(data: data)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cg)
    }

    /// NSCache 的成本 = 解碼後點陣的位元組數。
    private static func cost(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 1 }
        return cg.bytesPerRow * cg.height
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
                // 不管圖是不是書本比例（例如 60×60 的方形小圖、App 圖示），都整張鋪滿封面框，
                // 但用 scaledToFit 不裁切；留白的部分用跟書架一樣的底色，不再用 IconCover
                // 的彩色色塊置中顯示。
                Color("ShelfBackground")
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .transition(.opacity)
            }
        }
        .task(id: url) {
            let loaded = await CoverCache.shared.image(for: url)
            withAnimation(.easeOut(duration: 0.2)) { image = loaded }
        }
    }
}
