import Foundation
import Combine
import UIKit

// MARK: - 查询引擎
final class WaiwangQueryEngine: ObservableObject {

    @Published var inputText = ""
    @Published var isQuerying = false
    @Published var total = 0
    @Published var completed = 0
    @Published var elapsedSeconds: Double = 0
    @Published var successSort: SuccessSort = .traceCountAsc
    // 🆕 并发查询数：可调 1~20，默认 8（实测服务器吞吐约4~5单/秒，8并发性价比最高）
    @Published var concurrency = 8
    // 🆕 二次查询并发：独立值，默认 4（防限流），用户调过就记住
    @Published var requeryConcurrency = 4

    // 🆕 二次查询状态
    @Published var isRequerying = false
    @Published var requeryTotal = 0
    @Published var requeryCompleted = 0
    @Published var requeryExcluded = 0   // 被排除的"无物流信息"条数
    @Published var requeryElapsedSeconds: Double = 0   // 重查用时（失败页显示，不动首查用时）

    @Published private(set) var results: [WaiwangMailResult] = []
    // 查询完成时递增，强制结果列表整体重建一次（保证首帧渲染就是最新数据）
    @Published var renderToken = 0

    private var currentTask: Task<Void, Never>?
    private var requeryTask: Task<Void, Never>?
    // 代际标记：每次 start 自增，旧任务（被 cancel 或已被新任务取代）据此识别自己已失效，
    // 不再更新 UI / 不再碰后台任务，彻底杜绝"停止后再查询时旧任务结果覆盖新任务"的竞态
    private var generation = 0
    private var requeryGeneration = 0
    // 记录首查的全部单号，停止时用于给未收集到的单号补"已取消"
    private var allNums: [String] = []
    // 二次查询正在跑的单号列表，用于停止时给未回填的补"已取消"
    private var requeryNums: [String] = []
    private var requeryApplied: Set<String> = []
    // 首查实际用时冻结，二次查询不覆盖
    private var firstBatchElapsed: Double = 0
    private let ticker = Ticker()
    private let requeryTicker = Ticker()
    private var requeryBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    deinit {
        currentTask?.cancel()
        requeryTask?.cancel()
        ticker.stop()
        requeryTicker.stop()
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
        if requeryBackgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(requeryBackgroundTaskID)
            requeryBackgroundTaskID = .invalid
        }
    }

    var successResults: [WaiwangMailResult] {
        // 成功界面每个单号只保留一条（真正查询成功的），本批重复过的打上"重复"标记
        var list = results.filter { $0.status.isSuccess }
        let dupNums = Set(results.filter { $0.status == .duplicate }.map(\.mailNum))
        if !dupNums.isEmpty {
            list = list.map { r in
                var r = r
                if dupNums.contains(r.mailNum) { r.isDuplicate = true }
                return r
            }
        }
        switch successSort {
        case .original:
            return list
        case .traceCountAsc:
            return list.sorted { $0.traces.count < $1.traces.count }
        case .traceCountDesc:
            return list.sorted { $0.traces.count > $1.traces.count }
        }
    }

    var abnormalResults: [WaiwangMailResult] {
        results.filter(\.isAbnormal)
    }

    var failedResults: [WaiwangMailResult] {
        // 本批重复过的失败单号也打上重复标记（显示黄色胶囊）
        let dupNums = Set(results.filter { $0.status == .duplicate }.map(\.mailNum))
        guard !dupNums.isEmpty else { return results.filter { $0.status.isFailed } }
        return results.filter { $0.status.isFailed }.map { r in
            var r = r
            if dupNums.contains(r.mailNum) { r.isDuplicate = true }
            return r
        }
    }

    var duplicateResults: [WaiwangMailResult] {
        results.filter { $0.status == .duplicate }
    }

    var successCount: Int { results.filter { $0.status.isSuccess }.count }
    var abnormalCount: Int { abnormalResults.count }
    var failedCount: Int { failedResults.count }
    var duplicateCount: Int { duplicateResults.count }

    /// 是否可以发起二次查询：非查询态 + 失败页里存在非"无物流信息"的单号
    var canStartRequery: Bool {
        !isQuerying && !isRequerying && results.contains {
            $0.status.isFailed && $0.error != "无物流信息"
        }
    }

    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    func start() {
        // 防止重复点击
        guard !isQuerying, !isRequerying else { return }

        let nums = WaiwangTrackParsing.parseInput(inputText)
        guard !nums.isEmpty else { return }

        let startDate = Date()
        allNums = nums

        // 申请后台任务时间，让应用切到后台也能继续查询
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "KDAppQuery") {
            UIApplication.shared.endBackgroundTask(self.backgroundTaskID)
            self.backgroundTaskID = .invalid
        }

        total = nums.count
        completed = 0
        results = []
        isQuerying = true
        firstBatchElapsed = 0

        generation += 1
        let gen = generation
        currentTask = Task { [weak self] in
            await self?.run(nums: nums, start: startDate, generation: gen)
        }
        ticker.start { [weak self] in
            self?.elapsedSeconds = Date().timeIntervalSince(startDate)
        }
    }

    func cancel() {
        generation += 1   // 使当前代任务立即失效：其 defer 与收集循环都不再更新状态
        currentTask?.cancel()
        currentTask = nil
        ticker.stop()
        isQuerying = false

        // 给所有还没进 results 的单号补"已取消"（修：手动停止时在途/排队的单号直接消失，不归失败）
        let existing = Set(results.map(\.mailNum))
        let cancelled = allNums.filter { !existing.contains($0) }.map { num in
            WaiwangMailResult(
                mailNum: num,
                status: .failed("已取消"),
                error: "已取消",
                traces: []
            )
        }
        if !cancelled.isEmpty {
            var combined = results + cancelled
            combined = Self.markDuplicates(combined)
            results = combined
            renderToken += 1
        }

        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }

    // MARK: - 二次查询

    @MainActor
    func startRequery() {
        guard !isQuerying, !isRequerying else { return }

        // 失败页里不是"无物流信息"的单号，同一单号只查一次
        var seen = Set<String>()
        let nums = results.filter { $0.status.isFailed && $0.error != "无物流信息" }.compactMap { r -> String? in
            if seen.contains(r.mailNum) { return nil }
            seen.insert(r.mailNum)
            return r.mailNum
        }
        guard !nums.isEmpty else { return }

        requeryExcluded = results.filter { $0.status.isFailed && $0.error == "无物流信息" }.count
        requeryNums = nums
        requeryApplied = []
        isRequerying = true
        requeryTotal = nums.count
        requeryCompleted = 0
        requeryElapsedSeconds = 0

        // 申请后台任务：切后台也能跑完
        requeryBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "KDAppRequery") {
            UIApplication.shared.endBackgroundTask(self.requeryBackgroundTaskID)
            self.requeryBackgroundTaskID = .invalid
        }

        let startDate = Date()
        requeryTicker.start { [weak self] in
            self?.requeryElapsedSeconds = Date().timeIntervalSince(startDate)
        }

        requeryGeneration += 1
        let gen = requeryGeneration
        requeryTask = Task { [weak self] in
            await self?.runRequery(nums: nums, generation: gen, start: startDate)
        }
    }

    @MainActor
    func cancelRequery() {
        requeryGeneration += 1
        requeryTask?.cancel()
        requeryTask = nil
        isRequerying = false
        requeryTicker.stop()
        if requeryBackgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(requeryBackgroundTaskID)
            requeryBackgroundTaskID = .invalid
        }

        // 给还没回填的单号补"已取消"
        for num in requeryNums where !requeryApplied.contains(num) {
            if let idx = results.firstIndex(where: { $0.mailNum == num && $0.status.isFailed }) {
                results[idx].status = .failed("已取消")
                results[idx].error = "已取消"
            }
        }
        renderToken += 1
    }

    @MainActor
    private func run(nums: [String], start: Date, generation: Int) async {
        defer {
            if backgroundTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTaskID)
                backgroundTaskID = .invalid
            }
            // 只有当前任务还在运行且仍是最新一代时才更新状态（防止旧任务覆盖新任务）
            if !Task.isCancelled && generation == self.generation {
                isQuerying = false
                ticker.stop()
                let elapsed = Date().timeIntervalSince(start)
                elapsedSeconds = elapsed
                firstBatchElapsed = elapsed   // 冻结首查用时，二次查询不覆盖
                renderToken += 1
            }
        }

        let semaphore = AsyncSemaphore(value: max(1, concurrency))
        var collected: [Int: WaiwangMailResult] = [:]

        await withTaskGroup(of: (index: Int, result: WaiwangMailResult).self) { group in
            for (index, num) in nums.enumerated() {
                if Task.isCancelled { break }

                group.addTask {
                    await semaphore.wait()
                    defer { semaphore.signal() }

                    if Task.isCancelled {
                        return (index, WaiwangMailResult(
                            mailNum: num,
                            status: .failed("已取消"), error: "已取消",
                            traces: []
                        ))
                    }

                    // 先判断单号长度，必须正好13位
                    if num.count != 13 {
                        return (index, WaiwangMailResult(
                            mailNum: num,
                            status: .failed("非正确单号"), error: "非正确单号",
                            traces: []
                        ))
                    }

                    // 重试逻辑：失败自动重试2次
                    var outcome: FetchResult = await WaiwangTrackAPI.fetch(num)
                    var retryCount = 0
                    while retryCount < 2 {
                        if case .success = outcome { break }
                        retryCount += 1
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        outcome = await WaiwangTrackAPI.fetch(num)
                    }

                    var result = WaiwangMailResult(
                        mailNum: num,
                        status: .failed("Unknown error"),
                        error: nil,
                        traces: []
                    )
                    Self.applyOutcome(outcome, to: &result)
                    return (index, result)
                }
            }

            for await (index, result) in group {
                guard generation == self.generation else { break }
                collected[index] = result
                completed = collected.count
                let ordered = (0..<nums.count).compactMap { collected[$0] }
                results = Self.markDuplicates(ordered)
            }
        }
    }

    /// 二次查询执行体：非隔离（不跑在主线程），避免 300ms 错峰的串行 await 把主线程和结果收集一起卡住。
    /// 错峰改到每个子任务内部自己做，for 循环能立刻把所有任务丢进 group，进度条马上开始动。
    /// 所有 @Published 状态通过 MainActor.run 回写。
    private nonisolated func runRequery(nums: [String], generation: Int, start: Date) async {
        let limit = await MainActor.run { self.requeryConcurrency }
        let sem = AsyncSemaphore(value: max(1, limit))
        var collected = 0

        await withTaskGroup(of: (String, WaiwangMailResult).self) { group in
            for (i, num) in nums.enumerated() {
                group.addTask {
                    // 错峰：前 limit 条分别延迟 0 / 300 / 600 / 900ms，之后的统一按一档 300ms 起，
                    // 避免 i×300ms 无限累积（100 条要等 30 秒）
                    let stagger = Double(min(i, limit)) * 0.3
                    if stagger > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(stagger * 1_000_000_000))
                    }

                    await sem.wait()
                    defer { sem.signal() }

                    // 二次查询只重试 1 次（温和一点，别再被限流）
                    var outcome: FetchResult = await WaiwangTrackAPI.fetch(num)
                    if case .success = outcome {
                    } else {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        outcome = await WaiwangTrackAPI.fetch(num)
                    }

                    var result = WaiwangMailResult(
                        mailNum: num,
                        status: .failed("Unknown error"),
                        error: nil,
                        traces: []
                    )
                    Self.applyOutcome(outcome, to: &result)
                    return (num, result)
                }
            }

            for await (num, result) in group {
                let currentGen = await MainActor.run { self.requeryGeneration }
                guard generation == currentGen else { break }
                collected += 1
                let done = collected
                await MainActor.run {
                    self.requeryCompleted = done
                    self.requeryApplied.insert(num)
                    Self.applyRequeryResult(result, into: &self.results)
                }
            }
        }

        // 收尾
        await MainActor.run {
            if generation == self.requeryGeneration {
                self.isRequerying = false
                self.requeryTask = nil
                self.requeryTicker.stop()
                self.requeryElapsedSeconds = Date().timeIntervalSince(start)
                if self.requeryBackgroundTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(self.requeryBackgroundTaskID)
                    self.requeryBackgroundTaskID = .invalid
                }
                self.renderToken += 1
            }
        }
    }

    // MARK: - 结果填充（首查/二次查询共用）

    /// 把一次 fetch 的结果落到 result 上（成功/无物流/错误三种分支）
    private static func applyOutcome(_ outcome: FetchResult, to result: inout WaiwangMailResult) {
        switch outcome {
        case .success(let raws):
            result.traces = raws.map(WaiwangTrackParsing.traceNode)
            result.status = .success
            result.isDuplicate = false
            fillSuccessFields(&result, raws: raws)
        case .notFound:
            result.status = .failed("无物流信息")
            result.error = "无物流信息"
        case .error(let message):
            result.status = .failed(message)
            result.error = message
        }
    }

    /// 成功时把导出字段全部填上（与首查同一套口径）
    private static func fillSuccessFields(_ result: inout WaiwangMailResult, raws: [MailTraceRaw]) {
        guard let first = raws.first, let last = raws.last else { return }
        result.lastTime = last.operatingTime ?? ""
        result.statusText = last.remark ?? ""
        result.statusCode = last.code ?? ""
        result.traceLen = raws.count
        result.province = last.provName ?? ""
        result.city = last.cityName ?? ""
        result.orgName = last.orgName ?? ""
        result.orgCode = last.orgCode ?? ""
        result.acceptTime = first.operatingTime ?? ""
        result.acceptInfo = first.remark ?? ""
        result.acceptProvince = first.provName ?? ""
        result.acceptCity = first.cityName ?? ""
        result.acceptOrg = first.orgName ?? ""

        let times = raws.compactMap { trace -> Date? in
            if let t = trace.operatingTime, let d = WaiwangTrackParsing.parseDate(t) { return d }
            if let t = trace.acceptTime, let d = WaiwangTrackParsing.parseDate(t) { return d }
            return nil
        }
        if let earliest = times.min(), let latest = times.max() {
            result.durationText = formatInterval(latest.timeIntervalSince(earliest))
        } else {
            result.durationText = "-"
        }
        result.durationToDeliverText = calculateDurationToDeliver(raws: raws)
        result.isCancelled = raws.contains { $0.remark?.contains("按寄件人指定地址投递") ?? false }
        result.isChangedAddr = raws.contains { $0.remark?.contains("按修改后收件人地址投递") ?? false }
        result.isRejected = raws.contains { $0.remark?.contains("退件封发，拒收") ?? false }
        result.isIntercepted = raws.contains { $0.remark?.contains("寄件人取消寄件") ?? false }

        for t in raws {
            guard let remark = t.remark, remark.contains("快递员") else { continue }
            if let range = remark.range(of: "快递员【") {
                let start = range.upperBound
                let end = remark[start...].firstIndex(of: "，") ?? remark.endIndex
                let name = String(remark[start..<end])
                if name.hasPrefix("电话") { continue }
                result.sender = name
            }
        }
    }

    /// 二次查询结果回填：只更新对应单号的失败行，成功行一字不动
    private static func applyRequeryResult(_ newResult: WaiwangMailResult, into results: inout [WaiwangMailResult]) {
        guard let idx = results.firstIndex(where: { $0.mailNum == newResult.mailNum && $0.status.isFailed }) else {
            return
        }
        var updated = newResult
        // 保留行 id，避免 SwiftUI 把它当新行导致闪动
        updated.id = results[idx].id
        results[idx] = updated
    }

    // 按输入顺序识别重复：第一个出现的单号保留原结果，后续重复的单号
    // 复制第一个的结果并标记 status = .duplicate / isDuplicate = true
    private static func markDuplicates(_ list: [WaiwangMailResult]) -> [WaiwangMailResult] {
        var seen = Set<String>()
        var out: [WaiwangMailResult] = []
        for r in list {
            if seen.contains(r.mailNum) {
                if let first = out.first(where: { $0.mailNum == r.mailNum }) {
                    var dup = first
                    dup.mailNum = r.mailNum
                    dup.status = .duplicate
                    dup.isDuplicate = true
                    dup.id = "\(r.mailNum)-d-\(out.count)"
                    out.append(dup)
                }
            } else {
                var kept = r
                kept.id = "\(r.mailNum)-\(out.count)"
                seen.insert(r.mailNum)
                out.append(kept)
            }
        }
        return out
    }
}

// MARK: - 查询耗时刷新器
private final class Ticker {
    private var task: Task<Void, Never>?

    func start(interval: TimeInterval = 0.1, _ block: @escaping () -> Void) {
        stop()
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                if Task.isCancelled { return }
                await MainActor.run { block() }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

// MARK: - 异步信号量（控制并发数，用 NSLock 保证线程安全）
private final class AsyncSemaphore {
    private var count: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let lock = NSLock()

    init(value: Int) {
        self.count = value
    }

    func wait() async {
        await withCheckedContinuation { cont in
            lock.lock()
            if count > 0 {
                count -= 1
                lock.unlock()
                cont.resume()
            } else {
                waiters.append(cont)
                lock.unlock()
            }
        }
    }

    func signal() {
        lock.lock()
        if !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            lock.unlock()
            waiter.resume()
        } else {
            count += 1
            lock.unlock()
        }
    }
}

// MARK: - 时间间隔格式化
private func formatInterval(_ interval: TimeInterval) -> String {
    let absInterval = abs(interval)
    if absInterval < 60 {
        return "\(Int(absInterval))秒"
    } else if absInterval < 3600 {
        return "\(Int(absInterval / 60))分"
    } else if absInterval < 86400 {
        let h = Int(absInterval / 3600)
        let m = Int(absInterval.truncatingRemainder(dividingBy: 3600) / 60)
        return m > 0 ? "\(h)小时\(m)分" : "\(h)小时"
    } else {
        let d = Int(absInterval / 86400)
        let h = Int(absInterval.truncatingRemainder(dividingBy: 86400) / 3600)
        let m = Int(absInterval.truncatingRemainder(dividingBy: 3600) / 60)
        if h > 0 && m > 0 {
            return "\(d)天\(h)小时\(m)分"
        } else if h > 0 {
            return "\(d)天\(h)小时"
        } else if m > 0 {
            return "\(d)天\(m)分"
        } else {
            return "\(d)天"
        }
    }
}

// MARK: - 耗时计算：第一条到妥投时间（只显示天数）
private func calculateDurationToDeliver(raws: [MailTraceRaw]) -> String {
    var firstDate: Date? = nil
    for raw in raws {
        if let t = raw.operatingTime, let d = WaiwangTrackParsing.parseDate(t) {
            firstDate = d
            break
        }
        if let t = raw.acceptTime, let d = WaiwangTrackParsing.parseDate(t) {
            firstDate = d
            break
        }
    }
    guard let first = firstDate else { return "-" }

    let deliveredKeywords = [
        "为您提供送货上门",
        "您的快件已派送至",
        "您的快件已妥收",
        "如有疑问请联系中转仓",
        "即将由中转仓换单发往目的地",
        "您的快件已取走",
        "您的快件已代收",
        "您的快件已由包裹柜",
        "已按面单地址投送"
    ]

    var deliveredDate: Date? = nil
    for raw in raws {
        guard let remark = raw.remark else { continue }
        for keyword in deliveredKeywords where remark.contains(keyword) {
            if let t = raw.operatingTime, let d = WaiwangTrackParsing.parseDate(t) {
                deliveredDate = d
                break
            }
            if let t = raw.acceptTime, let d = WaiwangTrackParsing.parseDate(t) {
                deliveredDate = d
                break
            }
        }
        if deliveredDate != nil { break }
    }

    var lastDate: Date? = nil
    for raw in raws.reversed() {
        if let t = raw.operatingTime, let d = WaiwangTrackParsing.parseDate(t) {
            lastDate = d
            break
        }
        if let t = raw.acceptTime, let d = WaiwangTrackParsing.parseDate(t) {
            lastDate = d
            break
        }
    }
    guard let last = lastDate else { return "-" }
    let endDate = deliveredDate.map { max($0, last) } ?? last

    let calendar = Calendar.current
    let startOfDay1 = calendar.startOfDay(for: first)
    let startOfDay2 = calendar.startOfDay(for: endDate)
    let days = calendar.dateComponents([.day], from: startOfDay1, to: startOfDay2).day ?? 0
    return days <= 0 ? "1天" : "\(days)天"
}
