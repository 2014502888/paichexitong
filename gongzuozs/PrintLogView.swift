import SwiftUI

// MARK: - 打印记录列表

/// 打印助手页工具栏「记录」进来的页面：
/// 每轮打印一行，显示时间、共几张、成功/失败多少；点进去看每张的单号、省份、地址
struct PrintLogView: View {
    @ObservedObject private var log = PrintLogStore.shared
    @Environment(\.presentationMode) private var presentationMode
    @State private var showClearAsk = false

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    var body: some View {
        List {
            if log.entries.isEmpty {
                Text("还没有打印记录")
                    .font(.subheadline)
                    .foregroundColor(.primary)
            }
            ForEach(log.entries) { entry in
                NavigationLink(destination: PrintLogDetailView(entry: entry)) {
                    row(entry)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("打印记录")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .interactiveEdgeSwipeBack { presentationMode.wrappedValue.dismiss() }
        .onAppear { FullScreenBack.install() }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    presentationMode.wrappedValue.dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.body)
                        .foregroundColor(.blue)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("清空") { showClearAsk = true }
                    .disabled(log.entries.isEmpty)
            }
        }
        .alert(isPresented: $showClearAsk) {
            Alert(title: Text("清空打印记录"),
                  message: Text("所有打印流水都会删掉，删了找不回来。"),
                  primaryButton: .destructive(Text("清空")) { log.clear() },
                  secondaryButton: .cancel(Text("取消")))
        }
    }

    private func row(_ entry: PrintLogEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(Self.dayFormatter.string(from: entry.startedAt))
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundColor(.primary)
                Spacer()
                Text(entry.finishedAt == nil ? "进行中" : "共 \(entry.total) 张")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            HStack(spacing: 12) {
                Label("成功 \(entry.success)", systemImage: "checkmark.circle.fill")
                    .foregroundColor(entry.success > 0 ? .green : .secondary)
                Label("失败 \(entry.failed)", systemImage: "xmark.circle.fill")
                    .foregroundColor(entry.failed > 0 ? .red : .secondary)
                if entry.unhandled > 0 {
                    Text("未完成 \(entry.unhandled)")
                        .foregroundColor(.orange)
                }
                Spacer(minLength: 0)
            }
            .font(.caption)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 单轮明细

struct PrintLogDetailView: View {
    let entry: PrintLogEntry
    @Environment(\.presentationMode) private var presentationMode

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        List {
            Section {
                infoRow("开始时间", Self.timeFormatter.string(from: entry.startedAt))
                infoRow("结束时间", entry.finishedAt.map { Self.timeFormatter.string(from: $0) } ?? "未结束")
                infoRow("推送单数", "\(entry.total) 张")
                infoRow("成功", "\(entry.success) 张", color: entry.success > 0 ? .green : .secondary)
                infoRow("失败", "\(entry.failed) 张", color: entry.failed > 0 ? .red : .secondary)
                if entry.unhandled > 0 {
                    infoRow("未完成", "\(entry.unhandled) 张", color: .orange)
                }
                infoRow("打印助手", entry.host)
            }

            Section {
                if entry.items.isEmpty {
                    Text("这一轮没有记录到明细")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                ForEach(entry.items) { item in
                    itemRow(item)
                }
            } header: {
                Text("明细（\(entry.items.count) 条）")
                    .foregroundColor(.primary)
                    .textCase(nil)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("打印记录")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .interactiveEdgeSwipeBack { presentationMode.wrappedValue.dismiss() }
        .onAppear { FullScreenBack.install() }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    presentationMode.wrappedValue.dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.body)
                        .foregroundColor(.blue)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
            }
        }
    }

    private func infoRow(_ title: String, _ value: String, color: Color = .primary) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundColor(.primary)
            Spacer()
            Text(value)
                .foregroundColor(color)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    private func itemRow(_ item: PrintLogItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: item.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundColor(item.ok ? .green : .red)
                Text(item.waybillNo.isEmpty ? "(无单号)" : item.waybillNo)
                    .font(.subheadline)
                    .foregroundColor(.primary)
                if !item.name.isEmpty {
                    Text(item.name)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
            }
            if !item.prov.isEmpty || !item.address.isEmpty {
                Text(addressLine(item))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            if !item.ok && !item.reason.isEmpty {
                Text(item.reason)
                    .font(.caption2)
                    .foregroundColor(.red)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    /// fullAddress 本身已含省市县；万一没带，就把单独存的省份补在前面
    private func addressLine(_ item: PrintLogItem) -> String {
        if item.prov.isEmpty { return item.address }
        if item.address.hasPrefix(item.prov) { return item.address }
        return item.prov + item.address
    }
}
