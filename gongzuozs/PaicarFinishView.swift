import SwiftUI
import PhotosUI
import UIKit

// MARK: - 拍照结单（对应 PaicarFinishActivity）

struct PaicarFinishView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.presentationMode) private var presentationMode
    let orderId: String
    var mode = ""   // "photos" = 只上传照片

    @State private var order: PaicarDispatchOrder?
    @State private var draftImages: [DraftImage] = []
    @State private var leaveTime = ""
    @State private var loadingNum = ""
    @State private var finishDesc = ""
    @State private var saving = false
    @State private var toastMsg: String?
    @State private var showPhotoPicker = false
    @State private var showCamera = false

    private let minImages = 4
    private let maxImages = 4

    private var photoOnly: Bool { mode == "photos" }
    private var isDark: Bool { colorScheme == .dark }
    private var fg: Color { isDark ? .white : .black }
    private var pageBg: Color { isDark ? .black : .white }
    private var inputBg: Color { isDark ? .black : Color(white: 0.96) }
    private var border: Color { isDark ? Color(white: 0.33) : Color(white: 0.8) }
    private var hintColor: Color { isDark ? Color(white: 0.67) : Color(white: 0.53) }

    var body: some View {
        VStack(spacing: 0) {
            // 顶栏：← + 居中标题
            HStack(spacing: 0) {
                Button {
                    presentationMode.wrappedValue.dismiss()
                } label: {
                    Image(systemName: "chevron.left").font(.system(size: 18, weight: .semibold)).foregroundColor(.blue).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                Text(photoOnly ? "上传照片" : "拍照结单")
                    .font(.system(size: 18, weight: .bold))
                    .frame(maxWidth: .infinity)
                Color.clear.frame(width: 40, height: 44)
            }
            .foregroundColor(fg)
            .background(pageBg)

            ScrollView {
                VStack(spacing: 0) {
                    if let o = order {
                        // 信息三行（对齐批量结单/列表卡片）：第一排「车型 - 司机 - 车牌」，第二排邮路，第三排客户名；居中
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
                            .disabled(draftImages.count >= maxImages)
                            .opacity(draftImages.count >= maxImages ? 0.4 : 1)
                            Text(photoOnly ? "装车照片" : "装车照片·共需要 \(minImages) 张")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(fg)
                                .frame(maxWidth: .infinity)
                            iconBtn("camera.fill", "拍照") {
                                showCamera = true
                            }
                            .disabled(draftImages.count >= maxImages || !UIImagePickerController.isSourceTypeAvailable(.camera))
                            .opacity(draftImages.count >= maxImages || !UIImagePickerController.isSourceTypeAvailable(.camera) ? 0.4 : 1)
                        }
                        .padding(.horizontal, 16)

                        imagesGrid

                        if !photoOnly {
                            section("装车件数")
                            TextField("填写装载件数", text: $loadingNum)
                                .keyboardType(.numberPad)
                                .font(.system(size: 14))
                                .foregroundColor(fg)
                                .accentColor(fg)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 12)
                                .frame(height: 44)
                                .background(inputBg)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(border, lineWidth: 1))
                                .padding(.horizontal, 16)

                            section("发车时间")
                            Button {
                                pickLeaveTime()
                            } label: {
                                Text(leaveTime)
                                    .font(.system(size: 14))
                                    .foregroundColor(fg)
                                    .frame(maxWidth: .infinity)
                                    .padding(12)
                                    .background(inputBg)
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(border, lineWidth: 1))
                            }
                            .padding(.horizontal, 16)

                            section("备注")
                            TextField("选填", text: $finishDesc)
                                .font(.system(size: 14))
                                .foregroundColor(fg)
                                .accentColor(fg)
                                .multilineTextAlignment(.center)
                                .padding(12)
                                .frame(minHeight: 88, alignment: .top)
                                .background(inputBg)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(border, lineWidth: 1))
                                .padding(.horizontal, 16)
                        }

                        Button {
                            submit()
                        } label: {
                            Text(saving ? "提交中…" : (photoOnly ? "保存照片" : "提交结单"))
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 48)
                                .background(Color.blue)
                                .cornerRadius(10)
                        }
                        .disabled(saving)
                        .padding(.horizontal, 16)
                        .padding(.top, 28)
                        .padding(.bottom, 32)
                    } else {
                        ProgressView().padding(.top, 160)
                    }
                }
            }
            .background(pageBg)
        }
        .background(pageBg)
        .navigationBarHidden(true)
        .interactiveEdgeSwipeBack { presentationMode.wrappedValue.dismiss() }
        .onAppear {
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
        .sheet(isPresented: $showPhotoPicker) {
            PhotoPicker(maxCount: maxImages - draftImages.count,
                        onClose: { showPhotoPicker = false }) { images in
                for img in images {
                    if draftImages.count >= maxImages { break }
                    if let data = img.jpegData(compressionQuality: 0.85) {
                        let fileName = "img_\(Int(Date().timeIntervalSince1970 * 1000))_\(draftImages.count).jpg"
                        draftImages.append(DraftImage(fileName: fileName, data: data, uploaded: false))
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraCapture(onClose: { showCamera = false }) { image in
                if draftImages.count >= maxImages { return }
                if let data = image.jpegData(compressionQuality: 0.85) {
                    let fileName = "img_\(Int(Date().timeIntervalSince1970 * 1000))_\(draftImages.count).jpg"
                    draftImages.append(DraftImage(fileName: fileName, data: data, uploaded: false))
                }
            }
        }
    }

    private func section(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 14, weight: .bold))
            .foregroundColor(fg)
            .frame(maxWidth: .infinity)
            .padding(.top, 20)
            .padding(.bottom, 8)
    }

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
        }
    }

    /// 车牌排最前，邮路只取"-"后面的内容（对应安卓 render 的 route 逻辑）
    private func routeLine(_ o: PaicarDispatchOrder) -> String {
        let tail = o.applyList.first.map { a -> String in
            var t = a.routeName
            if let idx = t.firstIndex(of: "-") {
                t = String(t[t.index(after: idx)...])
            }
            if !a.routeShortName.isEmpty { t += "(\(a.routeShortName))" }
            return t
        } ?? ""
        return (o.carNo.isEmpty ? "" : o.carNo + " ") + tail
    }

    private var imagesGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
            ForEach(draftImages) { d in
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
                        if !d.uploaded, let idx = draftImages.firstIndex(where: { $0.id == d.id }) {
                            draftImages.remove(at: idx)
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

    private func load() {
        Task {
            do {
                let d = try await PaicarApi.dispatchOrderDetail(id: orderId)
                var orderMap: [String: Any] = [:]
                if let o = d["order"] as? [String: Any] { orderMap = o }
                if orderMap["applyList"] == nil, let l = d["applyList"] as? [Any] { orderMap["applyList"] = l }
                if orderMap["images"] == nil, let l = d["imageList"] as? [Any] { orderMap["images"] = l }
                let o = PaicarDispatchOrder.fromJson(orderMap)
                order = o
                randomLoadingNum()
                leaveTime = nowTime()
                // 草稿机制已删除：照片只存内存，进页面不恢复任何旧照片
            } catch PaicarError.authExpired {
                // 被顶号：不自动退页，停在原地等全局弹窗（AuthDialog）的 取消/重新登录 决定下一步。
                // 本页无 loading 状态，全局弹窗负责后续导航，这里什么都不用做。
            } catch {
                toastMsg = (error as? PaicarError)?.errorDescription ?? error.localizedDescription
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    presentationMode.wrappedValue.dismiss()
                }
            }
        }
    }

    /// 随机装载件数（对应安卓：按车型）
    /// 优先用派车单实时车型 order.specs（服务端最新值，车辆被改型后这里会跟着变）；
    /// applyList 里的 carSpecs 是客户申请时的历史快照，车辆从 9.6 改成 5.3 后它仍可能残留 "9.6"，
    /// 不能让历史值覆盖当前车型。只有 order.specs 为空时才回退到 applyList。
    private func randomLoadingNum() {
        let primary = order?.specs ?? ""
        if !primary.isEmpty, let r = paicarLoadingRange(for: primary) {
            loadingNum = "\(Int.random(in: r))"
            return
        }
        for s in (order?.applyList.map { $0.carSpecs } ?? []) {
            if let r = paicarLoadingRange(for: s) {
                loadingNum = "\(Int.random(in: r))"
                return
            }
        }
    }

    private func nowTime() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: Date())
    }

    private func pickLeaveTime() {
        let datePicker = UIAlertController(title: "发车时间", message: nil, preferredStyle: .actionSheet)
        let quick = ["现在", "15 分钟后", "30 分钟后", "1 小时后"]
        for q in quick {
            datePicker.addAction(UIAlertAction(title: q, style: .default) { _ in
                var interval: TimeInterval = 0
                if q == "15 分钟后" { interval = 900 }
                if q == "30 分钟后" { interval = 1800 }
                if q == "1 小时后" { interval = 3600 }
                leaveTime = formatTime(Date().addingTimeInterval(interval))
            })
        }
        datePicker.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(datePicker)
    }

    private func formatTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: d)
    }

    // MARK: 提交

    private func submit() {
        if saving { return }
        if photoOnly {
            submitPhotosOnly()
            return
        }
        saving = true
        Task {
            do {
                // 用 load() 而不是缓存：进页面后 profile 可能还没拉取（nil），
                // 用缓存会让 rolesId 判断失效，误要求 4 张照片
                let p = try await PaicarProfileHolder.load()
                let needMin = p.rolesId != "4"
                if needMin && draftImages.count < minImages {
                    saving = false
                    toastMsg = "照片不能少于 \(minImages) 张"
                    return
                }
                if (Int(loadingNum) ?? 0) < 1 {
                    saving = false
                    toastMsg = "请填写装车件数"
                    return
                }
                if leaveTime.isEmpty {
                    saving = false
                    toastMsg = "请选择发车时间"
                    return
                }
                // 1) 并行上传未传照片（对齐安卓：ret==200 即成功，不再检查 data.code，
                //    并发上传避免 4 张串行太慢）
                try await uploadAllImages()
                // 2) 提交结单
                let fr = try await PaicarApi.finish(id: orderId, leaveTime: leaveTime,
                                                    finishDesc: finishDesc.trimmingCharacters(in: .whitespacesAndNewlines),
                                                    loadingNum: loadingNum)
                if fr.ok {
                    // 成功时保持 saving=true 直到页面关闭，避免 1 秒关闭窗口内连点重复结单
                    PaicarFlags.finishedDirty = true
                    PaicarFlags.dispatchDirty = true
                    toastMsg = "结单成功"
                    // 通知列表: 切回"全部"并刷新, 刚结的单归入已结单、从全部消失
                    NotificationCenter.default.post(name: .paicarBackToAllList, object: nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        presentationMode.wrappedValue.dismiss()
                    }
                } else {
                    saving = false
                    toastMsg = (fr.dataMap["msg"] as? String) ?? "结单失败"
                }
            } catch PaicarError.authExpired {
                saving = false
            } catch {
                saving = false
                toastMsg = (error as? PaicarError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func submitPhotosOnly() {
        if saving { return }
        // 一张都没选就点保存会提示"照片已保存"但实际什么都没传，先拦住
        if draftImages.isEmpty { toastMsg = "请先选择照片"; return }
        saving = true
        Task {
            do {
                try await uploadAllImages()
                saving = false
                toastMsg = "照片已保存"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    presentationMode.wrappedValue.dismiss()
                }
            } catch PaicarError.authExpired {
                saving = false
            } catch {
                saving = false
                toastMsg = (error as? PaicarError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// 并行上传所有未上传照片。
    /// 成功判定对齐安卓：服务端 ret==200（parseBody 已校验）即视为成功，不再检查 data.code——
    /// 之前因服务端返回无 code 字段而误判"照片上传失败"，导致传不上去/只传一张。
    /// 并发上传避免 4 张串行等待，显著加快上传速度。
    private func uploadAllImages() async throws {
        let pending = draftImages.enumerated().filter { !$0.element.uploaded }.map { (index: $0.offset, item: $0.element) }
        guard !pending.isEmpty else { return }
        var successIdx: [Int] = []
        var failed: [String] = []
        try await withThrowingTaskGroup(of: (Int, String?).self) { group in
            for (i, d) in pending {
                group.addTask {
                    do {
                        _ = try await PaicarApi.uploadImage(fileData: d.data, fileName: d.fileName, extra: [("id", self.orderId)])
                        return (i, nil)
                    } catch let e {
                        return (i, (e as? PaicarError)?.errorDescription ?? e.localizedDescription)
                    }
                }
            }
            for try await (i, msg) in group {
                if msg == nil {
                    successIdx.append(i)
                } else {
                    failed.append("第 \(i + 1) 张：\(msg ?? "")")
                }
            }
        }
        // 局部数组更新后一次性写回，避免并发访问 @State
        var updated = draftImages
        for i in successIdx {
            let d = updated[i]
            updated[i] = DraftImage(id: d.id, fileName: d.fileName, data: d.data, uploaded: true)
        }
        draftImages = updated
        if !failed.isEmpty {
            throw PaicarError.api("照片上传失败：\n" + failed.joined(separator: "\n"))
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

struct DraftImage: Identifiable {
    /// 稳定 id：删除中间一张后，后面的格子不会因为下标前移而"错位显示/删错图"
    let id: UUID
    let fileName: String
    let data: Data
    let uploaded: Bool

    init(id: UUID = UUID(), fileName: String, data: Data, uploaded: Bool) {
        self.id = id
        self.fileName = fileName
        self.data = data
        self.uploaded = uploaded
    }
}

// MARK: - 相册多选（PHPicker）

struct PhotoPicker: UIViewControllerRepresentable {
    let maxCount: Int
    /// 选择完成/取消时立刻通知 SwiftUI 收起 sheet。
    /// 不能只靠 UIKit 的 picker.dismiss：PHPicker 是跨进程的 remote view controller，
    /// App 切到微信再回来、照片库刷新后，收起发生在系统那一侧，SwiftUI 收不到
    /// presentationControllerDidDismiss，isPresented 会一直是 true，sheet 容器
    /// （含那层透明、拦截触摸的 dimming view）留在最上层，导致整页按钮全点不动。
    let onClose: () -> Void
    let onPick: ([UIImage]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = max(maxCount, 1)
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: PhotoPicker
        init(_ parent: PhotoPicker) { self.parent = parent }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            // 先同步收起：由 SwiftUI 的 binding 负责关闭 sheet，不再用 picker.dismiss
            // （跨进程 picker 的 dismiss 不会同步回 SwiftUI，会留下透明拦截层）
            parent.onClose()
            var images: [UIImage] = []
            let group = DispatchGroup()
            for result in results {
                group.enter()
                result.itemProvider.loadObject(ofClass: UIImage.self) { obj, _ in
                    if let img = obj as? UIImage { images.append(img) }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                self.parent.onPick(images)
            }
        }
    }
}

// MARK: - 相机拍照

struct CameraCapture: UIViewControllerRepresentable {
    /// 拍照完成/取消时立刻通知 SwiftUI 收起 fullScreenCover（理由同 PhotoPicker）
    let onClose: () -> Void
    let onCapture: (UIImage) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            picker.sourceType = .camera
        }
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraCapture
        init(_ parent: CameraCapture) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            parent.onClose()
            if let img = info[.originalImage] as? UIImage {
                parent.onCapture(img)
            }
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onClose()
        }
    }
}
