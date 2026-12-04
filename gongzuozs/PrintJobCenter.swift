//
//  PrintJobCenter.swift
//  打印任务的 App 级中枢
//
//  以前打印队列是 WaybillGeneratorView 的 @State：一退出页面，队列跟着页面
//  一起没了，进度也看不见。现在挪到这里，退出页面照常一张一张往下打，
//  进度靠顶部浮条和页面按钮两处显示。
//

import Foundation
import UIKit
import Combine
import SwiftUI

final class PrintJobCenter: ObservableObject {

    static let shared = PrintJobCenter()

    /// 正在打
    @Published private(set) var running = false
    /// 一共几张
    @Published private(set) var total = 0
    /// 已经处理完几张（成功 + 失败）
    @Published private(set) var done = 0
    /// 失败几张
    @Published private(set) var failedCount = 0
    /// 当前打的是第几张（1 起）
    @Published private(set) var current = 0

    /// 这一轮跑完后的失败清单，View 拿到后弹窗给客户看；空字符串表示没有要报的
    @Published var failureReport: String = ""
    /// 顶部浮条文字，nil 表示不显示
    @Published private(set) var banner: String? = nil

    /// 浮条延迟消失用的票号：新任务开始、或已经安排过一次消失时，旧票作废
    private var bannerTicket = 0

    private let work = DispatchQueue(label: "print.job.center", qos: .userInitiated)
    private var queue: [WaybillRecord] = []
    private var index = 0
    private var host = ""

    /// 流水线模式：边算分拣码边打印。队列暂时空了不算结束，等生产端继续塞；
    /// 生产端喊 closePipeline() 才是真打完
    private var pipelineOpen = false
    private var waitingForMore = false

    /// 这一轮在打印记录里的 id（PrintLogStore）
    private var logId: UUID?

    private init() {}

    // MARK: 打印前探活

    /// 打之前先确认电脑上的打印助手在不在：
    /// 不先探一次，一整批发出去全是「连不上电脑」，客户只看到浮条闪一下就没了
    static func reachable(host rawHost: String) async -> Bool {
        let h = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, let url = URL(string: "http://\(h)/") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 4
        request.httpMethod = "GET"
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse) != nil
        } catch {
            return false
        }
    }

    // MARK: 边算边打

    /// 先开一条空队列，后面算好一张 append 一张；总数要一开始就给死，
    /// 面单上「第几张/共几张」的「共几张」才不会中途跳变
    func beginPipeline(host rawHost: String, total expected: Int) -> Bool {
        let h = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !running, !h.isEmpty, expected > 0 else { return false }

        queue = []
        host = h
        index = 0
        total = expected
        done = 0
        failedCount = 0
        current = 0
        failureReport = ""
        failures = []
        running = true
        pipelineOpen = true
        waitingForMore = true
        bannerTicket += 1
        banner = "已发送 0/\(expected) 到打印机"
        // 开一轮打印记录：时间、推送张数、打印助手地址先记下，逐张结果边打边补
        logId = PrintLogStore.shared.begin(host: h, total: expected)
        return true
    }

    /// 算好一张就塞一张：队列空着在等的话，立刻把它发出去。
    /// 返回 false 说明这轮已经结束了，调用方别再记账
    @discardableResult
    func append(_ record: WaybillRecord) -> Bool {
        guard running, pipelineOpen else { return false }
        queue.append(record)
        if waitingForMore {
            waitingForMore = false
            sendNext()
        }
        return true
    }

    /// 生产端算完了：这时队列真空了才收尾
    func closePipeline() {
        guard running, pipelineOpen else { return }
        pipelineOpen = false
        if waitingForMore {
            waitingForMore = false
            finish()
        }
    }

    // MARK: 逐张发

    private func sendNext() {
        guard index < queue.count else {
            // 流水线：这一张打完了，下一张的码可能还在算，先等生产端 append
            if pipelineOpen {
                waitingForMore = true
                banner = "已发送 \(done)/\(total) 到打印机（等下一张）"
                return
            }
            finish()
            return
        }

        let record = queue[index]
        let idx = index + 1
        current = idx
        banner = "已发送 \(idx)/\(total) 到打印机"

        work.async { [weak self] in
            guard let self = self else { return }

            guard let image = WaybillRenderer.renderImage(record,
                                                          index: idx,
                                                          total: self.total,
                                                          renderDpi: 203),
                  let png = image.pngData(),
                  let url = self.buildURL(record: record, idx: idx, host: self.host) else {
                DispatchQueue.main.async {
                    self.index += 1
                    self.done += 1
                    self.failedCount += 1
                    self.failuresAdd(idx: idx, no: record.waybillNo, why: "面单渲染失败")
                    self.logResult(record, ok: false, reason: "面单渲染失败")
                    self.sendNext()
                }
                return
            }
            self.post(png: png, url: url, record: record, idx: idx, retried: false)
        }
    }

    private func post(png: Data, url: URL, record: WaybillRecord, idx: Int, retried: Bool) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("image/png", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 25
        request.httpBody = png

        URLSession.shared.dataTask(with: request) { [weak self] _, response, error in
            guard let self = self else { return }

            let code = (response as? HTTPURLResponse)?.statusCode
            if error == nil && code == 200 {
                DispatchQueue.main.async {
                    self.index += 1
                    self.done += 1
                    self.logResult(record, ok: true)
                    self.sendNext()
                }
                return
            }

            // 只重试「压根没连上」这一类：电脑端明确回了状态码，说明它收到了，
            // 再发一次就要打出重单，宁可算失败也不重发
            if !retried && code == nil && self.isConnectionError(error) {
                self.post(png: png, url: url, record: record, idx: idx, retried: true)
                return
            }

            let why = self.describe(code: code, error: error)
            DispatchQueue.main.async {
                self.index += 1
                self.done += 1
                self.failedCount += 1
                self.failuresAdd(idx: idx, no: record.waybillNo, why: why)
                self.logResult(record, ok: false, reason: why)
                self.sendNext()
            }
        }.resume()
    }

    private func finish() {
        running = false
        pipelineOpen = false
        waitingForMore = false
        let ok = done - failedCount
        if failedCount > 0 {
            failureReport = "这 \(failedCount) 张没打出去：\n"
                + failures.joined(separator: "\n")
                + "\n\n处理建议：确认电脑上的打印助手开着、手机和电脑在同一网络，"
                + "再把这几个单号补打一遍。"
        }
        // 这一轮流水收尾：结束时间落盘，记录页里就是「已完成」
        if let id = logId {
            PrintLogStore.shared.finish(id)
            logId = nil
        }
        // 文案全程统一用「已发送」：手机只知道发出去几张，不知道出纸。
        // 结束停 3 秒再收，不然 5 张的时候一闪就没了
        holdBanner("已发送 \(ok)/\(done) 到打印机"
            + (failedCount > 0 ? "，\(failedCount) 张没发出去" : ""), seconds: 3.0)
        queue = []
        index = 0
    }

    /// 记一张的去向（单号、姓名、省份、地址），失败带上原因
    private func logResult(_ record: WaybillRecord, ok: Bool, reason: String = "") {
        guard let id = logId else { return }
        var item = PrintLogItem()
        item.waybillNo = record.waybillNo
        item.name = record.receiver.name
        item.prov = record.receiver.prov
        item.address = record.receiver.fullAddress
        item.ok = ok
        item.reason = reason
        PrintLogStore.shared.note(id, item: item)
    }

    /// 浮条停一会儿再消失；期间要是又开了新任务，票号变了，这次安排就作废
    private func holdBanner(_ text: String, seconds: Double = 3.0) {
        bannerTicket += 1
        let ticket = bannerTicket
        banner = text
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self = self, self.bannerTicket == ticket, !self.running else { return }
            self.banner = nil
        }
    }

    // MARK: 小工具

    private var failures: [String] = []

    private func failuresAdd(idx: Int, no: String, why: String) {
        failures.append("第\(idx)张 \(no.isEmpty ? "(无单号)" : no)：\(why)")
    }

    private func isConnectionError(_ error: Error?) -> Bool {
        guard let e = error as? URLError else { return false }
        // 只认「请求肯定没送到电脑」的几种：超时、连接中断电脑可能已经收到并出纸了，
        // 再发一次就是重单，这里不重试
        switch e.code {
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    private func describe(code: Int?, error: Error?) -> String {
        if let code = code {
            if code == 401 || code == 403 { return "电脑端拒绝接收（\(code)）" }
            if code >= 500 { return "电脑端出错（\(code)）" }
            return "电脑端返回 \(code)"
        }
        guard let e = error as? URLError else {
            return error?.localizedDescription ?? "发送失败"
        }
        switch e.code {
        case .timedOut: return "超时，没等到电脑回应"
        case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return "连不上电脑（\(host)）"
        case .notConnectedToInternet: return "手机没联网"
        case .networkConnectionLost: return "网络断了"
        default: return "发送失败：\(e.localizedDescription)"
        }
    }

    /// 拼打印请求：地址里带 & = + # % 会破坏 query，这几个都剔掉再编码
    private func buildURL(record: WaybillRecord, idx: Int, host: String) -> URL? {
        var enc = CharacterSet.urlQueryAllowed
        enc.remove(charactersIn: "&=+?#%")

        func q(_ s: String) -> String {
            s.addingPercentEncoding(withAllowedCharacters: enc) ?? ""
        }

        // pd 只传面单类型（快递包裹/标准快递/电商标快）；内件单独走 nj，
        // 电脑端汇总表里「产品」和「内件」是两列，不再混着记；内件开关关掉时传空
        let inner = WaybillPrintOptions.isPrintNeijian
            ? record.receiver.skuName.trimmingCharacters(in: .whitespacesAndNewlines)
            : ""

        return URL(string: "http://\(host)/print"
                   + "?i=\(idx)&n=\(total)"
                   + "&no=\(q(record.waybillNo))"
                   + "&prov=\(q(record.receiver.prov))"
                   + "&nm=\(q(record.receiver.name))"
                   + "&ph=\(q(record.receiver.displayMobile))"
                   + "&ad=\(q(record.receiver.fullAddress))"
                   + "&pd=\(q(record.receiver.product.title))"
                   + "&nj=\(q(inner))")
    }
}

// MARK: - 顶部浮条

/// 挂在 App 最外层：不管客户切到哪个页面，已发送进度都看得见
struct PrintBannerOverlay: View {
    @ObservedObject private var job = PrintJobCenter.shared
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }

    // 浅色模式：淡绿底 + 深绿字；深色模式：深绿底 + 浅绿字
    private var bg: Color {
        isDark
            ? Color(red: 0.07, green: 0.22, blue: 0.14)
            : Color(red: 0.90, green: 0.98, blue: 0.93)
    }
    private var edge: Color {
        isDark
            ? Color(red: 0.18, green: 0.52, blue: 0.34)
            : Color(red: 0.10, green: 0.62, blue: 0.30).opacity(0.45)
    }
    private var txt: Color {
        isDark
            ? Color(red: 0.78, green: 0.98, blue: 0.86)
            : Color(red: 0.04, green: 0.36, blue: 0.18)
    }
    private var bar: Color {
        isDark ? Color(red: 0.28, green: 0.85, blue: 0.50)
               : Color(red: 0.10, green: 0.62, blue: 0.30)
    }

    var body: some View {
        ZStack {
            if let text = job.banner {
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        // 打的时候转圈；打完（浮条还停 3 秒）换成勾/叹号，别再转，看着像还在打
                        if job.running {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .scaleEffect(0.62)
                                .tint(txt)
                        } else {
                            Image(systemName: job.failedCount > 0
                                  ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(job.failedCount > 0
                                                 ? Color(red: 0.85, green: 0.25, blue: 0.20) : bar)
                        }
                        Text(text)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(txt)
                        Spacer(minLength: 0)
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(edge.opacity(0.5))
                            Capsule()
                                .fill(bar)
                                .frame(width: g.size.width *
                                       (job.total > 0 ? CGFloat(job.done) / CGFloat(job.total) : 0))
                        }
                    }
                    .frame(height: 3)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(bg)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(edge, lineWidth: 1)
                        )
                )
                .shadow(color: Color.black.opacity(isDark ? 0.45 : 0.12),
                        radius: 8, x: 0, y: 3)
                .padding(.horizontal, 12)
                .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.22), value: job.banner)
        .allowsHitTesting(false)
    }
}
