import AVFoundation
import Network
import SwiftUI

/// Settings > Downloads (Android `dlQuality`, `dlAudioOnly`, `dlWifiOnly`).
enum DownloadPrefs {
    static let quality = "dlQuality"
    static let audioOnly = "dlAudioOnly"
    static let wifiOnly = "dlWifiOnly"
    static let defaultQuality = 720
    /// Android's `DL_QUALITIES`
    static let qualities: [(Int, String)] = [(2160, "2160p (4K)"), (1440, "1440p"), (1080, "1080p"), (720, "720p"), (480, "480p"), (360, "360p")]

    static var preferredQuality: Int { UserDefaults.standard.object(forKey: quality) as? Int ?? defaultQuality }
    static var preferAudio: Bool { UserDefaults.standard.bool(forKey: audioOnly) }
    static var onlyOnWifi: Bool { UserDefaults.standard.bool(forKey: wifiOnly) }
}

/// A download in the index (Android `DownloadEntity`).
struct DownloadItem: Codable, Identifiable, Equatable {
    enum Status: String, Codable { case queued, running, merging, done, failed }

    let id: String
    let videoId: String
    var title: String
    var channel: String
    /// the remote thumbnail; `thumbFile` is the copy kept next to the download
    var thumbnail: String
    var thumbFile: String?
    var seconds: Int
    let audioOnly: Bool
    /// the wanted height, then the one downloaded
    var height: Int
    /// "720p60", "Audio"
    var quality: String
    /// bytes: the file once done, before that the expected total
    var size: Int64
    /// the file in the Downloads folder, once done
    var file: String?
    let date: Date
    var status: Status
    var error: String?

    /// bytes so far (not kept)
    var received: Int64 = 0
    /// the core's job while it downloads (not kept: jobs end with the app)
    var job: UInt64? = nil

    enum CodingKeys: String, CodingKey {
        case id, videoId, title, channel, thumbnail, thumbFile, seconds, audioOnly, height, quality, size, file, date, status, error
    }

    var progress: Double { size > 0 ? min(1, Double(received) / Double(size)) : 0 }
    var finished: Bool { status == .done || status == .failed }
}

/// The downloads (Android `DownloadRepository` + `DownloadWorker`): the core saves a
/// video's video and audio streams, this joins them into one MP4 (an M4A for audio
/// only) with AVFoundation, without re-encoding, and keeps the list in
/// Application Support/Downloads/index.json. "Download on Wi-Fi only" holds them back
/// (and stops running ones) while the network is metered.
@MainActor
final class DownloadStore: ObservableObject {
    static let shared = DownloadStore()

    /// newest first
    @Published private(set) var items: [DownloadItem] = []
    @Published private(set) var connected = true
    /// not cellular or a personal hotspot
    @Published private(set) var unmetered = true

    let folder: URL
    /// where the core writes the streams before they are joined
    private let parts: URL
    private let monitor = NWPathMonitor()
    private var polling: Task<Void, Never>?
    /// stopped jobs, forgotten in the core once their thread has ended
    private var stopping = Set<UInt64>()
    private var background = UIBackgroundTaskIdentifier.invalid

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = support.appendingPathComponent("Downloads", isDirectory: true)
        parts = folder.appendingPathComponent("Parts", isDirectory: true)
        // nothing runs yet, so what is left in Parts is from a download the app was quit in
        try? FileManager.default.removeItem(at: parts)
        try? FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        // videos are big and can be downloaded again: not in iCloud backups
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var f = folder
        try? f.setResourceValues(values)
        load()
        monitor.pathUpdateHandler = { [weak self] path in
            let connected = path.status == .satisfied
            let unmetered = connected && !path.isExpensive
            Task { @MainActor in self?.networkChanged(connected: connected, unmetered: unmetered) }
        }
        monitor.start(queue: DispatchQueue(label: "downloads.network"))
    }

    // ---- the index ----

    private var index: URL { folder.appendingPathComponent("index.json") }

    private func load() {
        guard let data = try? Data(contentsOf: index),
              var list = try? JSONDecoder().decode([DownloadItem].self, from: data) else { return }
        // jobs end with the app: what was under way stopped
        for i in list.indices where !list[i].finished {
            list[i].status = .failed
            list[i].error = "Download stopped. Tap to retry."
        }
        items = list
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: index, options: .atomic)
    }

    /// The downloaded file, once it is done.
    func fileURL(_ item: DownloadItem) -> URL? {
        guard item.status == .done, let file = item.file else { return nil }
        let url = folder.appendingPathComponent(file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func thumbURL(_ item: DownloadItem) -> URL? {
        item.thumbFile.map { folder.appendingPathComponent($0) }
    }

    /// The latest download of a video, for the watch page's pill.
    func latest(for videoId: String) -> DownloadItem? {
        items.first { $0.videoId == videoId }
    }

    // ---- starting and stopping ----

    /// Adds a download; it starts at once unless it has to wait for a network.
    func enqueue(videoId: String, title: String, channel: String, thumbnail: String, seconds: Int, height: Int, audioOnly: Bool) {
        let item = DownloadItem(
            id: UUID().uuidString, videoId: videoId, title: title, channel: channel, thumbnail: thumbnail,
            seconds: seconds, audioOnly: audioOnly, height: height, quality: audioOnly ? "Audio" : "\(height)p",
            size: 0, date: Date(), status: .queued)
        items.insert(item, at: 0)
        save()
        saveThumbnail(item)
        startQueued()
    }

    /// Whether downloads may run now: a network, and Wi-Fi when only Wi-Fi is allowed.
    var canDownload: Bool { connected && (unmetered || !DownloadPrefs.onlyOnWifi) }

    /// What a queued download is waiting for.
    var waitingText: String {
        if !connected { return "Waiting for a network…" }
        if DownloadPrefs.onlyOnWifi && !unmetered { return "Waiting for Wi-Fi…" }
        return "Waiting to download…"
    }

    private func startQueued() {
        guard canDownload else { return }
        for i in items.indices where items[i].status == .queued {
            do {
                items[i].job = try Core.downloadStart(items[i].videoId, height: items[i].height, audioOnly: items[i].audioOnly, dir: parts)
                items[i].status = .running
                items[i].received = 0
                items[i].error = nil
            } catch {
                items[i].status = .failed
                items[i].error = error.localizedDescription
            }
        }
        save()
        poll()
    }

    private func networkChanged(connected: Bool, unmetered: Bool) {
        self.connected = connected
        self.unmetered = unmetered
        applyNetworkRule()
    }

    /// On a metered network with "Download on Wi-Fi only", running downloads go back to
    /// the queue (Android's WorkManager stops them the same way); otherwise the queue starts.
    func applyNetworkRule() {
        if connected && !canDownload {
            for i in items.indices where items[i].status == .running {
                if let job = items[i].job { stop(job) }
                items[i].job = nil
                items[i].received = 0
                items[i].status = .queued
            }
            save()
        } else {
            startQueued()
        }
    }

    func retry(_ item: DownloadItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }), items[i].status == .failed else { return }
        items[i].status = .queued
        items[i].error = nil
        items[i].received = 0
        startQueued()
    }

    /// Cancels a download that runs, or deletes a finished one and its files.
    func delete(_ item: DownloadItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        if let job = items[i].job { stop(job) }
        for name in [items[i].file, items[i].thumbFile].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        items.remove(at: i)
        save()
    }

    private func stop(_ job: UInt64) {
        Core.downloadCancel(job)
        stopping.insert(job)
        poll()
    }

    // ---- progress ----

    /// Polls the core twice a second while something runs, and asks iOS for time to
    /// finish when the app goes to the background meanwhile.
    private func poll() {
        guard polling == nil else { return }
        if background == .invalid {
            background = UIApplication.shared.beginBackgroundTask(withName: "Downloads") { [weak self] in
                MainActor.assumeIsolated { self?.endBackground() }
            }
        }
        polling = Task {
            while tick() {
                try? await Task.sleep(for: .milliseconds(500))
            }
            polling = nil
            endBackground()
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    /// Reads every running job; whether there is still something to watch.
    private func tick() -> Bool {
        for i in items.indices where items[i].status == .running {
            guard let job = items[i].job, let p = try? Core.downloadProgress(job) else {
                items[i].status = .failed
                items[i].error = "Download stopped. Tap to retry."
                save()
                continue
            }
            items[i].received = p.received
            if p.total > 0 { items[i].size = p.total }
            if p.height > 0 {
                items[i].height = p.height
                items[i].quality = DownloadQuality(height: p.height, fps: p.fps, size: 0).label
            }
            switch p.state {
            case "done":
                Core.downloadCancel(job)
                items[i].job = nil
                items[i].status = .merging
                finish(items[i], p)
            case "failed", "cancelled":
                Core.downloadCancel(job)
                items[i].job = nil
                items[i].status = .failed
                items[i].error = p.error ?? "Download failed"
                save()
            default:
                break
            }
        }
        for job in stopping where (try? Core.downloadProgress(job))?.state != "running" {
            Core.downloadCancel(job)
            stopping.remove(job)
        }
        return !stopping.isEmpty || items.contains { $0.status == .running || $0.status == .merging }
    }

    /// Joins the core's files into the download's own (or keeps the audio as an M4A).
    private func finish(_ item: DownloadItem, _ p: DownloadProgress) {
        let name = "\(item.id).\(item.audioOnly ? "m4a" : "mp4")"
        let out = folder.appendingPathComponent(name)
        let video = p.video_file.map(URL.init(fileURLWithPath:))
        let audio = p.audio_file.map(URL.init(fileURLWithPath:))
        Task {
            var failure: String?
            do {
                guard let audio else { throw CoreError(message: "No audio was downloaded") }
                if let video {
                    try await Self.join(video: video, audio: audio, videoMs: p.video_ms, audioMs: p.audio_ms, to: out)
                } else {
                    try await Self.keepAudio(audio, to: out)
                }
            } catch {
                failure = "Couldn't save the file: \(error.localizedDescription)"
            }
            for part in [video, audio].compactMap({ $0 }) { try? FileManager.default.removeItem(at: part) }
            guard let i = items.firstIndex(where: { $0.id == item.id }) else {
                // deleted while it was being joined
                try? FileManager.default.removeItem(at: out)
                return
            }
            if let failure {
                items[i].status = .failed
                items[i].error = failure
            } else {
                items[i].status = .done
                items[i].file = name
                items[i].size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int64) ?? items[i].size
                items[i].received = items[i].size
            }
            save()
        }
    }

    /// The video and audio streams in one MP4: both tracks copied into a composition
    /// and written out as they are (Android: `MediaMuxer`). AVFoundation reads YouTube's
    /// DASH files as about twice their length, so each track is cut to the length YouTube
    /// gives for it (else the MP4 runs on past the end on a still picture).
    nonisolated private static func join(video: URL, audio: URL, videoMs: Int64, audioMs: Int64, to out: URL) async throws {
        let v = AVURLAsset(url: video)
        let a = AVURLAsset(url: audio)
        guard let vTrack = try await v.loadTracks(withMediaType: .video).first,
              let aTrack = try await a.loadTracks(withMediaType: .audio).first else {
            throw CoreError(message: "A stream has no track")
        }
        let comp = AVMutableComposition()
        guard let cv = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let ca = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CoreError(message: "Couldn't make the composition")
        }
        func length(_ read: CMTime, _ ms: Int64) -> CMTime { ms > 0 ? min(read, CMTime(value: ms, timescale: 1000)) : read }
        try cv.insertTimeRange(CMTimeRange(start: .zero, duration: length(try await vTrack.load(.timeRange).duration, videoMs)), of: vTrack, at: .zero)
        try ca.insertTimeRange(CMTimeRange(start: .zero, duration: length(try await aTrack.load(.timeRange).duration, audioMs)), of: aTrack, at: .zero)
        cv.preferredTransform = try await vTrack.load(.preferredTransform)
        try await export(comp, to: out, as: .mp4)
    }

    /// The audio stream (a fragmented DASH file) written out as a plain M4A; the file as
    /// it came when that fails.
    nonisolated private static func keepAudio(_ audio: URL, to out: URL) async throws {
        do {
            try await export(AVURLAsset(url: audio), to: out, as: .m4a)
        } catch {
            try? FileManager.default.removeItem(at: out)
            try FileManager.default.copyItem(at: audio, to: out)
        }
    }

    nonisolated private static func export(_ asset: AVAsset, to out: URL, as type: AVFileType) async throws {
        try? FileManager.default.removeItem(at: out)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw CoreError(message: "Can't write this file")
        }
        if #available(iOS 18, *) {
            try await session.export(to: out, as: type)
        } else {
            session.outputURL = out
            session.outputFileType = type
            await session.export()
            if session.status != .completed { throw session.error ?? CoreError(message: "Export failed") }
        }
    }

    /// Keeps the thumbnail with the download, so the list shows it offline.
    private func saveThumbnail(_ item: DownloadItem) {
        guard let url = URL(string: item.thumbnail) else { return }
        let name = "\(item.id).jpg"
        let dest = folder.appendingPathComponent(name)
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url), UIImage(data: data) != nil,
                  (try? data.write(to: dest, options: .atomic)) != nil else { return }
            guard let i = items.firstIndex(where: { $0.id == item.id }) else {
                try? FileManager.default.removeItem(at: dest)
                return
            }
            items[i].thumbFile = name
            save()
        }
    }
}

/// "3:07", "1:02:03"
func clockText(_ seconds: Int) -> String {
    let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

func byteText(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

// MARK: the watch page

/// The watch page's Download pill: opens the quality sheet, and shows how the video's
/// download goes.
struct DownloadPill: View {
    let video: Video
    @ObservedObject private var store = DownloadStore.shared
    @State private var picking = false

    var body: some View {
        let item = store.latest(for: video.id)
        Button { picking = true } label: {
            PillContent(icon: item?.status == .done ? "checkmark.circle" : "arrow.down.to.line", title: title(item)).pillBackground()
        }
        .buttonStyle(.plain)
        .disabled(video.is_live)
        .opacity(video.is_live ? 0.5 : 1)
        .accessibilityIdentifier("downloadPill")
        .sheet(isPresented: $picking) { DownloadSheet(video: video) }
    }

    private func title(_ item: DownloadItem?) -> String {
        switch item?.status {
        case .running: item!.size > 0 ? "\(Int(item!.progress * 100))%" : "Download"
        case .queued: "Waiting"
        case .merging: "Finishing"
        case .done: "Downloaded"
        default: "Download"
        }
    }
}

/// The quality picker before a download starts (Android `DownloadDialog`): the H.264
/// qualities the video has, with their sizes, or only the audio.
struct DownloadSheet: View {
    let video: Video
    @ObservedObject private var store = DownloadStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var info: DownloadInfo?
    @State private var error: String?
    @State private var height = 0
    @State private var audioOnly = DownloadPrefs.preferAudio

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Download").font(.titleLarge).foregroundStyle(Theme.text)
                .padding(.horizontal, 20).padding(.top, 24)
            Text(info?.title ?? video.title).font(.system(size: 14)).foregroundStyle(Theme.text2).lineLimit(2)
                .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 8)
            if let info {
                ScrollView { options(info) }
            } else if let error {
                VStack(spacing: 12) {
                    Text(error).font(.system(size: 14)).foregroundStyle(Theme.text2).multilineTextAlignment(.center)
                    Button("Retry") { Task { await load() } }.font(.labelLarge).foregroundStyle(Theme.link)
                }
                .frame(maxWidth: .infinity).padding(24)
                Spacer(minLength: 0)
            } else {
                ProgressView().tint(Theme.text2).frame(maxWidth: .infinity).padding(32)
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .font(.labelLarge).foregroundStyle(Theme.link).padding(.horizontal, 12).padding(.vertical, 10)
                Button("Download") { start() }
                    .font(.labelLarge).foregroundStyle(Theme.link).padding(.horizontal, 12).padding(.vertical, 10)
                    .disabled(info == nil)
                    .opacity(info == nil ? 0.5 : 1)
                    .accessibilityIdentifier("downloadStart")
            }
            .padding(.horizontal, 12).padding(.bottom, 12)
        }
        .background(Theme.bg)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task { await load() }
    }

    @ViewBuilder
    private func options(_ info: DownloadInfo) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: $audioOnly) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Audio only (M4A)").font(.system(size: 16)).foregroundStyle(Theme.text)
                    if info.audio_size > 0 { Text(byteText(info.audio_size)).font(.bodySmall).foregroundStyle(Theme.text2) }
                }
            }
            .tint(Theme.accent)
            .disabled(info.qualities.isEmpty)
            .padding(.horizontal, 20).padding(.vertical, 8)
            .accessibilityIdentifier("downloadAudioOnly")
            if !audioOnly {
                ForEach(info.qualities, id: \.height) { q in
                    Button { height = q.height } label: {
                        HStack(spacing: 16) {
                            Image(systemName: height == q.height ? "largecircle.fill.circle" : "circle")
                                .font(.system(size: 20))
                                .foregroundStyle(height == q.height ? Theme.accent : Theme.text2)
                            Text(q.label).font(.system(size: 16)).foregroundStyle(Theme.text)
                            Spacer()
                            if q.size > 0 { Text(byteText(q.size)).font(.bodySmall).foregroundStyle(Theme.text2) }
                        }
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("downloadQuality\(q.height)")
                }
            }
            Text(note(info)).font(.bodySmall).foregroundStyle(Theme.text2)
                .padding(.horizontal, 20).padding(.top, 8)
        }
    }

    private func note(_ info: DownloadInfo) -> String {
        var s = info.qualities.isEmpty ? "Only the audio of this video can be downloaded."
            : audioOnly ? "Just the audio is saved." : "Video and audio are downloaded separately and joined into one MP4."
        if DownloadPrefs.onlyOnWifi && !store.unmetered { s += " The download waits for Wi-Fi." }
        return s
    }

    private func load() async {
        error = nil
        do {
            let i = try await Core.downloadInfo(video.id)
            let want = DownloadPrefs.preferredQuality
            height = i.qualities.first { $0.height <= want }?.height ?? i.qualities.last?.height ?? 0
            if i.qualities.isEmpty { audioOnly = true }
            info = i
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func start() {
        guard let info else { return }
        store.enqueue(
            videoId: video.id, title: info.title.isEmpty ? video.title : info.title,
            channel: info.channel.isEmpty ? video.channel : info.channel,
            thumbnail: video.thumbnail.isEmpty ? info.thumbnail : video.thumbnail,
            seconds: Int(info.seconds), height: height, audioOnly: audioOnly)
        // Android's "Download started" toast
        Toast.show(DownloadPrefs.onlyOnWifi && !store.unmetered ? "Download waits for Wi-Fi" : "Download started")
        dismiss()
    }
}

// MARK: the Downloads page

/// The Downloads page (Android `DownloadsScreen`): All / Videos / Audio, each download
/// with its progress while it runs; tap to play the file (offline too), ⋮ or swipe to
/// cancel or delete.
struct DownloadsView: View {
    @ObservedObject private var store = DownloadStore.shared
    @EnvironmentObject private var model: PlayerModel
    @State private var chip = 0
    @State private var confirm: DownloadItem?

    private var shown: [DownloadItem] {
        store.items.filter { chip == 1 ? !$0.audioOnly : chip == 2 ? $0.audioOnly : true }
    }

    private var subtitle: String? {
        let done = store.items.filter { $0.status == .done }
        guard !done.isEmpty else { return nil }
        return "\(done.count) downloaded • \(byteText(done.reduce(0) { $0 + $1.size }))"
    }

    var body: some View {
        VStack(spacing: 0) {
            BackTopBar(title: "Downloads", subtitle: subtitle)
            if !store.items.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(["All", "Videos", "Audio"].enumerated()), id: \.offset) { i, title in
                        Button { chip = i } label: { ChipView(title: title, selected: chip == i) }.buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.bottom, 6)
            }
            if shown.isEmpty {
                ContentUnavailableView("No downloads", systemImage: "arrow.down.circle",
                                       description: Text("Download videos or audio from the watch page."))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(shown) { item in
                        DownloadRow(item: item, thumb: store.thumbURL(item), file: store.fileURL(item), waiting: store.waitingText,
                                    onOpen: { open(item) }, onRetry: { store.retry(item) }, onDelete: { confirm = item })
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Theme.bg)
                            .listRowSeparator(.hidden)
                            .swipeActions(edge: .trailing) {
                                Button { confirm = item } label: { Label(item.finished ? "Delete" : "Cancel", systemImage: "trash") }
                                    .tint(Theme.accent)
                            }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
        .alert(confirm?.finished == false ? "Cancel download?" : "Delete download?",
               isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), presenting: confirm) { item in
            Button("Delete", role: .destructive) { store.delete(item) }
            Button("Keep", role: .cancel) {}
        } message: { item in
            Text("\"\(item.title)\" will be removed from this device.")
        }
    }

    /// Plays a finished download from its file; retries a failed one.
    private func open(_ item: DownloadItem) {
        switch item.status {
        case .done:
            guard let url = store.fileURL(item) else { return }
            let v = Video(id: item.videoId, title: item.title, channel: item.channel, channel_id: "", avatar: "",
                          length: item.seconds > 0 ? clockText(item.seconds) : "", views: "", published: "",
                          thumbnail: item.thumbnail, is_live: false)
            // from Settings the page is in a sheet: close it so the watch page shows
            (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.rootViewController?
                .presentedViewController?.dismiss(animated: true)
            model.open(v, localFile: url)
        case .failed:
            store.retry(item)
        default:
            break
        }
    }
}

/// A download in the list: thumbnail, title, channel, then the progress or the quality
/// and size; ⋮ for Play, Share file, Retry and Delete / Cancel.
private struct DownloadRow: View {
    let item: DownloadItem
    let thumb: URL?
    let file: URL?
    let waiting: String
    var onOpen: () -> Void
    var onRetry: () -> Void
    var onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            thumbnail
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.titleSmall).foregroundStyle(Theme.text).lineLimit(2)
                Text(item.channel).font(.bodySmall).foregroundStyle(Theme.text2).lineLimit(1)
                switch item.status {
                case .running where item.size > 0:
                    ProgressView(value: item.progress).tint(Theme.accent).padding(.vertical, 4)
                case .queued, .running, .merging:
                    ProgressView(value: nil as Double?).progressViewStyle(.linear).tint(Theme.accent).padding(.vertical, 4)
                default:
                    EmptyView()
                }
                Text(status).font(.bodySmall).lineLimit(2)
                    .foregroundStyle(item.status == .failed ? Theme.accent : Theme.text2)
                    .fontWeight(item.status == .failed ? .medium : .regular)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                if item.status == .done {
                    Button { onOpen() } label: { Label("Play", systemImage: "play") }
                    if let file { ShareLink(item: file) { Label("Share file", systemImage: "square.and.arrow.up") } }
                }
                if item.status == .failed { Button { onRetry() } label: { Label("Retry", systemImage: "arrow.clockwise") } }
                Button(role: .destructive) { onDelete() } label: { Label(item.finished ? "Delete" : "Cancel", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.system(size: 16))
                    .foregroundStyle(Theme.text).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("downloadMenu")
        }
        .padding(.leading, 12).padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
    }

    /// Android `statusText`.
    private var status: String {
        switch item.status {
        case .queued: waiting
        case .running: item.size > 0 ? "\(Int(item.progress * 100))% of \(byteText(item.size))" : "Starting…"
        case .merging: "Finishing…"
        case .done: [item.quality, item.size > 0 ? byteText(item.size) : ""].filter { !$0.isEmpty }.joined(separator: " • ")
        case .failed: item.error ?? "Download failed"
        }
    }

    private var thumbnail: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let thumb, let image = UIImage(contentsOfFile: thumb.path) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    AsyncImage(url: URL(string: item.thumbnail)) { $0.resizable().scaledToFill() } placeholder: { Theme.skeleton }
                }
            }
            .overlay {
                if item.status != .done {
                    ZStack {
                        Color.black.opacity(0.45)
                        Image(systemName: item.status == .failed ? "exclamationmark.circle" : "arrow.down.to.line")
                            .font(.system(size: 20)).foregroundStyle(.white)
                    }
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if item.status == .done {
                    Group {
                        if item.audioOnly {
                            Image(systemName: "headphones").font(.system(size: 11, weight: .semibold))
                        } else if item.seconds > 0 {
                            Text(clockText(item.seconds)).font(.system(size: 12, weight: .medium))
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4))
                    .padding(4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .frame(width: 140)
    }
}
