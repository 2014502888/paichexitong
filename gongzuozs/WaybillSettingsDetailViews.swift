import SwiftUI
import UIKit

// MARK: - 寄件人信息

/// 只读显示当前的寄件人，最下面那个蓝色按钮点下去才进编辑态，改完点「完成」写回。
struct SenderInfoSettingsView: View {

    @Binding var draft: SenderProfile
    var onCommit: () -> Void

    @State private var isEditing = false
    @State private var showClearAsk = false
    @State private var showMaskEditor = false
    @State private var maskEditorCommitted = false
    @AppStorage(WaybillPrivacy.senderEncryptKey) private var encryptSender = false

    var body: some View {
        List {
            Section {
                if isEditing {
                    editRow("姓名", "请输入姓名", text: $draft.name)
                    editRow("手机号", "请输入手机号", text: $draft.mobile, keyboard: .numberPad)
                    AreaPickerRow(prov: $draft.prov, city: $draft.city, county: $draft.county)
                    editRow("详细地址", "请输入详细地址", text: $draft.address)
                } else {
                    infoRow("姓名", draft.name)
                    infoRow("手机号", draft.mobile)
                    infoRow("省 / 市 / 区",
                            [draft.prov, draft.city, draft.county]
                                .filter { !$0.isEmpty }
                                .joined(separator: " "))
                    infoRow("详细地址", draft.address)
                }

                if isEditing {
                    HStack(spacing: 8) {
                        Text("寄件人信息加密")
                            .font(.subheadline)
                            .foregroundColor(.primary)
                        Toggle("", isOn: $encryptSender)
                            .labelsHidden()
                            .onChange(of: encryptSender) { value in
                                // 打开开关就进规则页：设哪一项、从第几位到第几位
                                if value { showMaskEditor = true }
                            }
                        Spacer(minLength: 8)
                        Text("清空以上寄件人信息")
                            .font(.subheadline)
                            .foregroundColor(.red)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(Color.red, lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { showClearAsk = true }
                    }
                }
            } header: {
                Text("寄件人").foregroundColor(.primary)
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            Section {
                Button(isEditing ? "完成" : "编辑寄件人信息") {
                    if isEditing { onCommit() }
                    isEditing.toggle()
                }
                .foregroundColor(.blue)
            } footer: {
                Text("点「编辑寄件人信息」才开始改，改完点「完成」保存。")
                    .foregroundColor(.secondary)
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))
        }
        .navigationTitle("寄件人信息")
        .navigationBarTitleDisplayMode(.inline)
        .alert(isPresented: $showClearAsk) {
            Alert(title: Text("清空寄件人信息"),
                  message: Text("姓名、手机、省市区和详细地址会全部清空。"),
                  primaryButton: .destructive(Text("清空")) {
                      draft.name = ""
                      draft.mobile = ""
                      draft.prov = ""
                      draft.city = ""
                      draft.county = ""
                      draft.address = ""
                      onCommit()
                  },
                  secondaryButton: .cancel(Text("取消")))
        }
        .sheet(isPresented: $showMaskEditor, onDismiss: {
            // 没点「完成」就退出来，说明没打算启用，开关退回关闭
            if !maskEditorCommitted { encryptSender = false }
            maskEditorCommitted = false
        }) {
            SenderMaskEditorView(sender: draft) {
                maskEditorCommitted = true
            }
        }
        .onDisappear { onCommit() }
    }

    private func editRow(_ title: String, _ placeholder: String, text: Binding<String>,
                         keyboard: UIKeyboardType = .default) -> some View {
        HStack {
            Text(title).foregroundColor(.primary)
            TextField(placeholder, text: text)
                .keyboardType(keyboard)
                .multilineTextAlignment(.trailing)
                .foregroundColor(.primary)
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundColor(.primary)
            Spacer()
            Text(value.isEmpty ? "未设置" : value)
                .multilineTextAlignment(.trailing)
                .foregroundColor(.primary)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 电商标快接口

struct AmpApiSettingsView: View {

    @Binding var draft: SenderProfile
    var onCommit: () -> Void

    @State private var isEditing = false
    @State private var showRestoreAsk = false

    var body: some View {
        List {
            Section {
                if isEditing {
                    editRow("网点客户号", "请输入网点客户号", text: $draft.ampSenderNo, keyboard: .numberPad)
                    editRow("接口地址", "请输入接口地址", text: $draft.ampEndpoint)
                    editRow("授权码", "请输入授权码", text: $draft.ampAuthorization)
                    editRow("SM4 密钥", "请输入 SM4 密钥", text: $draft.ampKeyBase64)
                } else {
                    infoRow("网点客户号", draft.ampSenderNo)
                    infoRow("接口地址", draft.ampEndpoint)
                    infoRow("授权码", draft.ampAuthorization)
                    infoRow("SM4 密钥", draft.ampKeyBase64)
                }
                if isEditing {
                    restoreRow
                }
            } header: {
                Text("电商标快接口").foregroundColor(.primary)
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            Section {
                Button(isEditing ? "完成" : "编辑接口信息") {
                    if isEditing { onCommit() }
                    isEditing.toggle()
                }
                .foregroundColor(.blue)
            } footer: {
                Text("点「编辑接口信息」才开始改，改完点「完成」保存。")
                    .foregroundColor(.secondary)
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))
        }
        .navigationTitle("电商标快接口")
        .navigationBarTitleDisplayMode(.inline)
        .alert(isPresented: $showRestoreAsk) {
            Alert(title: Text("还原默认参数"),
                  message: Text("电商标快的网点客户号、接口地址、授权码、SM4 密钥都会恢复成内置默认值。"),
                  primaryButton: .destructive(Text("还原")) {
                      draft.ampSenderNo = SenderProfile.defaultAmpSenderNo
                      draft.ampEndpoint = SenderProfile.defaultAmpEndpoint
                      draft.ampAuthorization = SenderProfile.defaultAmpAuthorization
                      draft.ampKeyBase64 = SenderProfile.defaultAmpKeyBase64
                      onCommit()
                  },
                  secondaryButton: .cancel(Text("取消")))
        }
        .onDisappear { onCommit() }
    }

    private var restoreRow: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Text("还原默认参数")
                .font(.subheadline)
                .foregroundColor(.red)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.red, lineWidth: 1)
                )
                .contentShape(Rectangle())
                .onTapGesture { showRestoreAsk = true }
        }
    }

    private func editRow(_ title: String, _ placeholder: String, text: Binding<String>,
                         keyboard: UIKeyboardType = .default) -> some View {
        HStack {
            Text(title).foregroundColor(.primary)
            TextField(placeholder, text: text)
                .keyboardType(keyboard)
                .multilineTextAlignment(.trailing)
                .foregroundColor(.primary)
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundColor(.primary)
            Spacer()
            Text(value.isEmpty ? "未设置" : value)
                .multilineTextAlignment(.trailing)
                .foregroundColor(.primary)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 快递包裹/标准快递接口

struct PostalApiSettingsView: View {

    @Binding var draft: SenderProfile
    var onCommit: () -> Void

    @State private var isEditing = false
    @State private var showRestoreAsk = false

    var body: some View {
        List {
            Section {
                if isEditing {
                    editRow("网点客户号", "请输入网点客户号", text: $draft.senderNo, keyboard: .numberPad)
                    editRow("密钥", "请输入密钥", text: $draft.key)
                    editRow("接口地址", "请输入接口地址", text: $draft.endpoint)
                } else {
                    infoRow("网点客户号", draft.senderNo)
                    infoRow("密钥", draft.key)
                    infoRow("接口地址", draft.endpoint)
                }
                if isEditing {
                    restoreRow
                }
            } header: {
                Text("快递包裹/标准快递接口").foregroundColor(.primary)
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            Section {
                Button(isEditing ? "完成" : "编辑接口信息") {
                    if isEditing { onCommit() }
                    isEditing.toggle()
                }
                .foregroundColor(.blue)
            } footer: {
                Text("点「编辑接口信息」才开始改，改完点「完成」保存。")
                    .foregroundColor(.secondary)
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))
        }
        .navigationTitle("快递包裹/标准快递接口")
        .navigationBarTitleDisplayMode(.inline)
        .alert(isPresented: $showRestoreAsk) {
            Alert(title: Text("还原默认参数"),
                  message: Text("网点客户号、密钥、接口地址都会恢复成内置默认值。"),
                  primaryButton: .destructive(Text("还原")) {
                      draft.senderNo = SenderProfile.defaultSenderNo
                      draft.key = SenderProfile.defaultKey
                      draft.endpoint = SenderProfile.defaultEndpoint
                      onCommit()
                  },
                  secondaryButton: .cancel(Text("取消")))
        }
        .onDisappear { onCommit() }
    }

    private var restoreRow: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Text("还原默认参数")
                .font(.subheadline)
                .foregroundColor(.red)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.red, lineWidth: 1)
                )
                .contentShape(Rectangle())
                .onTapGesture { showRestoreAsk = true }
        }
    }

    private func editRow(_ title: String, _ placeholder: String, text: Binding<String>,
                         keyboard: UIKeyboardType = .default) -> some View {
        HStack {
            Text(title).foregroundColor(.primary)
            TextField(placeholder, text: text)
                .keyboardType(keyboard)
                .multilineTextAlignment(.trailing)
                .foregroundColor(.primary)
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundColor(.primary)
            Spacer()
            Text(value.isEmpty ? "未设置" : value)
                .multilineTextAlignment(.trailing)
                .foregroundColor(.primary)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 打印助手（电脑端）

/// 上面一句「当前电脑地址是 xxx」跟着输入框实时变，下面直接改地址，最下面导出打印助手程序。
struct PrinterHostSettingsView: View {

    @AppStorage("waybill.printerHost") private var host = "192.168.4.101:8787"
    @State private var showMissing = false

    var body: some View {
        List {
            Section {
                HStack(alignment: .top) {
                    Text("当前电脑地址是")
                        .foregroundColor(.primary)
                    Spacer(minLength: 12)
                    Text(host.isEmpty ? "未设置" : host)
                        .multilineTextAlignment(.trailing)
                        .foregroundColor(.blue)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("当前电脑地址").foregroundColor(.primary)
            } footer: {
                Text("这里跟着下面输入框实时变，改一个字它就跟着变。")
                    .foregroundColor(.secondary)
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            Section {
                HStack {
                    Text("IP 端口").foregroundColor(.primary)
                    TextField("192.168.4.101:8787", text: $host)
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .foregroundColor(.primary)
                }
            } footer: {
                Text("格式：IP:端口，例如 192.168.4.101:8787。电脑上打印助手程序窗口里显示的就是这个。")
                    .foregroundColor(.secondary)
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))

            Section {
                Button {
                    exportPrintHelper()
                } label: {
                    HStack {
                        Text("导出 Windows 打印助手")
                            .foregroundColor(.blue)
                        Spacer()
                    }
                }
            } footer: {
                Text("发到 Windows 电脑上双击运行，窗口里会直接显示这台电脑的地址。Win10/11 自带运行环境，不用另装。")
                    .foregroundColor(.secondary)
            }
            .listRowBackground(Color(UIColor.tertiarySystemBackground))
        }
        .navigationTitle("打印助手")
        .navigationBarTitleDisplayMode(.inline)
        .alert(isPresented: $showMissing) {
            Alert(title: Text("没找到打印助手程序"),
                  message: Text("App 包里缺少 PrintHelper.exe，请重新安装，或直接从电脑的 C:\\WorkHelperPrint 拷一个。"),
                  dismissButton: .default(Text("知道了")))
        }
    }

    /// 把打包进 App 的 Windows 打印助手导出来分享
    private func exportPrintHelper() {
        guard let src = Bundle.main.url(forResource: "PrintHelper", withExtension: "exe") else {
            showMissing = true
            return
        }
        let dst = FileManager.default.temporaryDirectory.appendingPathComponent("打印助手.exe")
        do {
            if FileManager.default.fileExists(atPath: dst.path) {
                try FileManager.default.removeItem(at: dst)
            }
            try FileManager.default.copyItem(at: src, to: dst)
            presentSystemShare([dst])
        } catch {
            showMissing = true
        }
    }
}
