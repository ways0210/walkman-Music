import SwiftUI
import Combine

/// 播放队列的轻量快照：
/// 直接观察 PlayerManager 会让整个队列每隔 0.1 秒跟着播放进度重绘一次，
/// 列表一长就卡；这里只跟着「队列 / 当前曲目 / 是否在播」变化，播放进度不参与。
final class QueueSnapshotModel: ObservableObject {
    @Published var songs: [Song] = []
    @Published var currentIndex = 0
    @Published var isPlaying = false

    private var bag = Set<AnyCancellable>()
    private weak var player: PlayerManager?

    func attach(_ player: PlayerManager) {
        guard bag.isEmpty else { return }
        self.player = player
        player.$queue
            .sink { [weak self] in self?.songs = $0 }
            .store(in: &bag)
        player.$currentIndex
            .sink { [weak self] in self?.currentIndex = $0 }
            .store(in: &bag)
        player.$isPlaying
            .sink { [weak self] in self?.isPlaying = $0 }
            .store(in: &bag)
    }

    func play(index: Int) {
        guard let player, player.queue.indices.contains(index) else { return }
        player.playQueueIndex(index)
    }

    func remove(index: Int) {
        guard let player, player.queue.indices.contains(index) else { return }
        player.removeFromQueue(at: index)
    }

    func clear() {
        player?.clearQueue()
    }
}

/// 经典播放器使用的原始播放队列列表。
struct QueueView: View {
    let player: PlayerManager
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var theme: ThemeStore
    @StateObject private var model = QueueSnapshotModel()
    @AppStorage("beans.queueOverlayPresented") private var queueOverlayPresented = false

    var body: some View {
        let _ = theme.accent
        BeansNavigationStack {
            Group {
                if model.songs.isEmpty {
                    EmptyStateView(icon: "music.note.list", text: "播放队列为空")
                } else {
                    let songs = model.songs
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            Text("接下来 (\(songs.count) 首)")
                                .font(BeansFont.appFont(13, .semibold))
                                .foregroundStyle(Color.beansComment)
                                .padding(.horizontal, 16)
                                .padding(.top, 10)
                                .padding(.bottom, 4)

                            // 使用位置索引而不是歌曲 identityKey。播放队列允许同一首歌
                            // 重复出现，低系统的 SwiftUI List 在重复 ID 下容易直接崩溃。
                            ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
                                row(song, index: index)
                                    .padding(.horizontal, 8)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button(role: .destructive) {
                                            model.remove(index: index)
                                        } label: {
                                            Label("移除", systemImage: "trash")
                                        }
                                    }
                            }
                        }
                        .padding(.bottom, 20)
                    }
                    .beansScrollContentBackgroundHidden()
                    .background(LinearGradient.beansBackdrop)
                }
            }
            .navigationTitle("播放队列")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        BeansHaptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(role: .destructive) {
                            model.clear()
                        } label: {
                            Label("清空队列", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .onAppear {
            queueOverlayPresented = true
            model.attach(player)
        }
        .onDisappear { queueOverlayPresented = false }
    }

    private func row(_ song: Song, index: Int) -> some View {
        let isCurrent = index == model.currentIndex
        return Button {
            model.play(index: index)
        } label: {
            HStack(spacing: 12) {
                CoverImage(url: song.coverURL, song: song, size: 42, cornerRadius: 9)
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.name)
                        .font(BeansFont.appFont(15, isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? Color.beansAmber : Color.beansLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(song.artists)
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                if isCurrent {
                    if isCurrent, model.isPlaying {
                        NowPlayingIndicator()
                    } else {
                        Image(systemName: "pause.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.beansAmber)
                    }
                } else {
                    Text(song.formattedDuration)
                        .font(BeansFont.appFont(12, .regular, .monospaced))
                        .foregroundStyle(Color.beansComment)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive) {
                model.remove(index: index)
            } label: {
                Label("移除", systemImage: "trash")
            }
        }
    }
}

/// 只允许从右侧手柄开始排序，避免整行点击和多个歌曲同时响应拖动。
struct QueueReorderHandle: View {
    let position: Int
    let maxPosition: Int
    let rowStep: CGFloat
    let onMove: (Int, Int) -> Void
    let onCommit: () -> Void

    @State private var originPosition: Int?
    @State private var lastPosition: Int?
    @State private var isDragging = false

    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Color.beansComment.opacity(0.78))
            .frame(width: 38, height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel("长按并拖动调整顺序")
            .gesture(queueDragGesture)
    }

    private var queueDragGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.34)
            .sequenced(before: DragGesture(minimumDistance: 4))
            .onChanged { value in
                switch value {
                case .first(true):
                    guard originPosition == nil else { return }
                    originPosition = position
                    lastPosition = position
                    isDragging = true
                    BeansHaptics.medium()
                case .second(true, let drag?):
                    guard let origin = originPosition, let last = lastPosition else { return }
                    let rawOffset = drag.translation.height / rowStep
                    let slotOffset = CGFloat(last - origin)
                    let hysteresis: CGFloat = 0.60
                    let next: Int
                    if rawOffset > slotOffset + hysteresis {
                        next = min(last + 1, maxPosition)
                    } else if rawOffset < slotOffset - hysteresis {
                        next = max(last - 1, 0)
                    } else {
                        return
                    }
                    guard next != last else { return }

                    // Move one slot per update with hysteresis. The dead zone
                    // prevents two adjacent rows from bouncing at the boundary.
                    // 恢复最初的即时换位，避免长按排序时动画堆积、掉帧和相邻项抖动。
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        onMove(last, next)
                    }
                    lastPosition = next
                    BeansHaptics.tap()
                default:
                    break
                }
            }
            .onEnded { _ in
                guard isDragging else { return }
                onCommit()
                originPosition = nil
                lastPosition = nil
                isDragging = false
            }
    }
}
