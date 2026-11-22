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
    @Published var successSort: SuccessSort = .traceCountAsc {
        didSet { partitionsDirty = true }
    }

    // 首查并发：可调 1~20，默认 8（实测服务器吞吐约 4~5 单/秒，8 并发性价比最高）
    @Published var concurrency = 8
    // 二次查询并发：独立值，默认 4（防限流），用户调过就记住
    @Published var requeryConcurrency = 4

    // 二次查询状态
    @Published var isRequerying = false
    @Published var requeryTotal = 0
    @Published var requeryCompleted = 0
    @Published var requeryExcluded = 0            // 被排除的"无物流信息"条数
    @Published var requeryElapsedSeconds: Double = 0   // 重查用时（失败页显示，不动首查用时）

    @Published private(set) var results: [WaiwangMailResult] = [] {
        didSet { partitionsDirty = true }
    }

    // 分区缓存：成功/异常/失败/重复、计数、可重查单号都只随 results/successSort 变化重算一次。
    // 旧实现每个 getter 都 filter+sort，视图每帧多次调用，3 万条时每帧几遍 O(n log n)，滚动掉帧
    private var partitionsDirty = true
    private var cachedSuccess: [WaiwangMailResult] = []
    private var cachedAbnormal: [WaiwangMailResult] = []
    private var cachedFailed: [WaiwangMailResult] = []
    private var cachedDuplicate: [WaiwangMailResult] = []
    private var cachedSuccessCount = 0
    private var cachedRequeryable: [String] = []
    private var cachedHasRequeryable = false
    // 批次代号：每次新首查 +1，拼进每行 id（"批次-输入位置"）。
    // 同一批次内行 id 永远不变（结果乱序到达、列表重排、停止补「已取消」都不会改 id），
    // 列表只做增量更新、不整表重建，滚动位置不会跳；换一批查询时 id 全变，不会复用上一批的行视图
    private var batchID = 0

    private var currentTask: Task<Void, Never>?
    private var requeryTask: Task<Void, Never>?
    // 代际标记：每次 start 自增，旧任务（被 cancel 或已被新任务取代）据此识别自己已失效，
    // 不再更新 UI / 不再碰后台任务，彻底杜绝"停止后再查询时旧任务结果覆盖新任务"的竞态
    private var generation = 0
    private var requeryGeneration = 0
    // 首查的全部单号，停止时用于给未收集到的单号补"已取消"
    private var allNums: [String] = []
    // 首查按输入顺序的收集槽（index -> 结果），保证结果顺序与输入一致
    private var firstCollected: [Int: WaiwangMailResult] = [:]
    // 二次查询正在跑的单号列表，用于停止时给未回填的补"已取消"
    private var requeryNums: [String] = []
    private var requeryApplied: Set<String> = []
    /// 重查回填用的索引表（mailNum -> results 里所有该单号的行下标）。
    /// 一个单号可能同时存在失败行和重复行，所以要存数组、全部回填；
    /// 用索引表避免每条回填都全表 O(n) 查找（3 万条会累积成 O(n²)）
    private var requeryIndexMap: [String: [Int]] = [:]
    /// 首查已收到的条数，用于节流重建结果数组
    private var firstResultCount = 0
    private let ticker = Ticker()
    private let requeryTicker = Ticker()
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var requeryBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    deinit {
        currentTask?.cancel()
        requeryTask?.cancel()
        ticker.stop()
        requeryTicker.stop()
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
        }
        if requeryBackgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(requeryBackgroundTaskID)
        }
    }

    // MARK: - 结果分区

    var successResults: [WaiwangMailResult] {
        ensurePartitions()
        return cachedSuccess
    }

    var abnormalResults: [WaiwangMailResult] {
        ensurePartitions()
        return cachedAbnormal
    }

    var failedResults: [WaiwangMailResult] {
        ensurePartitions()
        return cachedFailed
    }

    var duplicateResults: [WaiwangMailResult] {
        ensurePartitions()
        return cachedDuplicate
    }

    var successCount: Int { ensurePartitions(); return cachedSuccessCount }
    var abnormalCount: Int { ensurePartitions(); return cachedAbnormal.count }
    var failedCount: Int { ensurePartitions(); return cachedFailed.count }
    var duplicateCount: Int { ensurePartitions(); return cachedDuplicate.count }

    /// 可重查的单号：失败页里除"无物流信息"以外的（"已取消"要查，所以不排除）
    var requeryableNums: [String] {
        ensurePartitions()
        return cachedRequeryable
    }

    /// 能否发起二次查询。先判状态再算单号：查询/重查期间直接 false，
    /// 避免 body 每次刷新都去遍历几万条 results（性能）
    var canStartRequery: Bool {
        guard !isQuerying, !isRequerying else { return false }
        ensurePartitions()
        return cachedHasRequeryable
    }

    private func ensurePartitions() {
        guard partitionsDirty else { return }
        partitionsDirty = false
        rebuildPartitions()
    }

    private func rebuildPartitions() {
        // 成功界面每个单号只保留一条（真正查询成功的），本批重复过的打上"重复"标记
        let dupNums = Set(results.filter { $0.status == .duplicate }.map(\.mailNum))

        var success = results.filter { $0.status.isSuccess }
        if !dupNums.isEmpty {
            success = success.map { r in
                var r = r
                if dupNums.contains(r.mailNum) { r.isDuplicate = true }
                return r
            }
        }
        switch successSort {
        case .original:       cachedSuccess = success
        case .traceCountAsc:  cachedSuccess = success.sorted { $0.traces.count < $1.traces.count }
        case .traceCountDesc: cachedSuccess = success.sorted { $0.traces.count > $1.traces.count }
        }

        var failed = results.filter { $0.status.isFailed }
        if !dupNums.isEmpty {
            failed = failed.map { r in
                var r = r
                if dupNums.contains(r.mailNum) { r.isDuplicate = true }
                return r
            }
        }
        cachedFailed = failed
        cachedDuplicate = results.filter { $0.status == .duplicate }
        cachedAbnormal = results.filter(\.isAbnormal)
        cachedSuccessCount = results.filter { $0.status.isSuccess }.count

        var seen = Set<String>()
        var nums: [String] = []
        for r in results where r.status.isFailed && r.error != "无物流信息" {
            guard !seen.contains(r.mailNum) else { continue }
            seen.insert(r.mailNum)
            nums.append(r.mailNum)
        }
        cachedRequeryable = nums
        cachedHasRequeryable = !nums.isEmpty
    }

    // MARK: - 首查

    func start() {
        guard !isQuerying, !isRequerying else { return }

        let nums = WaiwangTrackParsing.parseInput(inputText)
        guard !nums.isEmpty else { return }

        let startDate = Date()
        allNums = nums
        firstCollected = [:]
        firstResultCount = 0
        batchID += 1

        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "KDAppQuery") {
            UIApplication.shared.endBackgroundTask(self.backgroundTaskID)
            self.backgroundTaskID = .invalid
        }

        total = nums.count
        completed = 0
        results = []
        isQuerying = true
        elapsedSeconds = 0

        generation += 1
        let gen = generation
        currentTask = Task { [weak self] in
            await self?.runFirstBatch(nums: nums, start: startDate, generation: gen)
        }
        ticker.start { [weak self] in
            self?.elapsedSeconds = Date().timeIntervalSince(startDate)
        }
    }

    func cancel() {
        generation += 1   // 使当前代任务立即失效
        currentTask?.cancel()
        currentTask = nil
        ticker.stop()
        isQuerying = false

        // 按输入顺序把这一批行一次性备齐：
        // - 已经收到的用真实结果（含节流还没重建进 results 的，不会再被误标已取消）
        // - 还没收到的补「已取消」
        // 行 id 统一是「批次-输入位置」，与数组长度、位置都无关，
        // 所以这一步只是增量更新（旧行原样保留、缺的补上），列表不会整表重建、不会跳回顶部
        var rebuilt: [WaiwangMailResult] = []
        rebuilt.reserveCapacity(allNums.count)
        for (i, num) in allNums.enumerated() {
            if var r = firstCollected[i] {
                if r.id.isEmpty { r.id = "\(batchID)-\(i)" }
                rebuilt.append(r)
            } else {
                var cancelled = WaiwangMailResult(mailNum: num, status: .failed("已取消"), error: "已取消", traces: [])
                cancelled.id = "\(batchID)-\(i)"
                rebuilt.append(cancelled)
            }
        }
        results = Self.markDuplicates(rebuilt)

        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }

    @MainActor
    private func runFirstBatch(nums: [String], start: Date, generation: Int) async {
        // 节流重建：3 万条时每条都全量重建结果是 O(n²)，按完成比例分档刷新（最多约 100 次）
        let step = max(1, min(500, nums.count / 100))

        defer {
            if backgroundTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTaskID)
                backgroundTaskID = .invalid
            }
            if !Task.isCancelled && generation == self.generation {
                rebuildFirstResults(total: nums.count)   // 收尾补一次，确保结果完整
                isQuerying = false
                ticker.stop()
                elapsedSeconds = Date().timeIntervalSince(start)
            }
        }

        // 首查：并发 = concurrency，不额外错峰，失败重试 2 次
        await execute(
            nums: nums,
            limit: concurrency,
            staggerMs: 0,
            retryCount: 2,
            isStale: { generation != self.generation },
            onProgress: { done in
                self.completed = done
            },
            onResult: { index, result in
                var stamped = result
                stamped.id = "\(self.batchID)-\(index)"   // 稳定行 id：批次 + 输入位置
                self.firstCollected[index] = stamped
                self.firstResultCount += 1
                if self.firstResultCount % step == 0 {
                    self.rebuildFirstResults(total: nums.count)
                }
            }
        )
    }

    /// 把首查的收集槽按输入顺序拼成结果数组（含重复标记）
    @MainActor
    private func rebuildFirstResults(total: Int) {
        let ordered = (0..<total).compactMap { firstCollected[$0] }
        results = Self.markDuplicates(ordered)
    }

    // MARK: - 二次查询

    @MainActor
    func startRequery() {
        guard !isQuerying, !isRequerying else { return }

        let nums = requeryableNums
        guard !nums.isEmpty else { return }

        requeryExcluded = results.filter { $0.status.isFailed && $0.error == "无物流信息" }.count
        requeryNums = nums
        requeryApplied = []
        // 构建回填索引：把该单号的「失败行」和「重复行」都记下来，重查结果全部回填。
        // 重复行的原型若是失败，重查后它也要跟着变成新结果（保持「重复」标记）
        requeryIndexMap = [:]
        for (i, r) in results.enumerated() {
            let isRequeryTarget = (r.status.isFailed && r.error != "无物流信息") || r.status == .duplicate
            guard isRequeryTarget else { continue }
            requeryIndexMap[r.mailNum, default: []].append(i)
        }
        isRequerying = true
        requeryTotal = nums.count
        requeryCompleted = 0
        requeryElapsedSeconds = 0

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
            await self?.runRequeryBatch(nums: nums, start: startDate, generation: gen)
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

        // 给还没回填的单号补"已取消"（同单号的所有失败行都补，重复行保持原样）
        for num in requeryNums where !requeryApplied.contains(num) {
            guard let indices = requeryIndexMap[num] else { continue }
            for idx in indices where results[idx].status.isFailed {
                results[idx].status = .failed("已取消")
                results[idx].error = "已取消"
            }
        }
    }

    @MainActor
    private func runRequeryBatch(nums: [String], start: Date, generation: Int) async {
        defer {
            if requeryBackgroundTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(requeryBackgroundTaskID)
                requeryBackgroundTaskID = .invalid
            }
            if generation == self.requeryGeneration {
                isRequerying = false
                requeryTask = nil
                requeryTicker.stop()
                requeryElapsedSeconds = Date().timeIntervalSince(start)
            }
        }

        // 二次查询：并发 = requeryConcurrency（默认 4），每条错峰 300ms，失败只重试 1 次
        await execute(
            nums: nums,
            limit: requeryConcurrency,
            staggerMs: 300,
            retryCount: 1,
            isStale: { generation != self.requeryGeneration },
            onProgress: { done in
                self.requeryCompleted = done
            },
            onResult: { _, result in
                self.requeryApplied.insert(result.mailNum)
                self.applyRequeryResult(result)
            }
        )
    }

    // MARK: - 唯一执行引擎（首查与二次查询共用）
    // 并发控制、错峰、单号校验、重试、错误分类、成功字段填充，全部只在这里写一次。
    // 首查和重查的区别只有四个参数：要查的单号、并发数、错峰毫秒、重试次数，
    // 以及结果落到哪里（首查追加、重查回填）。

    @MainActor
    private func execute(
        nums: [String],
        limit: Int,
        staggerMs: Int,
        retryCount: Int,
        isStale: () -> Bool,
        onProgress: (Int) -> Void,
        onResult: (Int, WaiwangMailResult) -> Void
    ) async {
        let semaphore = AsyncSemaphore(value: max(1, limit))
        let staggerSeconds = Double(staggerMs) / 1000.0
        let effectiveLimit = max(1, limit)
        var done = 0

        await withTaskGroup(of: (Int, WaiwangMailResult).self) { group in
            for (index, num) in nums.enumerated() {
                if Task.isCancelled { break }   // 已停止：不再给后面的单号排任务
                group.addTask {
                    // 错峰：前 limit 条分别等 0 / 1 / 2 … 档，之后的统一按一档起，
                    // 避免 i × 300ms 无限累积（3 万条会等到天荒地老）
                    let stagger = Double(min(index, effectiveLimit)) * staggerSeconds
                    if stagger > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(stagger * 1_000_000_000))
                    }

                    // 拿并发许可；任务被取消时这里会抛错（不再排队等，也不发请求）
                    do {
                        try await semaphore.wait()
                    } catch {
                        return (index, WaiwangMailResult(mailNum: num, status: .failed("已取消"), error: "已取消", traces: []))
                    }
                    defer { semaphore.signal() }

                    // 刚拿到许可又被取消：直接返回，不发请求
                    if Task.isCancelled {
                        return (index, WaiwangMailResult(mailNum: num, status: .failed("已取消"), error: "已取消", traces: []))
                    }

                    return (index, await Self.queryOne(num, retryCount: retryCount))
                }
            }

            for await (index, result) in group {
                if isStale() { break }
                done += 1
                onProgress(done)
                onResult(index, result)
            }
        }
    }

    /// 单条查询：校验单号 → 请求 → 重试 → 分类 → 构造结果。
    /// 非隔离，真正在后台执行器上跑，不占主线程。
    private nonisolated static func queryOne(_ num: String, retryCount: Int) async -> WaiwangMailResult {
        // 单号必须正好 13 位，否则直接判定失败
        guard num.count == 13 else {
            return WaiwangMailResult(mailNum: num, status: .failed("非正确单号"), error: "非正确单号", traces: [])
        }

        var outcome: FetchResult = await WaiwangTrackAPI.fetch(num)
        var tries = 0
        while tries < retryCount {
            if case .success = outcome { break }
            if Task.isCancelled { break }   // 已停止：不再重试，避免后台继续打接口
            tries += 1
            try? await Task.sleep(nanoseconds: 500_000_000)
            if Task.isCancelled { break }
            outcome = await WaiwangTrackAPI.fetch(num)
        }

        var result = WaiwangMailResult(mailNum: num, status: .failed("Unknown error"), error: nil, traces: [])
        applyOutcome(outcome, to: &result)
        return result
    }

    // MARK: - 结果填充（首查/二次查询共用）

    /// 把一次 fetch 的结果落到 result 上（成功/无物流/错误三种分支）
    private nonisolated static func applyOutcome(_ outcome: FetchResult, to result: inout WaiwangMailResult) {
        switch outcome {
        case .success(let raws):
            result.traces = raws.map { WaiwangTrackParsing.traceNode(from: $0) }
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

    /// 成功时把导出字段全部填上（首查与重查同一套口径）
    private nonisolated static func fillSuccessFields(_ result: inout WaiwangMailResult, raws: [MailTraceRaw]) {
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

    /// 二次查询结果回填：该单号的所有失败行、重复行一起更新。
    /// 重复行保留「重复」标记和行 id，只换内容；本来已经成功的行一个字不动。
    /// 如果这次查回来是「无物流信息」，把排除计数 +1，让提示条实时跟着变
    @MainActor
    private func applyRequeryResult(_ newResult: WaiwangMailResult) {
        guard let indices = requeryIndexMap[newResult.mailNum], !indices.isEmpty else { return }
        if newResult.error == "无物流信息" {
            requeryExcluded += 1
        }
        for idx in indices {
            let old = results[idx]
            guard old.status.isFailed || old.status == .duplicate else { continue }
            var updated = newResult
            updated.id = old.id   // 保留行 id，避免 SwiftUI 把它当新行闪动
            if old.status == .duplicate {
                updated.status = .duplicate
                updated.isDuplicate = true
            }
            results[idx] = updated
        }
    }

    /// 按输入顺序识别重复：第一个出现的保留原结果，后续重复的复制首条结果并标「重复」。
    /// 行 id 由引擎按「批次-输入位置」提前分配，这里一律保留，绝不按数组位置重算——
    /// 位置一变 id 就变会让 SwiftUI 当成删旧行插新行（闪烁），id 稳定才能增量更新。
    /// 用「单号 -> 首条下标」表定位，O(n)。
    private static func markDuplicates(_ list: [WaiwangMailResult]) -> [WaiwangMailResult] {
        var seenIndex: [String: Int] = [:]
        seenIndex.reserveCapacity(list.count)
        var out: [WaiwangMailResult] = []
        out.reserveCapacity(list.count)
        for r in list {
            if let firstIdx = seenIndex[r.mailNum] {
                var dup = out[firstIdx]
                dup.mailNum = r.mailNum
                dup.status = .duplicate
                dup.isDuplicate = true
                // 重复行用「它自己」的稳定 id（每行输入位置唯一），不用原型 id
                dup.id = r.id.isEmpty ? "\(r.mailNum)-d-\(out.count)" : r.id
                out.append(dup)
            } else {
                var kept = r
                if kept.id.isEmpty { kept.id = "\(kept.mailNum)-\(out.count)" }   // 兜底，正常不会走到
                seenIndex[kept.mailNum] = out.count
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

// MARK: - 异步信号量（控制并发数，用 NSLock 保证线程安全，支持任务取消）
private final class AsyncSemaphore: @unchecked Sendable {
    private var count: Int
    private var waiters: [(id: UInt64, cont: CheckedContinuation<Void, Error>)] = []
    private var nextID: UInt64 = 0
    private let lock = NSLock()

    init(value: Int) {
        self.count = value
    }

    /// 取一个许可。任务被取消时抛 CancellationError，调用方据此直接返回、不发请求。
    /// 关键：这样「点停止」后排着队的单号会立刻放弃，不会继续一条条打接口
    func wait() async throws {
        let id: UInt64 = {
            lock.lock()
            defer { lock.unlock() }
            nextID += 1
            return nextID
        }()

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.lock()
                // 取消可能先于这里发生（onCancel 先跑、waiters 里还没有本 id），这里补一次检查
                if Task.isCancelled {
                    lock.unlock()
                    cont.resume(throwing: CancellationError())
                    return
                }
                if count > 0 {
                    count -= 1
                    lock.unlock()
                    cont.resume()
                } else {
                    waiters.append((id, cont))
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            if let i = waiters.firstIndex(where: { $0.id == id }) {
                let cont = waiters.remove(at: i).cont
                lock.unlock()
                cont.resume(throwing: CancellationError())
            } else {
                lock.unlock()
            }
        }
    }

    func signal() {
        lock.lock()
        if !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            lock.unlock()
            waiter.cont.resume()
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
