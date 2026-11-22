import SwiftUI
import UIKit
import ImageIO

// MARK: - 远程图片加载（兼容 iOS 14）
// 网格用缩略解码（按目标像素解码，快且省内存），全屏预览用原图；
// 只做内存缓存（会话内重复查看秒开），照片不落盘。
// 网络层与派车统一：NSURLConnection 同步 + 硬超时，绕开 iOS 18 URLSession 挂起导致图片永远转圈。

struct PaicarRemoteImage: View {
    let url: URL?
    var targetPixel: CGFloat = 0   // >0 = 按此最大像素缩略解码（网格用）；0 = 原图解码（预览用）
    @State private var image: UIImage?

    private static let cache: URLCache = {
        // 只做内存缓存（会话内重复查看秒开）；不做本地磁盘缓存，照片不落盘
        URLCache(memoryCapacity: 50*1024*1024, diskCapacity: 0)
    }()

    var body: some View {
        Group {
            if let img = image {
                Image(uiImage: img).resizable()
            } else {
                Color.gray.opacity(0.2)
                    .overlay(ProgressView())
                    .onAppear(perform: load)
            }
        }
    }

    private func load() {
        guard image == nil, let url = url else { return }
        if let cached = Self.cache.cachedResponse(for: URLRequest(url: url)),
           let img = decode(cached.data) {
            self.image = img
            return
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        // 与派车网络层一致：NSURLConnection 同步请求 + 硬超时，10 秒内必定返回，
        // 绕开 iOS 18 URLSession 请求永久挂起（timeout/cancel 都不触发 completion）导致图片永远转圈
        DispatchQueue.global().async {
            var response: URLResponse?
            do {
                let data = try NSURLConnection.sendSynchronousRequest(req, returning: &response)
                if let resp = response {
                    Self.cache.storeCachedResponse(CachedURLResponse(response: resp, data: data), for: req)
                }
                if let img = self.decode(data) {
                    DispatchQueue.main.async { self.image = img }
                }
            } catch {
                // 图片加载失败静默：留灰底占位，不打断页面
            }
        }
    }

    /// 缩略解码：targetPixel>0 时用 ImageIO 按目标像素解码（网格图快+省内存），0 时原图解码
    private func decode(_ data: Data) -> UIImage? {
        if targetPixel > 0 {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: targetPixel,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let src = CGImageSourceCreateWithData(data as CFData, nil),
               let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                return UIImage(cgImage: cg)
            }
            return UIImage(data: data)
        }
        return UIImage(data: data)
    }
}

// MARK: - 派车单详情（对应 PaicarDetailActivity）

struct PaicarDetailView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.presentationMode) private var presentationMode
    let orderId: String

    @State private var order: PaicarDispatchOrder?
    @State private var loading = true
    @State private var error = ""
    // 登录失效标记：error 为"登录已失效"时按钮显示"登入"（换 token 自动登入），否则显示"重试"
    @State private var authError = false
    @State private var toastMsg: String?
    @State private var showPreview = false
    @State private var previewIndex = 0
    @State private var acting = false

    private var isDark: Bool { colorScheme == .dark }
    private var fg: Color { isDark ? .white : .black }
    private var pageBg: Color { isDark ? .black : .white }
    private var cardBg: Color { isDark ? .black : .white }
    private var blue: Color { Color(red: 0.08, green: 0.28, blue: 0.75) }

    var body: some View {
        VStack(spacing: 0) {
            // 顶栏：返回 + "详情"居中（右侧无按钮补占位）
            HStack(spacing: 0) {
                Button {
                    presentationMode.wrappedValue.dismiss()
                } label: {
                    Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).foregroundColor(.blue).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                Text("详情")
                    .font(.system(size: 18, weight: .bold))
                    .frame(maxWidth: .infinity)
                Color.clear.frame(width: 40, height: 44)
            }
            .foregroundColor(fg)
            .background(pageBg)

            ScrollView {
                VStack(spacing: 10) {
                    if loading {
                        ProgressView().padding(.top, 160)
                    } else if !error.isEmpty {
                        Text(error).font(.system(size: 14)).foregroundColor(fg).padding(.top, 160)
                        // 登录失效：重试无效（旧 token 永远 410），换成"登入"直接换新 token 自动登入
                        if authError {
                            Button("登入") { PaicarApi.reLoginWithSaved() }
                                .font(.system(size: 14)).foregroundColor(blue).padding(.top, 12)
                        } else {
                            Button("重试") { load() }
                                .font(.system(size: 14)).foregroundColor(blue).padding(.top, 12)
                        }
                    } else if let o = order {
                        headCard(o)
                        infoTiles(o)
                        if !o.images.isEmpty {
                            photosGrid(o)
                        }
                    }
                }
                .padding(16)
            }
            .background(pageBg)

            if let o = order, !loading, error.isEmpty {
                actionBar(o)
            }
        }
        .background(pageBg)
        .navigationBarHidden(true)
        .interactiveEdgeSwipeBack { presentationMode.wrappedValue.dismiss() }
        .onAppear {
            // 只在还没数据时加载：从照片预览（fullScreenCover）关掉回来也会触发 onAppear，
            // 每次都重拉会闪一下转圈；删除照片等真正改数据的操作自己会调 load()
            if order == nil { load() }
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
        .fullScreenCover(isPresented: $showPreview) {
            if let imgs = order?.images {
                PaicarImagePreview(images: imgs, start: previewIndex, dark: isDark)
            }
        }
    }

    // MARK: 头部卡片

    private func headCard(_ o: PaicarDispatchOrder) -> some View {
        VStack(spacing: 6) {
            Text(o.carNo.isEmpty ? "" : o.carNo)
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(fg)
            Text("状态：\(o.statusName)")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(PaicarStyle.statusColor(o.statusCode))
            if let a = o.applyList.first(where: { !$0.createName.isEmpty }) {
                Text("申请派车：\(a.createName) \(a.createTime)")
                    .font(.system(size: 12)).foregroundColor(fg).monospacedDigit()
            }
            if !o.createName.isEmpty {
                Text("创建派车：\(o.createName) \(o.createTime)")
                    .font(.system(size: 12)).foregroundColor(fg).monospacedDigit()
            }
            if !o.receiveName.isEmpty {
                Text("分配车辆：\(o.receiveName) \(o.receiveTime)")
                    .font(.system(size: 12)).foregroundColor(fg).monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(cardBg))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(isDark ? Color(white: 0.28) : Color(white: 0.8), lineWidth: 1))
    }

    // MARK: 信息块

    private func infoTiles(_ o: PaicarDispatchOrder) -> some View {
        VStack(spacing: 0) {
            if let a = o.applyList.first(where: { !$0.routeName.isEmpty }) {
                infoTile("邮路", PaicarStyle.routeLine(a.routeName, a.routeShortName))
            }
            infoTile("车辆规格·装载件数", applyLoadingText(o))
            infoTile("派车单", o.orderNumber)
            infoTile("司机", "\(o.driverName) \(o.driverPhone)")
            infoTile("到达时间", o.receiveTime)
            if !o.leaveTime.isEmpty { infoTile("发车时间", o.leaveTime) }
            if !o.loadingNum.isEmpty { infoTile("实际装载件数", "\(o.loadingNum) 件") }
            if PaicarStyle.volRate(o) > 0 { infoTile("容积利用率", "\(PaicarStyle.volRate(o))%") }
            if !o.finishDesc.isEmpty { infoTile("结单备注", o.finishDesc) }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12).fill(cardBg))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(isDark ? Color(white: 0.28) : Color(white: 0.8), lineWidth: 1))
    }

    private func infoTile(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 12)).foregroundColor(fg)
                .padding(.top, 8)
            Text(value.isEmpty ? "-" : value)
                .font(.system(size: 14)).foregroundColor(fg)
        }
    }

    /// 车辆规格 + 申请件数：一辆车可能拼多张申请单，件数取各申请单 number 之和；
    /// 结单后另有一行「实际装载件数」显示 loadingNum（结单时填的），两者互不覆盖。
    private func applyLoadingText(_ o: PaicarDispatchOrder) -> String {
        let total = o.applyList.reduce(0) { $0 + (Int($1.number) ?? 0) }
        guard total > 0 else { return o.specs }
        return o.specs.isEmpty ? "\(total)件" : "\(o.specs)·\(total)件"
    }

    // MARK: 照片网格

    private func photosGrid(_ o: PaicarDispatchOrder) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("装车照片（点右上角×删除）")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(fg)
                .frame(maxWidth: .infinity)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(Array(o.images.enumerated()), id: \.element.id) { idx, img in
                    ZStack(alignment: .topTrailing) {
                        Button {
                            previewIndex = idx
                            showPreview = true
                        } label: {
                            PaicarRemoteImage(url: URL(string: PaicarApi.imageUrl(img.imageFile)), targetPixel: 400)
                                .frame(height: 72)
                                .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                        Button {
                            deleteImage(img)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundColor(.red)
                                .background(Circle().fill(Color.white))
                        }
                        .offset(x: 6, y: -4)
                    }
                }
            }
        }
        .padding(8)
    }

    private func deleteImage(_ img: PaicarImage) {
        guard let o = order else { return }
        let alert = UIAlertController(title: "删除照片", message: "确认删除这张照片？", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { _ in
            Task {
                do {
                    _ = try await PaicarApi.deleteImage(id: img.id, file: img.imageFile)
                    toastMsg = "已删除"
                    load()
                } catch {
                    toastMsg = (error as? PaicarError)?.errorDescription ?? "删除失败"
                }
            }
        })
        guard let host = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first?.windows.first?.rootViewController else { return }
        var top = host
        while let p = top.presentedViewController { top = p }
        top.present(alert, animated: true)
    }

    // MARK: 底部操作

    private func actionBar(_ o: PaicarDispatchOrder) -> some View {
        let p = PaicarProfileHolder.profile
        let canArrange = o.statusCode == "004" && (p?.rolesId == "1" || p?.rolesId == "7")
        let canRecall = (o.statusCode == "001" || o.statusCode == "003") && (p == nil || o.createId == p!.id || p!.rolesId == "1" || p!.rolesId == "7")
        let canFinish = o.statusCode == "004"

        return HStack(spacing: 8) {
            if canArrange {
                actionBtn("分配车辆", Color(red: 0.08, green: 0.28, blue: 0.75)) {
                    NotificationCenter.default.post(name: .paicarOpenArrange, object: nil, userInfo: ["orderId": o.id])
                }
            }
            if canFinish {
                actionBtn("拍照结单", Color(red: 0.08, green: 0.28, blue: 0.75)) {
                    NotificationCenter.default.post(name: .paicarOpenFinish, object: nil, userInfo: ["orderId": o.id, "mode": ""])
                }
            }
            if o.statusCode == "999" {
                actionBtn("上传照片", Color(red: 0.08, green: 0.28, blue: 0.75)) {
                    NotificationCenter.default.post(name: .paicarOpenFinish, object: nil, userInfo: ["orderId": o.id, "mode": "photos"])
                }
            }
            if canRecall {
                actionBtn("撤销派车", Color.red) {
                    confirmRecall(o)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(pageBg)
    }

    private func actionBtn(_ label: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 14))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 8).fill(color))
        }
    }

    private func confirmRecall(_ o: PaicarDispatchOrder) {
        let alert = UIAlertController(title: "撤销派车", message: "确认撤销派车单 \(o.orderNumber)？", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确认", style: .destructive) { _ in
            acting = true
            Task {
                do {
                    _ = try await PaicarApi.dispatchAction(id: o.id, action: "recall")
                    acting = false
                    toastMsg = "操作成功"
                    PaicarFlags.dispatchDirty = true
                    load()
                } catch PaicarError.authExpired {
                    acting = false
                } catch {
                    acting = false
                    toastMsg = (error as? PaicarError)?.errorDescription ?? error.localizedDescription
                }
            }
        })
        present(alert)
    }

    private func load() {
        loading = true
        error = ""
        authError = false
        Task {
            do {
                let d = try await PaicarApi.dispatchOrderDetail(id: orderId)
                var orderMap: [String: Any] = [:]
                if let o = d["order"] as? [String: Any] { orderMap = o }
                if orderMap["applyList"] == nil, let l = d["applyList"] as? [Any] { orderMap["applyList"] = l }
                if orderMap["images"] == nil, let l = d["imageList"] as? [Any] { orderMap["images"] = l }
                let o = PaicarDispatchOrder.fromJson(orderMap)
                order = o
                // 记录详情页观察到的最新状态：返回列表时与列表旧状态对比，
                // 不一致则列表静默刷新（外部把待分配改成已分配也能追到）
                PaicarFlags.detailSeenState[orderId] = o.statusCode
                loading = false
            } catch PaicarError.authExpired {
                loading = false
                // token 失效：明确提示重新登录（原来只清 loading 会变空白页无任何提示）
                authError = true
                error = "登录已失效，请重新登录"
            } catch let err {
                loading = false
                error = (err as? PaicarError)?.errorDescription ?? err.localizedDescription
            }
        }
    }

    private func present(_ alert: UIAlertController) {
        guard let host = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first?.windows.first?.rootViewController else { return }
        var top = host
        while let presented = top.presentedViewController { top = presented }
        top.present(alert, animated: true)
    }
}

// MARK: - 照片全屏预览（左右滑动、下滑缩小、点外部关闭）

struct PaicarImagePreview: View {
    let images: [PaicarImage]
    @State var start: Int
    let dark: Bool
    @Environment(\.presentationMode) private var presentationMode
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $start) {
                ForEach(Array(images.enumerated()), id: \.element.id) { idx, img in
                    PaicarRemoteImage(url: URL(string: PaicarApi.imageUrl(img.imageFile)))
                        .scaledToFit()
                        .tag(idx)
                        .padding(.horizontal, 20)
                }
            }
            .tabViewStyle(PageTabViewStyle(indexDisplayMode: .never))
            .offset(y: dragOffset)
            .scaleEffect(1 - min(dragOffset / 800, 0.4))
            .opacity(1 - min(dragOffset / 500, 0.6))
            .gesture(
                DragGesture()
                    .onChanged { v in
                        if v.translation.height > 0 { dragOffset = v.translation.height }
                    }
                    .onEnded { v in
                        if v.translation.height > 100 {
                            withAnimation(.easeOut(duration: 0.15)) {
                                dragOffset = 200
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                presentationMode.wrappedValue.dismiss()
                            }
                        } else {
                            withAnimation { dragOffset = 0 }
                        }
                    }
            )
            .onTapGesture {
                presentationMode.wrappedValue.dismiss()
            }
        }
    }
}

// MARK: - 申请单详情（对应 PaicarApplyDetailActivity）

struct PaicarApplyDetailView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.presentationMode) private var presentationMode
    let orderId: String

    @State private var order: PaicarApplyOrder?
    @State private var loading = true
    @State private var acting = false
    @State private var toastMsg: String?

    private var isDark: Bool { colorScheme == .dark }
    private var fg: Color { isDark ? .white : .black }
    private var pageBg: Color { isDark ? .black : .white }
    private var cardBg: Color { isDark ? .black : .white }
    private var blue: Color { Color(red: 0.08, green: 0.28, blue: 0.75) }

    private var isCreator: Bool {
        let p = PaicarProfileHolder.profile
        return p != nil && (order?.createName == p!.name || p!.rolesId == "1" || p!.rolesId == "7")
    }
    private var canEdit: Bool { order?.statusCode == "000" }
    private var canRecall: Bool {
        guard let o = order else { return false }
        let c = o.statusCode
        return c != "002" && c != "000" && c != "003" && c != "004" && c != "999" && isCreator
    }
    private var canDelete: Bool {
        guard let o = order else { return false }
        return (o.statusCode == "000" || o.statusCode.isEmpty ||
                (o.statusCode != "001" && o.statusCode != "003" && o.statusCode != "004" && o.statusCode != "999")) && isCreator
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button {
                    presentationMode.wrappedValue.dismiss()
                } label: {
                    Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).foregroundColor(.blue).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                Text("详情")
                    .font(.system(size: 18, weight: .bold))
                    .frame(maxWidth: .infinity)
                Color.clear.frame(width: 40, height: 44)
            }
            .foregroundColor(fg)
            .background(pageBg)

            ScrollView {
                VStack(spacing: 10) {
                    if loading {
                        ProgressView().padding(.top, 160)
                    } else if let o = order {
                        headCard(o)
                        infoRows(o)
                    }
                }
                .padding(16)
            }
            .background(pageBg)

            if let o = order, !loading, canEdit || canRecall || canDelete {
                HStack(spacing: 8) {
                    if canDelete {
                        actionBtn("删除申请单", red: true) {
                            confirmDelete(o)
                        }
                    }
                    if canRecall {
                        actionBtn("撤回申请", red: true) {
                            confirmRecall(o)
                        }
                    }
                    if canEdit {
                        actionBtn("编辑申请单", red: false) {
                            NotificationCenter.default.post(name: .paicarOpenEditApply, object: nil, userInfo: ["orderId": orderId])
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .background(pageBg)
            }
        }
        .background(pageBg)
        .navigationBarHidden(true)
        .interactiveEdgeSwipeBack { presentationMode.wrappedValue.dismiss() }
        .onAppear {
            if order == nil { refresh() }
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
    }

    private func headCard(_ o: PaicarApplyOrder) -> some View {
        VStack(spacing: 6) {
            Text(o.statusName.isEmpty ? "待派车" : o.statusName)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(blue))
            Text(o.orderNumber)
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(fg)
            Text("创建：\(o.createName) \(o.createTime)")
                .font(.system(size: 12))
                .foregroundColor(fg)
        }
        .frame(maxWidth: .infinity)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(cardBg))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(isDark ? Color(white: 0.28) : Color(white: 0.8), lineWidth: 1))
    }

    private func infoRows(_ o: PaicarApplyOrder) -> some View {
        VStack(spacing: 0) {
            infoRow("客户", o.customerName)
            infoRow("邮路", PaicarStyle.stripRoute(o.routeName.isEmpty ? o.routeShortName : o.routeName))
            infoRow("联系人", "\(o.liaisonName) \(o.liaisonPhone)")
            infoRow("件数", o.number)
            infoRow("体积", o.volume)
            infoRow("申请车型", o.carSpecs)
            infoRow("到达时间", o.arrivalTime)
            infoRow("创建机构", o.organName)
            if !o.remarks.isEmpty { infoRow("备注", o.remarks) }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12).fill(cardBg))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(isDark ? Color(white: 0.28) : Color(white: 0.8), lineWidth: 1))
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.system(size: 12)).foregroundColor(fg).padding(.top, 8)
            Text(value.isEmpty ? "-" : value).font(.system(size: 14)).foregroundColor(fg)
        }
    }

    private func actionBtn(_ label: String, red: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 14))
                .foregroundColor(red ? .red : .white)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 8).fill(red ? Color.clear : blue))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(red ? Color.red : Color.clear, lineWidth: 1))
        }
    }

    private func confirmDelete(_ o: PaicarApplyOrder) {
        let alert = UIAlertController(title: "删除申请单", message: "确认删除申请单？删除后不可恢复。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确认删除", style: .destructive) { _ in
            acting = true
            Task {
                do {
                    _ = try await PaicarApi.applyOrderAction(id: orderId, action: "delete")
                    // 通知列表页数据已变：返回派车单界面时自动重载
                    PaicarFlags.dispatchDirty = true
                    presentationMode.wrappedValue.dismiss()
                } catch PaicarError.authExpired {
                    acting = false
                } catch {
                    acting = false
                    toastMsg = (error as? PaicarError)?.errorDescription ?? error.localizedDescription
                }
            }
        })
        present(alert)
    }

    private func confirmRecall(_ o: PaicarApplyOrder) {
        let alert = UIAlertController(title: "撤回申请", message: "确认撤回申请单 \(o.orderNumber)？撤回后状态变为待提交。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确认", style: .destructive) { _ in
            acting = true
            Task {
                do {
                    _ = try await PaicarApi.applyOrderAction(id: orderId, action: "recall")
                    acting = false
                    toastMsg = "已撤回，状态变为待提交"
                    // 通知列表页数据已变：返回派车单界面时 onAppear 检测到脏标记自动重载
                    PaicarFlags.dispatchDirty = true
                    refresh()
                } catch PaicarError.authExpired {
                    acting = false
                } catch {
                    acting = false
                    toastMsg = (error as? PaicarError)?.errorDescription ?? error.localizedDescription
                }
            }
        })
        present(alert)
    }

    private func refresh() {
        loading = true
        Task {
            do {
                let d = try await PaicarApi.applyOrderDetail(id: orderId)
                order = PaicarApplyOrder.fromJson(d)
                loading = false
            } catch PaicarError.authExpired {
                loading = false
            } catch {
                loading = false
            }
        }
    }

    private func present(_ alert: UIAlertController) {
        guard let host = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first?.windows.first?.rootViewController else { return }
        var top = host
        while let presented = top.presentedViewController { top = presented }
        top.present(alert, animated: true)
    }
}
