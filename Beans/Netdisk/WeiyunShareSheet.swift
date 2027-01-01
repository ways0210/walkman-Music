import SwiftUI

/// 微云：贴过的分享会一直留在这儿，点一下就进去，不用每次重新粘
struct WeiyunShareSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = WeiyunShareStore.shared

    @State private var showAdd = false

    var body: some View {
        NavigationStack {
            Group {
                if store.shares.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "link.badge.plus")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("还没有添加过分享")
                            .font(BeansFont.appFont(15, .semibold))
                        Text("点右上角「＋」，把微云分享链接贴一次，\n以后就在这儿直接打开，不用再粘。")
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(store.shares) { share in
                            NavigationLink {
                                WeiyunBrowserView(share: share)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "cloud.fill")
                                        .font(.system(size: 16))
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 34, height: 34)
                                        .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(share.title)
                                            .font(BeansFont.appFont(15, .semibold))
                                            .lineLimit(2)
                                        Text(subtitle(share))
                                            .font(BeansFont.appFont(11))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .onDelete { indexSet in
                            for index in indexSet {
                                store.remove(store.shares[index].key)
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("微云分享")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                        .font(BeansFont.appFont(14))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        BeansHaptics.tap()
                        showAdd = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .semibold))
                    }
                }
            }
            .sheet(isPresented: $showAdd) {
                WeiyunAddSheet()
            }
        }
    }

    private func subtitle(_ share: WeiyunShare) -> String {
        var parts: [String] = []
        if share.fileCount > 0 { parts.append("\(share.fileCount) 个文件") }
        if let opened = share.lastOpened {
            let formatter = DateFormatter()
            formatter.dateFormat = "M月d日 HH:mm"
            parts.append("上次打开 " + formatter.string(from: opened))
        }
        return parts.isEmpty ? share.key : parts.joined(separator: " · ")
    }
}

/// 添加一条分享：贴链接 → 读一遍确认里面有东西 → 存下来
struct WeiyunAddSheet: View {
    /// 加完之后把这条分享的 key 回传出去：外面只扫这一条，不再把旧的全都重扫一遍
    var onAdded: ((String) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = WeiyunShareStore.shared

    @State private var link = ""
    @State private var loading = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                TextField("粘贴微云分享链接", text: $link)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(BeansFont.appFont(14))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if let errorText {
                    Text(errorText)
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(.red)
                }

                Text("只存链接，不动你在微云里的文件。分享失效了会把这条标出来。")
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(.secondary)

                Button {
                    add()
                } label: {
                    HStack {
                        if loading { ProgressView().tint(.white) }
                        Text(loading ? "正在读分享…" : "添加")
                            .font(BeansFont.appFont(15, .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .foregroundStyle(.white)
                }
                .disabled(loading || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()
            }
            .padding(18)
            .navigationTitle("添加分享")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                        .font(BeansFont.appFont(14))
                }
            }
        }
    }

    private func add() {
        guard !loading else { return }
        loading = true
        errorText = nil
        let text = link
        Task {
            do {
                guard let key = WeiyunClient.shareKey(from: text) else {
                    errorText = "这不像微云的分享链接，应该长这样：share.weiyun.com/xxxxxx"
                    loading = false
                    return
                }
                let root = try await WeiyunClient.shared.loadRoot(shareKey: key)
                if root.isEmpty {
                    errorText = "这个分享里读不到东西，可能被取消了"
                    loading = false
                    return
                }
                let title: String
                if let only = root.dirs.first, root.dirs.count == 1, root.files.isEmpty {
                    title = only.name
                } else if let only = root.files.first, root.files.count == 1, root.dirs.isEmpty {
                    title = (only.name as NSString).deletingPathExtension
                } else {
                    let count = root.files.count + root.dirs.count
                    title = "微云分享 · \(count) 项"
                }
                _ = store.add(link: text, title: title, fileCount: root.files.count)
                loading = false
                onAdded?(key)
                dismiss()
            } catch {
                errorText = error.localizedDescription
                loading = false
            }
        }
    }
}