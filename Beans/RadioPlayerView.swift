import SwiftUI

/// 电台播放界面。
///
/// 直播没有进度条、不能倒退（服务器只保留最近几十秒），
/// 所以这里用「正在直播」标识代替进度条，左右两边是切台而不是切歌。
struct RadioPlayerView: View {
    @EnvironmentObject private var radio: RadioManager
    @Environment(\.dismiss) private var dismiss
    @State private var showPlaylist = false
    @State private var showSleepPicker = false
    @State private var sleepHour = 0
    @State private var sleepMinute = 30

    private var station: RadioStation? { radio.currentStation }
    private var program: RadioProgram? { radio.currentProgram }

    private var titleText: String {
        if let station { return station.name }
        if let program { return program.title }
        return "电台"
    }

    private var subtitleText: String {
        if let station {
            var parts: [String] = []
            if !station.frequency.isEmpty { parts.append(station.frequency) }
            if !station.city.isEmpty { parts.append(station.city) } else if !station.province.isEmpty { parts.append(station.province) }
            return parts.joined(separator: " · ")
        }
        if let program { return program.stationName }
        return ""
    }

    private var artworkURL: String {
        station?.cover ?? program?.cover ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            Spacer(minLength: 8)

            StationCover(urlString: artworkURL, size: 268)
                .shadow(color: .black.opacity(0.18), radius: 26, y: 14)
                .padding(.horizontal, 32)

            Spacer(minLength: 20)

            NavigationLink(value: RadioRoute.detail) {
                titleBlock
            }
            .buttonStyle(.plain)

            Spacer(minLength: 24)

            transportControls

            Spacer(minLength: 16)

            historyStrip

            Spacer(minLength: 20)

            if let message = radio.errorMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .sheet(isPresented: $showPlaylist) {
            playlistSheet
        }
        .sheet(isPresented: $showSleepPicker) {
            sleepPickerSheet
        }
        .onAppear {
            // 错误提示只出现一次
            if radio.errorMessage != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                    radio.errorMessage = nil
                }
            }
        }
    }

    // MARK: - 头部

    private var header: some View {
        ZStack {
            Text(program == nil ? "正在播放电台" : "节目回听")
                .font(.footnote)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                sleepButton
                Spacer()
                Button {
                    showPlaylist = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color(.secondarySystemBackground)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放列表")
                favoriteButton
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    /// 定时关闭按钮：设了会显示剩余时间
    private var sleepButton: some View {
        Button {
            showSleepPicker = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: radio.hasSleepTimer ? "timer" : "timer")
                    .font(.system(size: 14, weight: .semibold))
                if radio.hasSleepTimer {
                    Text(radio.sleepRemainingText)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                }
            }
            .foregroundStyle(radio.hasSleepTimer ? Color.accentColor : Color.secondary)
            .padding(.horizontal, radio.hasSleepTimer ? 10 : 0)
            .frame(height: 36)
            .frame(minWidth: 36)
            .background(Capsule().fill(Color(.secondarySystemBackground)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("定时关闭")
    }

    private var sleepPickerSheet: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 0) {
                    Picker("小时", selection: $sleepHour) {
                        ForEach(0..<24, id: \.self) { hour in
                            Text("\(hour) 小时").tag(hour)
                        }
                    }
                    .pickerStyle(.wheel)
                    .frame(maxWidth: .infinity)

                    Picker("分钟", selection: $sleepMinute) {
                        ForEach(0..<60, id: \.self) { minute in
                            Text("\(minute) 分").tag(minute)
                        }
                    }
                    .pickerStyle(.wheel)
                    .frame(maxWidth: .infinity)
                }

                Button {
                    let total = sleepHour * 60 + sleepMinute
                    radio.startSleepTimer(minutes: max(total, 1))
                    showSleepPicker = false
                } label: {
                    Text("开始计时")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)

                if radio.hasSleepTimer {
                    Button("关掉定时（当前还剩 \(radio.sleepRemainingText)）") {
                        radio.cancelSleepTimer()
                        showSleepPicker = false
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .navigationTitle("定时关闭")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") { showSleepPicker = false }
                }
            }
        }
        .presentationDetents([.height(330)])
    }

    @ViewBuilder
    private var favoriteButton: some View {
        if let station {
            let liked = radio.isFavorite(station)
            Button {
                radio.toggleFavorite(station)
            } label: {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(liked ? Color.red : Color.secondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color(.secondarySystemBackground)))
            }
            .buttonStyle(.plain)
        } else if let program {
            let liked = radio.isFavorite(program)
            Button {
                radio.toggleFavorite(program)
            } label: {
                Image(systemName: liked ? "heart.fill" : "heart")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(liked ? Color.red : Color.secondary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color(.secondarySystemBackground)))
            }
            .buttonStyle(.plain)
        } else {
            Color.clear.frame(width: 36, height: 36)
        }
    }

    // MARK: - 标题

    private var titleBlock: some View {
        VStack(spacing: 8) {
            Text(titleText)
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 28)

            Text(subtitleText)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 5) {
                if program == nil {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 6, height: 6)
                    Text("LIVE")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.red)
                } else {
                    Text("回听")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color(.secondarySystemBackground)))
            .padding(.top, 2)
        }
    }

    // MARK: - 控制

    private var transportControls: some View {
        HStack(spacing: 34) {
            Button {
                radio.previousStation()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(radio.canStep ? Color.primary : Color.secondary.opacity(0.35))
            }
            .buttonStyle(.plain)
            .disabled(!radio.canStep)

            Button {
                radio.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 78, height: 78)
                    if radio.isLoading {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: radio.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .buttonStyle(.plain)

            Button {
                radio.nextStation()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(radio.canStep ? Color.primary : Color.secondary.opacity(0.35))
            }
            .buttonStyle(.plain)
            .disabled(!radio.canStep)
        }
        .padding(.horizontal, 24)
    }

    // MARK: - 最近播放

    @ViewBuilder
    private var historyStrip: some View {
        if !radio.history.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("最近播放")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("清空") {
                        radio.clearHistory()
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 28)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(radio.history) { item in
                            Button {
                                radio.play(item)
                            } label: {
                                VStack(spacing: 5) {
                                    StationCover(urlString: item.cover, size: 52)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(
                                                    radio.currentStation?.resId == item.resId
                                                        ? Color.accentColor : Color.clear,
                                                    lineWidth: 2
                                                )
                                        )
                                    Text(item.name)
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .frame(width: 56)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 28)
                }
            }
        }
    }

    // MARK: - 播放列表

    private var playlistSheet: some View {
        NavigationStack {
            List {
                if !radio.history.isEmpty {
                    Section("最近播放") {
                        ForEach(radio.history) { item in
                            stationRow(item)
                        }
                    }
                }
                Section("当前列表") {
                    if radio.context.isEmpty {
                        Text("从列表里点一个台，这里就会显示同组的其他台")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(radio.context) { item in
                            stationRow(item)
                        }
                    }
                }
            }
            .navigationTitle("播放列表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showPlaylist = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func stationRow(_ item: RadioStation) -> some View {
        Button {
            radio.play(item)
            showPlaylist = false
        } label: {
            HStack(spacing: 12) {
                StationCover(urlString: item.cover, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.body)
                        .lineLimit(1)
                    Text(item.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if radio.currentStation?.resId == item.resId {
                    Image(systemName: radio.isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .buttonStyle(.plain)
    }
}
