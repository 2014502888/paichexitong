import Foundation
import UIKit

/// 条码生成/二维码磁盘缓存。
/// - 生成后全量预写，详情页读盘优先，滑动不再现算
/// - 自然日过期：跨天后首次进 App / 模块 / 历史时，把旧目录整体改名成 trash、新建空目录，再后台删除旧目录
final class DanhaoImageCache {

    static let shared = DanhaoImageCache()

    private let fm = FileManager.default
    private let queue = DispatchQueue(label: "com.gongzuozhushou.danhao.image-cache", qos: .utility)
    private let imageDir: URL
    private let manifestURL: URL

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private var todayString: String {
        Self.dayFormatter.string(from: Date())
    }

    private init() {
        let caches = (try? FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.temporaryDirectory
        imageDir = caches.appendingPathComponent("DanhaoBarcodeImages", isDirectory: true)
        manifestURL = caches.appendingPathComponent("DanhaoBarcodeManifest.json")
        try? fm.createDirectory(at: imageDir, withIntermediateDirectories: true)
    }

    // MARK: - 读盘

    /// 磁盘 PNG 是按像素存的，读回来必须按屏幕 scale 重建 UIImage，
    /// 否则 size 会变成像素尺寸（3 倍大），详情页按 pointSize 布局时会把图撑出屏幕。
    func loadImage(key: String, scale: CGFloat) -> UIImage? {
        let url = imageDir.appendingPathComponent(key + ".png")
        guard fm.fileExists(atPath: url.path) else { return nil }
        guard let raw = UIImage(contentsOfFile: url.path), let cg = raw.cgImage else { return nil }
        return UIImage(cgImage: cg, scale: scale, orientation: .up)
    }

    // MARK: - 写盘

    /// 详情页现算出来的图，异步补写盘
    func saveImage(_ image: UIImage, key: String) {
        queue.async {
            self.writeImageIfNeeded(image, key: key)
        }
    }

    /// 生成后全量预写：把所有单号的条码 + 二维码都渲染并落盘
    func prepare(codes: [String], barcodeWidth: CGFloat, qrSide: CGFloat, scale: CGFloat) {
        guard !codes.isEmpty else { return }
        let snapshot = codes
        queue.async {
            self.resetIfExpired()
            for code in snapshot {
                let barcodeKey = DanhaoImageCache.barcodeKey(
                    code: code,
                    maxWidthPt: barcodeWidth,
                    heightPt: 96,
                    scale: scale
                )
                if !self.exists(key: barcodeKey),
                   let output = DanhaoBarcodeRenderer.code128(
                       code,
                       maxWidthPt: barcodeWidth,
                       heightPt: 96,
                       displayScale: scale,
                       persistToDisk: false
                   ) {
                    self.writeImageIfNeeded(output.image, key: barcodeKey)
                }

                let qrKey = DanhaoImageCache.qrKey(code: code, sidePt: qrSide, scale: scale)
                if !self.exists(key: qrKey),
                   let output = DanhaoBarcodeRenderer.qr(
                       code,
                       sidePt: qrSide,
                       displayScale: scale,
                       persistToDisk: false
                   ) {
                    self.writeImageIfNeeded(output.image, key: qrKey)
                }
            }
            self.writeManifest()
        }
    }

    // MARK: - 清空（历史页「清空」时调用）

    /// 删除全部条码/二维码缓存图与 manifest，顺带清掉可能残留的 trash 目录。
    /// 目录保留为空，后续现算时还能正常写回。
    func clearAll() {
        queue.async {
            try? self.fm.removeItem(at: self.imageDir)
            try? self.fm.createDirectory(at: self.imageDir, withIntermediateDirectories: true)
            try? self.fm.removeItem(at: self.manifestURL)
            self.removeTrashDirectories()
        }
    }

    private func removeTrashDirectories() {
        let parent = imageDir.deletingLastPathComponent()
        guard let items = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) else { return }
        for item in items where item.lastPathComponent.hasPrefix("DanhaoBarcodeImages_trash_") {
            try? fm.removeItem(at: item)
        }
    }

    // MARK: - 跨天清理

    func cleanExpiredIfNeeded() {
        queue.async {
            self.resetIfExpired()
        }
    }

    private func resetIfExpired() {
        let today = todayString
        if readManifestDate() == today, fm.fileExists(atPath: imageDir.path) {
            return
        }

        let trashURL = imageDir
            .deletingLastPathComponent()
            .appendingPathComponent("DanhaoBarcodeImages_trash_\(UUID().uuidString)", isDirectory: true)

        if fm.fileExists(atPath: imageDir.path) {
            try? fm.moveItem(at: imageDir, to: trashURL)
        }
        try? fm.createDirectory(at: imageDir, withIntermediateDirectories: true)
        writeManifest()
        queue.async {
            try? self.fm.removeItem(at: trashURL)
        }
    }

    // MARK: - manifest

    private func readManifestDate() -> String? {
        guard let data = try? Data(contentsOf: manifestURL),
              let json = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = json as? [String: Any] else {
            return nil
        }
        return dict["date"] as? String
    }

    private func writeManifest() {
        let dict: [String: Any] = ["date": todayString]
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: []) else { return }
        try? data.write(to: manifestURL, options: .atomic)
    }

    // MARK: - 工具

    private func exists(key: String) -> Bool {
        fm.fileExists(atPath: imageDir.appendingPathComponent(key + ".png").path)
    }

    private func writeImageIfNeeded(_ image: UIImage, key: String) {
        let url = imageDir.appendingPathComponent(key + ".png")
        if fm.fileExists(atPath: url.path) { return }
        guard let data = image.pngData() else { return }
        try? fm.createDirectory(at: imageDir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    static func barcodeKey(code: String, maxWidthPt: CGFloat, heightPt: CGFloat, scale: CGFloat) -> String {
        "b_\(code)_\(Int(maxWidthPt.rounded()))_\(Int(heightPt.rounded()))_\(Int((scale * 100).rounded()))"
    }

    static func qrKey(code: String, sidePt: CGFloat, scale: CGFloat) -> String {
        "q_\(code)_\(Int(sidePt.rounded()))_\(Int((scale * 100).rounded()))"
    }
}
