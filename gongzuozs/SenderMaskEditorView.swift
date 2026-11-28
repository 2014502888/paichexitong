import SwiftUI

/// 寄件人信息加密规则编辑页：设哪一项、从第几位、到第几位打星号
/// 只改规则不动寄存件人信息本身，预览直接用当前存着的内容实时套
struct SenderMaskEditorView: View {
    var sender: SenderProfile
    var onDone: () -> Void

    @Environment(\.presentationMode) private var presentationMode
    @State private var draft = SenderMaskRule.load()

    var body: some View {
        NavigationView {
            Form {
                rangeSection(title: "姓名", sample: sender.name, range: $draft.name)
                rangeSection(title: "手机号", sample: sender.mobile, range: $draft.mobile)
                rangeSection(title: "寄件人地址", sample: sender.fullAddress, range: $draft.address)
                Section {
                    Text("位置从第 1 位算起，中文一个字算一位。超出实际长度的部分自动截到末尾；起始位比结束位大时这一项不加密。三项各自独立，可以只遮手机、只遮姓名，或者一项都不遮。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("寄件人信息加密")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { presentationMode.wrappedValue.dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        draft.save()
                        onDone()
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func rangeSection(title: String, sample: String, range: Binding<MaskRange>) -> some View {
        Section {
            Toggle("加密\(title)", isOn: range.enabled)
            if range.enabled.wrappedValue {
                HStack {
                    Text("从第")
                    TextField("1", value: range.from, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .frame(width: 46)
                    Text("位到第")
                    TextField("99", value: range.to, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .frame(width: 46)
                    Text("位")
                    Spacer(minLength: 0)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    Text("原文")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 8)
                    Text(sample.isEmpty ? "（未填写）" : sample)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                HStack(alignment: .top) {
                    Text("面单")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 8)
                    Text(range.wrappedValue.enabled ? range.wrappedValue.apply(sample) : sample)
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(.primary)
                        .multilineTextAlignment(.trailing)
                }
            }
        } header: {
            Text(title).foregroundColor(.primary)
        }
    }
}

/// 内联版加密规则：不再弹窗，直接铺在寄件人信息编辑页里，改一次存一次。
/// 生效与否只看上面那个「寄件人信息加密」总开关，这里只负责规则本身。
struct SenderMaskInlineEditor: View {

    var sender: SenderProfile

    @State private var rule = SenderMaskRule.load()

    var body: some View {
        Group {
            block(title: "姓名", sample: sender.name, range: $rule.name)
            block(title: "手机号", sample: sender.mobile, range: $rule.mobile)
            block(title: "寄件人地址", sample: sender.fullAddress, range: $rule.address)
            Section {
                Text("位置从第 1 位算起，中文一个字算一位。超出实际长度的部分自动截到末尾；起始位比结束位大时这一项不加密。三项各自独立，可以只遮手机、只遮姓名，或者一项都不遮。改完立即保存。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .onChange(of: rule) { value in
            value.save()
        }
    }

    private func block(title: String, sample: String, range: Binding<MaskRange>) -> some View {
        Section {
            Toggle("加密\(title)", isOn: range.enabled)
            if range.enabled.wrappedValue {
                HStack {
                    Text("从第")
                    TextField("1", value: range.from, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .frame(width: 46)
                    Text("位到第")
                    TextField("99", value: range.to, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .frame(width: 46)
                    Text("位")
                    Spacer(minLength: 0)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    Text("原文")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 8)
                    Text(sample.isEmpty ? "（未填写）" : sample)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.trailing)
                }
                HStack(alignment: .top) {
                    Text("面单")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer(minLength: 8)
                    Text(range.wrappedValue.enabled ? range.wrappedValue.apply(sample) : sample)
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(.primary)
                        .multilineTextAlignment(.trailing)
                }
            }
        } header: {
            Text(title).foregroundColor(.primary)
        }
        .listRowBackground(Color(UIColor.tertiarySystemBackground))
    }
}
