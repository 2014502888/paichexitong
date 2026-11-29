import SwiftUI
import Network
import Foundation
import Darwin

// MARK: - Win7 运行库（.NET Framework 4.8）
//
// 手机先把官方离线包下到自己的沙盒里，再在手机上开一个极简网页服务，
// 电脑用浏览器打开「http://手机IP:8899」就能把它下到电脑上。
// 文件放在 Library/Application Support/PrintHelper/，不进「文件」App，也不进 iCloud 备份。

enum NetRuntimeStore {

    static let fileName = "NDP48-x86-x64-AllOS-ENU.exe"

    static var dir: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PrintHelper", isDirectory: true)
        if !fm.fileExists(atPath: base.path) {
            try? fm.createDirectory(at: base, withIntermediateDirectories: true)
            markExcludedFromBackup(base)
        }
        return base
    }

    static var file: URL { dir.appendingPathComponent(fileName) }

    static var fileSize: Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// 允许一点误差，但必须明显是个完整包
    static var isReady: Bool { fileSize > 100_000_000 }

    static var sizeText: String {
        String(format: "%.0f MB", Double(fileSize) / 1_048_576.0)
    }

    static func markExcludedFromBackup(_ url: URL) {
        var u = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? u.setResourceValues(values)
    }

    static func remove() {
        try? FileManager.default.removeItem(at: file)
    }
}

/// 只认 WiFi（en0）的 IPv4。蜂窝网的 10.x 地址电脑根本连不上，不能拿来当下载地址
func runtimeLocalIPv4() -> String? {
    var addrs: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&addrs) == 0, let first = addrs else { return nil }
    defer { freeifaddrs(addrs) }

    var p = first
    while true {
        let flags = Int32(p.pointee.ifa_flags)
        let isUp = (flags & IFF_UP) != 0
        let isLoop = (flags & IFF_LOOPBACK) != 0
        if isUp && !isLoop, let addr = p.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
            let name = String(cString: p.pointee.ifa_name)
            if name == "en0" {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let rc = getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                     &host, socklen_t(host.count),
                                     nil, 0, NI_NUMERICHOST)
                if rc == 0 { return String(cString: host) }
            }
        }
        guard let next = p.pointee.ifa_next else { break }
        p = next
    }
    return nil
}

// MARK: - 下载

final class RuntimeDownloader: NSObject, ObservableObject, URLSessionDownloadDelegate {

    static let shared = RuntimeDownloader()

    @Published var running = false
    @Published var progress: Double = 0
    @Published var errorText: String?

    private var session: URLSession!
    private var task: URLSessionDownloadTask?

    override init() {
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 1800
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
    }

    func start() {
        guard !running else { return }
        guard let url = URL(string: "https://go.microsoft.com/fwlink/?LinkId=2088631") else {
            errorText = "下载地址不对"
            return
        }
        errorText = nil
        progress = 0
        running = true
        let t = session.downloadTask(with: url)
        task = t
        t.resume()
    }

    func cancel() {
        task?.cancel()
        task = nil
        running = false
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress = min(1.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let size = (try? FileManager.default.attributesOfItem(atPath: location.path))
            .flatMap { ($0[.size] as? NSNumber)?.int64Value } ?? 0
        guard size > 100_000_000 else {
            errorText = "下载下来的文件不对（只有 \(size) 字节），网络可能有问题，重试一次。"
            return
        }
        let dst = NetRuntimeStore.file
        let fm = FileManager.default
        try? fm.removeItem(at: dst)
        do {
            try fm.moveItem(at: location, to: dst)
            NetRuntimeStore.markExcludedFromBackup(dst)
        } catch {
            errorText = "存到手机上失败：\(error.localizedDescription)"
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        running = false
        self.task = nil
        if let error = error {
            let e = error as NSError
            if e.code != NSURLErrorCancelled {
                errorText = "下载失败：\(e.localizedDescription)"
            }
        }
    }
}

// MARK: - 局域网网页服务

final class RuntimeFileServer: ObservableObject {

    /// App 级单例：切页、退到别的系统不会把网页服务断掉，115MB 传一半断掉太心疼
    static let shared = RuntimeFileServer()

    @Published var running = false
    @Published var address: String?
    @Published var errorText: String?

    private var listener: NWListener?
    private var actualPort: UInt16 = 0
    /// 优先 8899，被别的程序占了就往上顺延；这些也不行才交给系统随便给
    private let preferredPorts: [UInt16] = [8899, 8900, 8901, 8902, 8903, 8904]
    private var portIndex = 0
    private let serverQueue = DispatchQueue(label: "printhelper.runtime.server",
                                            qos: .userInitiated,
                                            attributes: .concurrent)

    deinit {
        listener?.cancel()
    }

    func start() {
        guard !running else { return }
        errorText = nil
        actualPort = 0
        portIndex = 0
        listenNext()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        actualPort = 0
        portIndex = 0
        running = false
        address = nil
    }

    private func listenNext() {
        if portIndex >= preferredPorts.count {
            listenOnSystemPort()
            return
        }
        let want = preferredPorts[portIndex]
        guard let p = NWEndpoint.Port(rawValue: want) else {
            portIndex += 1
            listenNext()
            return
        }
        do {
            let l = try NWListener(using: .tcp, on: p)
            listener = l
            wire(l, canFallback: true)
            l.start(queue: serverQueue)
        } catch {
            portIndex += 1
            listenNext()
        }
    }

    /// 8899～8904 全被占时才走这里，让系统自己分配
    private func listenOnSystemPort() {
        do {
            let l = try NWListener(using: .tcp)
            listener = l
            wire(l, canFallback: false)
            l.start(queue: serverQueue)
        } catch {
            errorText = "网页服务起不来：\(error.localizedDescription)"
        }
    }

    private func wire(_ l: NWListener, canFallback: Bool) {
        l.newConnectionHandler = { [weak self] conn in
            self?.serve(conn)
        }
        l.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                let port = l.port?.rawValue ?? 0
                DispatchQueue.main.async {
                    self.actualPort = port
                    self.running = true
                    self.refreshAddress()
                }
            case .failed(let e):
                // 端口被占时系统有的报 .failed、有的报 .waiting，两个都得往下顺延
                self.fallbackOrFail(e, canFallback: canFallback)
            case .waiting(let e):
                self.fallbackOrFail(e, canFallback: canFallback)
            default:
                break
            }
        }
    }

    /// 一个端口起不来就顺延，顺延到头还不行才报错
    private func fallbackOrFail(_ e: NWError, canFallback: Bool) {
        DispatchQueue.main.async {
            self.listener?.cancel()
            self.listener = nil
            if canFallback {
                self.portIndex += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    self.listenNext()
                }
            } else {
                self.running = false
                self.address = nil
                self.errorText = "网页服务起不来：\(e.localizedDescription)"
            }
        }
    }

    private func refreshAddress() {
        guard actualPort != 0 else { return }
        if let ip = runtimeLocalIPv4() {
            address = "http://\(ip):\(actualPort)/"
        } else {
            address = nil
            errorText = "手机没连上 WiFi，连上再打开。"
        }
    }

    // MARK: 连接处理

    private func serve(_ conn: NWConnection) {
        conn.stateUpdateHandler = { [weak conn] state in
            if case .failed = state { conn?.cancel() }
        }
        conn.start(queue: serverQueue)
        receiveHead(conn, buffer: Data())
    }

    private func receiveHead(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isEnd, error in
            guard let self = self else { conn.cancel(); return }
            if error != nil { conn.cancel(); return }
            var buf = buffer
            if let d = data { buf.append(d) }
            if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(data: buf.subdata(in: 0..<range.lowerBound), encoding: .utf8) ?? ""
                self.route(conn, head: head)
            } else if buf.count > 65536 || isEnd {
                conn.cancel()
            } else {
                self.receiveHead(conn, buffer: buf)
            }
        }
    }

    private func route(_ conn: NWConnection, head: String) {
        let firstLine = head.split(separator: "\r\n").first.map(String.init) ?? ""
        let parts = firstLine.split(separator: " ")
        let path = parts.count >= 2 ? String(parts[1]) : "/"
        if path.hasPrefix("/runtime"), NetRuntimeStore.isReady {
            sendFile(conn)
        } else {
            sendPage(conn)
        }
    }

    private func sendPage(_ conn: NWConnection) {
        let ready = NetRuntimeStore.isReady
        let size = NetRuntimeStore.sizeText
        let middle: String
        if ready {
            middle = "<p>已就绪，大小 \(size)。</p>"
                + "<p><a style=\"display:inline-block;padding:14px 26px;background:#0a7f5a;"
                + "color:#fff;border-radius:8px;text-decoration:none;font-size:18px\" "
                + "href=\"/runtime\">下载到这台电脑</a></p>"
                + "<p style=\"color:#666;font-size:14px\">下完把文件放进打印助手所在的文件夹，"
                + "再双击打印助手，它就会自己装。</p>"
        } else {
            middle = "<p>手机上还没下载好运行库，先回手机点「下载运行库」。</p>"
        }
        let html = "<!doctype html><html><head><meta charset=\"utf-8\">"
            + "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
            + "<title>Win7 运行库</title></head>"
            + "<body style=\"font:16px -apple-system,sans-serif;margin:24px;line-height:1.6\">"
            + "<h2>.NET Framework 4.8 运行库</h2>" + middle
            + "</body></html>"
        let body = Data(html.utf8)
        let headText = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Cache-Control: no-store\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(headText.utf8), completion: .contentProcessed { _ in
            conn.send(content: body, completion: .contentProcessed { _ in
                conn.cancel()
            })
        })
    }

    private func sendFile(_ conn: NWConnection) {
        let path = NetRuntimeStore.file.path
        guard let fh = FileHandle(forReadingAtPath: path) else { conn.cancel(); return }
        let size = NetRuntimeStore.fileSize
        let headText = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n"
            + "Cache-Control: no-store\r\n"
            + "Content-Length: \(size)\r\n"
            + "Content-Disposition: attachment; filename=\"\(NetRuntimeStore.fileName)\"\r\n"
            + "Connection: close\r\n\r\n"
        conn.send(content: Data(headText.utf8), completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? fh.close()
                conn.cancel()
                return
            }
            self?.pump(conn, fh: fh, left: size)
        })
    }

    /// 分块发，不把 116MB 读进内存
    private func pump(_ conn: NWConnection, fh: FileHandle, left: Int64) {
        if left <= 0 {
            try? fh.close()
            conn.cancel()
            return
        }
        let chunk = (try? fh.read(upToCount: 262_144)) ?? Data()
        if chunk.isEmpty {
            try? fh.close()
            conn.cancel()
            return
        }
        conn.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? fh.close()
                conn.cancel()
                return
            }
            self?.pump(conn, fh: fh, left: left - Int64(chunk.count))
        })
    }
}

// MARK: - 设置页里那一节

struct NetRuntimeSection: View {

    @ObservedObject private var dl = RuntimeDownloader.shared
    /// 单例：切页不再把服务停掉，115MB 传到一半被断很麻烦
    @ObservedObject private var server = RuntimeFileServer.shared
    @State private var hasFile = NetRuntimeStore.isReady
    @State private var showDeleteAsk = false

    var body: some View {
        Section {
            if dl.running {
                ProgressView(value: dl.progress) {
                    Text("正在下载 \(Int(dl.progress * 100))%")
                        .font(.subheadline)
                        .monospacedDigit()
                }
                Button {
                    dl.cancel()
                } label: {
                    Text("取消下载").foregroundColor(.red)
                }
            } else if hasFile {
                HStack {
                    Text("已下载").foregroundColor(.primary)
                    Spacer()
                    Text(NetRuntimeStore.sizeText)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
                if server.running {
                    if let addr = server.address {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("电脑浏览器打开这个地址")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                            Text(addr)
                                .foregroundColor(.blue)
                                .monospacedDigit()
                                .textSelection(.enabled)
                        }
                    } else {
                        Text(server.errorText ?? "手机没连上 WiFi")
                            .font(.footnote)
                            .foregroundColor(.red)
                    }
                    Button {
                        server.stop()
                    } label: {
                        Text("关掉网页服务").foregroundColor(.orange)
                    }
                } else {
                    Button {
                        hasFile = NetRuntimeStore.isReady
                        server.start()
                    } label: {
                        Text("打开网页服务").foregroundColor(.blue)
                    }
                    if let e = server.errorText {
                        Text(e).font(.footnote).foregroundColor(.red)
                    }
                }
                Button {
                    showDeleteAsk = true
                } label: {
                    Text("删除运行库").foregroundColor(.red)
                }
            } else {
                Button {
                    dl.start()
                } label: {
                    Text("下载运行库（116MB）").foregroundColor(.blue)
                }
                if let e = dl.errorText {
                    Text(e).font(.footnote).foregroundColor(.red)
                }
            }
        } header: {
            Text("Win7 运行库（.NET Framework 4.8）")
        } footer: {
            Text("Win7 第一次打开打印助手会提示缺这个运行库。先在这下到手机上，再打开网页服务，电脑浏览器打开上面的地址下到电脑。下完是 121,346,568 字节（约 116 MB），电脑上右键看文件大小对不对，对不上就重新下。这个网页服务开一次就一直在，切页、回别的系统都不会断，传完记得回来点「关掉网页服务」。下载运行库期间手机别锁屏、别切到别的 App。如果系统问是否允许访问本地网络，点允许。Win10/11 用不着这一节。")
                .foregroundColor(.secondary)
        }
        .listRowBackground(Color(UIColor.tertiarySystemBackground))
        .onAppear {
            hasFile = NetRuntimeStore.isReady
        }
        .onChange(of: dl.running) { running in
            if !running { hasFile = NetRuntimeStore.isReady }
        }
        .alert(isPresented: $showDeleteAsk) {
            Alert(title: Text("删除运行库？"),
                  message: Text("删掉后要重新下 116MB。电脑上已经装好的不受影响。"),
                  primaryButton: .destructive(Text("删除")) {
                      NetRuntimeStore.remove()
                      hasFile = false
                      server.stop()
                  },
                  secondaryButton: .cancel(Text("取消")))
        }
    }
}
