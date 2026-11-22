import SwiftUI
import PhotosUI
import UIKit

// MARK: - 批量结单（A 方案：勾选多部已分配车 → 逐单拍照 → 一键全部提交）
// 每单最多 4 张；提交时逐单串行：查最新状态(非004跳过) → 并行上传该单照片 → finish
// 失败不中断，最后统一弹结果；失败单可单独重试；已成功的单绝不重复提交
struct PaicarBatchFinishView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.presentationMode) private var presentationMode
    let orders: [PaicarDispatchOrder]

    @State private var current = 0
    @State private var drafts: [[DraftImage]]
    @State private var results: [String: (ok: Bool, msg: String)] = [:]
    @State private var submitting = false
    @State private var showResult = false
    @State private var showPhotoPicker = false
    @State private var showCamera = false
    @State private var toastMsg: String?
    @State private var retryDone = false
    // 批量上传实时进度（B 方案：保持并行上传，显示「已上传 M / N 张」，N=各部照片数之和动态计算）
    @State private var showUploadProgress = false
    @State private var uploadDone = 0
    @State private var uploadTotal = 0

    private let minImages = 4
    private let maxImages = 4
    // 已跳过的车（订单 id）：跳过的部即使有照片也不上传、不结单，提交时直接排除
    @State private var skipped: Set<String> = []

    // 崩溃修复：drafts 在 init 就按订单数初始化，杜绝 body 首次渲染先于 onAppear 时
    // drafts[current] 数组越界（Swift 越界 = SIGTRAP 闪退，与 10-07 崩溃报告一致）
    init(orders: [PaicarDispatchOrder]) {
        self.orders = orders
        _drafts = State(initialValue: orders.map { _ in [DraftImage]() })
    }

    // 安全访问：body 已做空列表保护，此处 indices 兜底防 current 异常越界
    private var currentOrder: PaicarDispatchOrder {
        orders.indices.contains(current) ? orders[current] : orders[0]
    }
    private var currentDrafts: [DraftImage] {
        drafts.indices.contains(current) ? drafts[current] : []
    }
    private var isDark: Bool { colorScheme == .dark }
    private var fg: Color { isDark ? .white : .black }
    private var pageBg: Color { isDark ? .black : .white }

    var body: some View {
        // 空订单保护：没有可结单车辆时显示空态而非越界崩溃
        // （ViewBuilder 不支持 return 提前返回，必须 if/else 分支）
        // 进度弹窗用 ZStack 叠放（不用 .overlay：Xcode 26.6 SDK 下无参 trailing closure 解析失败）
        ZStack {
            if orders.isEmpty {
                emptyState
            } else {
                mainBody
            }
            if showUploadProgress {
                uploadProgressOverlay
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 批量上传进度弹窗：居中遮罩 + 转圈 + 「已上传 M / N 张」，深浅自适应
    private var uploadProgressOverlay: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: fg))
                    .scaleEffect(1.3)
                Text("已上传 \(uploadDone) / \(uploadTotal) 张")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(fg)
            }
            .padding(28)
            // 深色下弹窗卡片也统一纯黑（与页面一致），用浅灰描边区分边界；浅色保持白卡片
            .background(RoundedRectangle(cornerRadius: 16).fill(isDark ? .black : Color(white: 0.97)))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(isDark ? Color(white: 0.28) : Color(white: 0.8), lineWidth: 1))
            .shadow(radius: 10)
        }
    }

    private var emptyState: some View {
        // 空态：只保留文字提醒（已去掉 car.2 图标），居中显示，与列表页空态同一位置口径
        ZStack {
            pageBg
            VStack(spacing: 16) {
                Text("没有可结单的已分配车辆")
                    .font(.system(size: 16))
                    .foregroundColor(fg)
                Button("返回") {
                    presentationMode.wrappedValue.dismiss()
                }
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Color.blue)
                .cornerRadius(10)
                .padding(.horizontal, 40)
            }
            .padding(.horizontal, 16)
        }
        .navigationBarHidden(true)
    }

    private var mainBody: some View {
        VStack(spacing: 0) {
            // 顶栏：返回 + 绝对居中标题（批量结单）+ 右侧「跳过此部」
            // 标题放 ZStack 绝对居中，不会被右侧按钮宽度挤偏（不用左右等宽占位）
            ZStack {
                Text("批量结单（\(orders.count) 部）")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(fg)
                HStack(spacing: 0) {
                    Button {
                        presentationMode.wrappedValue.dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(.blue)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    Spacer()
                    // 跳过此部：仅多部时显示；跳过=该部照片不上传、不结单；最后一部点它=跳过并提交
                    if orders.count > 1 {
                        Button("跳过此部") {
                            skipCurrent()
                        }
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.blue)
                        .disabled(submitting)
                        .opacity(submitting ? 0.4 : 1)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .padding(.trailing, 12)
                    }
                }
            }
            .frame(height: 44)
            .background(pageBg)

            ScrollView {
                VStack(spacing: 0) {
                    // 进度 + 车牌邮路
                    Text("第 \(current + 1) / \(orders.count) 部")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(fg)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 10)

                    // 已跳过提示已下移到「请上传四张照片…」提示的下方

                    // 每部车信息三行（对齐单独结单/列表卡片）：第一排「车型 - 司机 - 车牌」，第二排邮路，第三排客户名；居中
                    let o = currentOrder
                    let line1 = [o.specs, o.driverName, o.carNo].filter { !$0.isEmpty }.joined(separator: " - ")
                    let info1 = line1.isEmpty ? o.orderNumber : line1
                    let route = o.applyList.first.map { a -> String in
                        let r = a.routeName.contains("-") ? String(a.routeName.split(separator: "-", maxSplits: 1)[1]) : a.routeName
                        return r + (a.routeShortName.isEmpty ? "" : "(\(a.routeShortName))")
                    } ?? ""
                    let customers = o.applyList.map { $0.customerName }.filter { !$0.isEmpty }.joined(separator: "、")
                    VStack(spacing: 4) {
                        Text(info1)
                            .frame(maxWidth: .infinity)
                        if !route.isEmpty {
                            Text(route)
                                .frame(maxWidth: .infinity)
                        }
                        if !customers.isEmpty {
                            Text(customers)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(fg)
                    .padding(.vertical, 8)

                    // 相册(左) | 标题(中) | 拍照(右)
                    HStack(spacing: 0) {
                        iconBtn("photo.on.rectangle", "相册") {
                            showPhotoPicker = true
                        }
                        .disabled(currentDrafts.count >= maxImages)
                        .opacity(currentDrafts.count >= maxImages ? 0.4 : 1)
                        Text("装车照片·共需要 \(minImages) 张")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(fg)
                            .frame(maxWidth: .infinity)
                        iconBtn("camera.fill", "拍照") {
                            showCamera = true
                        }
                        .disabled(currentDrafts.count >= maxImages || !UIImagePickerController.isSourceTypeAvailable(.camera))
                        .opacity(currentDrafts.count >= maxImages || !UIImagePickerController.isSourceTypeAvailable(.camera) ? 0.4 : 1)
                    }
                    .padding(.horizontal, 16)

                    imagesGrid

                    // 底部按钮：非最后一部 = 下一部；最后一部 = 提交全部。
                    // 当前单照片未传满 minImages 张时禁用，必须每部传满才能继续（不允许跳过）
                    Button {
                        if current < orders.count - 1 {
                            current += 1
                        } else {
                            submitAll()
                        }
                    } label: {
                        Text(submitting ? "提交中…" : (current < orders.count - 1 ? "下一部" : "提交全部"))
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(Color.blue)
                            .cornerRadius(10)
                    }
                    .disabled(submitting || currentDrafts.count < minImages)
                    .opacity(submitting || currentDrafts.count < minImages ? 0.5 : 1)
                    .padding(.horizontal, 16)
                    .padding(.top, 28)
                    .padding(.bottom, 4)

                    // 照片未传满时的提示（原「跳过剩余」位置，不可点击）：
                    // 非最后一部提示先传满才能点击下一部；最后一部提示先传满才能提交全部
                    if currentDrafts.count < minImages {
                        Text(current < orders.count - 1 ? "请先上传四张照片，才能点击下一部" : "请先上传四张照片，才能提交全部")
                            .font(.system(size: 13))
                            .foregroundColor(fg.opacity(0.55))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }

                    // 已跳过提示：放在「请上传四张照片…」下面（跳过的部提交时不上传照片、不结单）
                    if !skipped.isEmpty {
                        Text("已跳过 \(skipped.count) 部（不上传照片、不结单）")
                            .font(.system(size: 13))
                            .foregroundColor(fg.opacity(0.55))
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, 8)
                    }
                }
            }
            .background(pageBg)
        }
        .background(pageBg)
        // 系统导航栏守卫：防止隐藏后仍留在层级里的透明导航栏吃掉顶部返回/跳过按钮的点击
        .background(NavigationBarHiddenKeeper().frame(width: 1, height: 1).allowsHitTesting(false))
        .navigationBarHidden(true)
        .interactiveEdgeSwipeBack { presentationMode.wrappedValue.dismiss() }
        .onAppear {
            if drafts.isEmpty {
                drafts = orders.map { _ in [] }
            }
        }
        .overlay(
            Group {
                if let msg = toastMsg {
                    PaicarToast(text: msg, dark: isDark)
                        .onAppear {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                                if self.toastMsg == msg { self.toastMsg = nil }
                            }
                        }
                }
            }
        )
        .sheet(isPresented: $showPhotoPicker, onDismiss: {
            // 面板关闭后重新压一次系统导航栏，避免顶部命中区域失效
            NotificationCenter.default.post(name: .paicarRehideNavigationBar, object: nil)
        }) {
            PhotoPicker(maxCount: maxImages - currentDrafts.count,
                        onClose: { showPhotoPicker = false }) { images in
                for img in images {
                    guard drafts.indices.contains(current) else { break }
                    if drafts[current].count >= maxImages { break }
                    if let data = img.jpegData(compressionQuality: 0.85) {
                        let fileName = "img_\(Int(Date().timeIntervalSince1970 * 1000))_\(drafts[current].count).jpg"
                        drafts[current].append(DraftImage(fileName: fileName, data: data, uploaded: false))
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showCamera, onDismiss: {
            NotificationCenter.default.post(name: .paicarRehideNavigationBar, object: nil)
        }) {
            CameraCapture(onClose: { showCamera = false }) { image in
                guard drafts.indices.contains(current) else { return }
                if drafts[current].count >= maxImages { return }
                if let data = image.jpegData(compressionQuality: 0.85) {
                    let fileName = "img_\(Int(Date().timeIntervalSince1970 * 1000))_\(drafts[current].count).jpg"
                    drafts[current].append(DraftImage(fileName: fileName, data: data, uploaded: false))
                }
            }
        }
        // 结果弹窗（失败单可单独重试）
        // 用 fullScreenCover 而非 sheet：sheet 是卡片弹窗，上下会露出系统卡片背景(深色=#121212)，
        // 盖不住 pageBg；全屏覆盖后背景铺满整屏，深色统一纯黑
        .fullScreenCover(isPresented: $showResult) {
            resultView
        }
    }

    // MARK: 结果视图（成功/失败 + 失败单重试）

    private var resultView: some View {
        let okCount = results.values.filter { $0.ok }.count
        let skipCount = orders.filter { skipped.contains($0.id) }.count
        let failList = orders.enumerated().filter { !skipped.contains($0.element.id) && results[$0.element.id]?.ok == false }
        return VStack(spacing: 0) {
            Text("结单结果")
                .font(.system(size: 18, weight: .bold))
                .padding(.top, 18)
            // 三段统计：成功 / 跳过 / 失败（跳过的部不上传、不结单、不算失败）
            Text("成功 \(okCount) 部 · 跳过 \(skipCount) 部 · 失败 \(failList.count) 部")
                .font(.system(size: 14))
                .foregroundColor(fg)
                .padding(.top, 6)
            if failList.isEmpty {
                Text(okCount > 0 ? "全部结单成功" : "已跳过全部车辆，未提交任何车")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(okCount > 0 ? Color(red: 0.30, green: 0.68, blue: 0.31) : fg.opacity(0.6))
                    .padding(.top, 10)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(failList, id: \.offset) { idx, o in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(idx + 1). \(o.orderNumber)\(o.carNo.isEmpty ? "" : " \(o.carNo)")")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundColor(fg)
                                    Text(results[o.id]?.msg ?? "")
                                        .font(.system(size: 12))
                                        .foregroundColor(Color.red)
                                }
                                Spacer()
                                Button("重试") {
                                    retryUnit(o.id)
                                }
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.blue)
                                .disabled(submitting)
                            }
                            .padding(10)
                            // 失败单卡片与其它卡片统一：深色纯黑+浅灰描边
                            .background(isDark ? .black : Color(white: 0.94))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(isDark ? Color(white: 0.28) : Color(white: 0.8), lineWidth: 1))
                            .cornerRadius(8)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
            Button {
                // 关闭结果；有成功则通知列表刷新并退出批量页
                if okCount > 0 {
                    PaicarFlags.finishedDirty = true
                    PaicarFlags.dispatchDirty = true
                    NotificationCenter.default.post(name: .paicarBackToAllList, object: nil)
                }
                showResult = false
                presentationMode.wrappedValue.dismiss()
            } label: {
                Text("完成")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(Color.blue)
                    .cornerRadius(10)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
        }
        // 占满全屏再铺背景：确保深色模式下整屏(含上下)都是纯黑，不留系统灰色
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(pageBg)
    }

    // MARK: 重试单个失败单

    private func retryUnit(_ id: String) {
        if submitting { return }
        guard let idx = orders.firstIndex(where: { $0.id == id }) else { return }
        submitting = true
        Task {
            var ok = false
            var msg = ""
            do {
                let detail = try await PaicarApi.dispatchOrderDetail(id: id)
                var orderMap: [String: Any] = detail
                if let o = detail["order"] as? [String: Any] { orderMap = o }
                let st = s(orderMap, "statusCode")
                if st != "004" {
                    msg = "状态已变更(\(st.isEmpty ? "非已分配" : st))，可能已被他人处理"
                } else {
                    try await uploadImages(for: idx)
                    let leaveTime = nowTime()
                    let loadingNum = randomLoadingNum(for: orders[idx])
                    let fr = try await PaicarApi.finish(id: id, leaveTime: leaveTime, finishDesc: "", loadingNum: loadingNum)
                    if fr.ok {
                        ok = true
                        msg = "重试成功"
                    } else {
                        msg = fr.dataMap["msg"] as? String ?? "结单失败"
                    }
                }
            } catch PaicarError.authExpired {
                msg = "登录已失效"
            } catch {
                msg = (error as? PaicarError)?.errorDescription ?? error.localizedDescription
            }
            results[id] = (ok, msg)
            submitting = false
            if ok {
                PaicarFlags.finishedDirty = true
                PaicarFlags.dispatchDirty = true
                retryDone = true
            }
        }
    }

    // MARK: 跳过当前部

    /// 跳过当前部：标记跳过（该部照片即便有也不上传、不结单）；
    /// 非最后一部 → 自动进入下一部；最后一部 → 直接走「提交全部」（跳过并提交）
    private func skipCurrent() {
        guard !submitting, orders.indices.contains(current) else { return }
        skipped.insert(orders[current].id)
        if current < orders.count - 1 {
            current += 1
        } else {
            submitAll()
        }
    }

    // MARK: 提交全部

    private func submitAll() {
        if submitting { return }
        submitting = true
        // 照片总数 = 未跳过各部「还没上传」的照片数之和（已传过的不计入，重试时进度分母不再虚高）
        uploadTotal = drafts.enumerated().reduce(0) { sum, item in
            skipped.contains(orders[item.offset].id) ? sum : sum + item.element.filter { !$0.uploaded }.count
        }
        uploadDone = 0
        showUploadProgress = true
        Task {
            var res: [String: (ok: Bool, msg: String)] = [:]
            // 一次性拿 profile 判断是否需要最少 4 张
            var needMin = true
            do {
                let p = try await PaicarProfileHolder.load()
                needMin = p.rolesId != "4"
            } catch {
                needMin = true
            }
            for (idx, order) in orders.enumerated() {
                // 已跳过的部：不管有没有照片，一律不上传、不查状态、不结单
                if skipped.contains(order.id) { continue }
                let imgs = drafts[idx]
                if imgs.isEmpty {
                    res[order.id] = (false, "未拍照")
                    continue
                }
                if needMin && imgs.count < minImages {
                    res[order.id] = (false, "照片不足 \(imgs.count)/\(minImages) 张")
                    continue
                }
                do {
                    // 提交前查最新状态：防止已被他人结单/撤销/改分配
                    // 注意：getDetail 返回嵌套 order 字段且 statusCode 可能是数字/字符串"null"，
                    // 必须用全局兼容解析 s()（String/NSNumber/null 归一），否则会误判"非已分配"
                    let detail = try await PaicarApi.dispatchOrderDetail(id: order.id)
                    var orderMap: [String: Any] = detail
                    if let o = detail["order"] as? [String: Any] { orderMap = o }
                    let st = s(orderMap, "statusCode")
                    if st != "004" {
                        res[order.id] = (false, "状态已变更(\(st.isEmpty ? "非已分配" : st))，可能已被他人处理")
                        continue
                    }
                    // 并行上传该单所有未传照片
                    try await uploadImages(for: idx)
                    // finish（件数自动随机按车型、发车时间=当前、备注空）
                    let leaveTime = nowTime()
                    let loadingNum = randomLoadingNum(for: order)
                    let fr = try await PaicarApi.finish(id: order.id, leaveTime: leaveTime, finishDesc: "", loadingNum: loadingNum)
                    if fr.ok {
                        res[order.id] = (true, "结单成功")
                    } else {
                        res[order.id] = (false, fr.dataMap["msg"] as? String ?? "结单失败")
                    }
                } catch PaicarError.authExpired {
                    res[order.id] = (false, "登录已失效")
                    break
                } catch {
                    res[order.id] = (false, (error as? PaicarError)?.errorDescription ?? error.localizedDescription)
                }
            }
            results = res
            submitting = false
            showUploadProgress = false
            showResult = true
        }
    }

    /// 并行上传第 idx 部所有未上传照片（对齐单笔结单 uploadAllImages 的判定：ret==200 即成功）
    private func uploadImages(for idx: Int) async throws {
        let pending = drafts[idx].enumerated().filter { !$0.element.uploaded }.map { (index: $0.offset, item: $0.element) }
        guard !pending.isEmpty else { return }
        var successIdx: [Int] = []
        var failed: [String] = []
        try await withThrowingTaskGroup(of: (Int, String?).self) { group in
            for (i, d) in pending {
                group.addTask {
                    do {
                        _ = try await PaicarApi.uploadImage(fileData: d.data, fileName: d.fileName, extra: [("id", orders[idx].id)])
                        return (i, nil)
                    } catch let e {
                        return (i, (e as? PaicarError)?.errorDescription ?? e.localizedDescription)
                    }
                }
            }
            for try await (i, msg) in group {
                if msg == nil {
                    successIdx.append(i)
                    // 每成功上传一张，主线程累加进度（并行上传也按完成数实时计数）
                    await MainActor.run { uploadDone += 1 }
                } else {
                    failed.append("第 \(i + 1) 张：\(msg ?? "")")
                }
            }
        }
        var updated = drafts[idx]
        for i in successIdx {
            let d = updated[i]
            updated[i] = DraftImage(id: d.id, fileName: d.fileName, data: d.data, uploaded: true)
        }
        drafts[idx] = updated
        if !failed.isEmpty {
            throw PaicarError.api("照片上传失败：\n" + failed.joined(separator: "\n"))
        }
    }

    // MARK: 辅助

    private func iconBtn(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 18))
                Text(label)
                    .font(.system(size: 14))
            }
            .foregroundColor(fg)
            .padding(.vertical, 6)
            // 命中区钉死为整个 label 矩形，避免面板关闭后只剩图标区域可点
            .contentShape(Rectangle())
        }
    }

    /// 随机装车件数（按车型，对齐单笔结单）
    /// 优先用派车单实时车型 o.specs；applyList.carSpecs 是历史申请快照，车辆改型后可能残留旧值，
    /// 不能让历史值覆盖当前车型。o.specs 为空时才回退到 applyList。
    private func randomLoadingNum(for o: PaicarDispatchOrder) -> String {
        if !o.specs.isEmpty, let r = paicarLoadingRange(for: o.specs) {
            return "\(Int.random(in: r))"
        }
        for s in o.applyList.map({ $0.carSpecs }) {
            if let r = paicarLoadingRange(for: s) {
                return "\(Int.random(in: r))"
            }
        }
        return ""
    }

    private func nowTime() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date())
    }

    private var imagesGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
            ForEach(currentDrafts) { d in
                VStack(spacing: 2) {
                    if let img = UIImage(data: d.data) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(height: 80)
                            .clipped()
                            .cornerRadius(4)
                    }
                    Button {
                        if !d.uploaded, let idx = drafts[current].firstIndex(where: { $0.id == d.id }) {
                            drafts[current].remove(at: idx)
                        }
                    } label: {
                        Text(d.uploaded ? "已传 ✓" : "✕")
                            .font(.system(size: 10))
                            .foregroundColor(d.uploaded ? Color.green : Color.red)
                    }
                    .disabled(d.uploaded)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}
