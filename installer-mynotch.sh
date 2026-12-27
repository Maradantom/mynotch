#!/bin/bash
# MyNotch : compile et installe une encoche interactive pour Mac.
# Installe uniquement dans ~/Applications/MyNotch.app
# Desinstaller : quitter MyNotch puis mettre ce fichier .app a la corbeille.
set -euo pipefail
BUILD=3

if [ "$(uname)" != "Darwin" ]; then
  echo "Ce script fonctionne uniquement sur un Mac."; exit 1
fi
if [ "$(sw_vers -productVersion | cut -d. -f1)" -lt 14 ]; then
  echo "Il faut macOS 14 (Sonoma) ou plus recent."; exit 1
fi
if ! xcode-select -p >/dev/null 2>&1; then
  echo "Il manque les outils de developpement Apple (gratuits)."
  echo "Clique sur Installer dans la fenetre qui s'ouvre, attends la fin, puis relance ce script."
  xcode-select --install || true
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
NEW="$TMP/MyNotch.app"
APP="$HOME/Applications/MyNotch.app"
mkdir -p "$NEW/Contents/MacOS" "$HOME/Applications"

cat > "$TMP/MyNotch.swift" <<'SWIFT'
import AppKit
import SwiftUI
import AVFoundation
import AudioToolbox
import CoreAudio
import CoreImage
import EventKit
import IOKit.ps
import QuickLookThumbnailing
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Reglages
final class Prefs: ObservableObject {
    static let store = UserDefaults.standard

    private static func flag(_ key: String, _ fallback: Bool) -> Bool {
        store.object(forKey: key) == nil ? fallback : store.bool(forKey: key)
    }

    @Published var openOnHover = Prefs.flag("openOnHover", true) { didSet { Prefs.store.set(openOnHover, forKey: "openOnHover") } }
    @Published var haptics = Prefs.flag("haptics", true) { didSet { Prefs.store.set(haptics, forKey: "haptics") } }
    @Published var liveMusic = Prefs.flag("liveMusic", true) { didSet { Prefs.store.set(liveMusic, forKey: "liveMusic") } }
    @Published var announceTrack = Prefs.flag("announceTrack", true) { didSet { Prefs.store.set(announceTrack, forKey: "announceTrack") } }
    @Published var onlineArtwork = Prefs.flag("onlineArtwork", true) { didSet { Prefs.store.set(onlineArtwork, forKey: "onlineArtwork") } }
    @Published var showVolume = Prefs.flag("showVolume", true) { didSet { Prefs.store.set(showVolume, forKey: "showVolume") } }
    @Published var replaceHUD = Prefs.flag("replaceHUD", false) { didSet { Prefs.store.set(replaceHUD, forKey: "replaceHUD") } }
    @Published var showBattery = Prefs.flag("showBattery", true) { didSet { Prefs.store.set(showBattery, forKey: "showBattery") } }
    @Published var showAudioDevice = Prefs.flag("showAudioDevice", true) { didSet { Prefs.store.set(showAudioDevice, forKey: "showAudioDevice") } }
    @Published var plainScreens = Prefs.flag("plainScreens", true) { didSet { Prefs.store.set(plainScreens, forKey: "plainScreens") } }
    @Published var autoUpdate = Prefs.flag("autoUpdate", true) { didSet { Prefs.store.set(autoUpdate, forKey: "autoUpdate") } }
    @Published var city: String = Prefs.store.string(forKey: "city") ?? "Lyon" { didSet { Prefs.store.set(city, forKey: "city") } }
    @Published var latitude: Double = Prefs.store.object(forKey: "latitude") as? Double ?? 45.76 { didSet { Prefs.store.set(latitude, forKey: "latitude") } }
    @Published var longitude: Double = Prefs.store.object(forKey: "longitude") as? Double ?? 4.84 { didSet { Prefs.store.set(longitude, forKey: "longitude") } }
}

// MARK: - Etats de l'encoche
enum NotchTab: String, CaseIterable, Identifiable {
    case home, files, timer, mirror
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .files: return "tray.fill"
        case .timer: return "timer"
        case .mirror: return "web.camera.fill"
        }
    }

    var title: String {
        switch self {
        case .home: return "Accueil"
        case .files: return "Fichiers"
        case .timer: return "Minuteur"
        case .mirror: return "Miroir"
        }
    }
}

// Message bref affiche de part et d'autre de l'encoche
struct Notice: Equatable {
    var icon: String
    var text: String
    var value: String = ""
    var level: Double? = nil
    var tint: Color = .white
}

enum LiveState: Equatable {
    case idle
    case notice(Notice)
    case timer
    case music
    case track
}

// MARK: - Donnees centrales
final class NotchModel: ObservableObject {
    let prefs: Prefs
    let music = MusicCenter()
    let shelf = Shelf()
    let camera = CameraAccess()
    let countdown = Countdown()
    let agenda = Agenda()
    let weather = Weather()
    let power = PowerCenter()
    let sound = SoundCenter()

    @Published var isOpen = false
    @Published var hovering = false
    @Published var tab: NotchTab = .home
    @Published var notice: Notice?
    @Published var showingTrack = false
    @Published var notch = CGSize(width: 190, height: 32)
    @Published var hasRealNotch = true

    static let openWidth: CGFloat = 620
    static let openContent: CGFloat = 166

    private var noticeWork: DispatchWorkItem?
    private var trackWork: DispatchWorkItem?

    init(prefs: Prefs) { self.prefs = prefs }

    var live: LiveState {
        if let notice = notice { return .notice(notice) }
        if countdown.isActive { return .timer }
        if prefs.liveMusic && music.hasTrack && music.playing {
            return showingTrack ? .track : .music
        }
        return .idle
    }

    // Largeur ajoutee de chaque cote de l'encoche quand elle est fermee
    var sideWidth: CGFloat {
        switch live {
        case .idle: return 0
        case .notice: return 112
        case .timer: return 60
        case .music, .track: return notch.height + 8
        }
    }

    var size: CGSize {
        if isOpen {
            return CGSize(width: NotchModel.openWidth, height: notch.height + NotchModel.openContent)
        }
        var width = notch.width + sideWidth * 2
        var height = notch.height
        if live == .track { height += 28 }
        if hovering { width += 10; height += 4 }
        return CGSize(width: width, height: height)
    }

    func show(_ value: Notice, seconds: Double = 2.2) {
        noticeWork?.cancel()
        notice = value
        let work = DispatchWorkItem { [weak self] in self?.notice = nil }
        noticeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func announceTrack() {
        guard prefs.announceTrack, prefs.liveMusic, music.playing else { return }
        trackWork?.cancel()
        showingTrack = true
        let work = DispatchWorkItem { [weak self] in self?.showingTrack = false }
        trackWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }
}

// MARK: - Musique
final class MusicCenter: ObservableObject {
    @Published var title = ""
    @Published var artist = ""
    @Published var playing = false
    @Published var duration: Double = 0
    @Published var artwork: NSImage?
    @Published var tint = Color.white
    @Published var appIcon: NSImage?
    // Position en cours de reglage a la souris
    @Published var dragged: Double?
    @Published private var elapsed: Double = 0
    private var stamp = Date()
    private var source = ""
    private var process: Process?
    private var buffer = Data()
    private var lastBridge = Date.distantPast
    private var stopped = false
    private let readQueue = DispatchQueue(label: "mynotch.musique")
    var onTrackChange: (() -> Void)?
    var onChange: (() -> Void)?

    var hasTrack: Bool { !title.isEmpty }

    func position(at date: Date) -> Double {
        let value = playing ? elapsed + date.timeIntervalSince(stamp) : elapsed
        return max(0, duration > 0 ? min(value, duration) : value)
    }

    // Commandes systeme : elles visent l'app qui joue, quelle qu'elle soit
    private typealias SendCommand = @convention(c) (Int, AnyObject?) -> Bool
    private typealias SetElapsed = @convention(c) (Double) -> Void
    private static let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW)
    private static let send: SendCommand? = {
        guard let symbol = dlsym(handle, "MRMediaRemoteSendCommand") else { return nil }
        return unsafeBitCast(symbol, to: SendCommand.self)
    }()
    private static let setElapsed: SetElapsed? = {
        guard let symbol = dlsym(handle, "MRMediaRemoteSetElapsedTime") else { return nil }
        return unsafeBitCast(symbol, to: SetElapsed.self)
    }()

    func toggle() {
        _ = MusicCenter.send?(2, nil)
        elapsed = position(at: Date())
        stamp = Date()
        playing.toggle()
        onChange?()
    }
    func next() { _ = MusicCenter.send?(4, nil) }
    func previous() { _ = MusicCenter.send?(5, nil) }
    func seek(to seconds: Double) {
        MusicCenter.setElapsed?(seconds)
        elapsed = seconds
        stamp = Date()
    }

    // Lecture du titre en cours, toutes apps confondues. Le petit script tourne
    // cinq minutes puis se relance, et s'arrete seul si MyNotch est ferme.
    private static let script = """
    ObjC.import('Foundation');
    $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
    const R = $.NSClassFromString('MRNowPlayingRequest');
    const out = $.NSFileHandle.fileHandleWithStandardOutput;
    let sentArt = '';
    function un(v) { try { const x = ObjC.unwrap(v); return x === undefined ? null : x; } catch (e) { return null; } }
    for (let i = 0; i < 300; i++) {
      const r = {};
      try {
        const info = R.localNowPlayingItem.nowPlayingInfo;
        const raw = k => info.valueForKey('kMRMediaRemoteNowPlayingInfo' + k);
        r.title = un(raw('Title'));
        if (r.title) {
          r.artist = un(raw('Artist'));
          r.duration = un(raw('Duration'));
          r.elapsed = un(raw('ElapsedTime'));
          r.rate = un(raw('PlaybackRate'));
          try { r.stamp = raw('Timestamp').timeIntervalSince1970; } catch (e) {}
          try { r.playing = R.localIsPlaying ? true : false; } catch (e) {}
          try { r.app = un(R.localNowPlayingPlayerPath.client.bundleIdentifier); } catch (e) {}
          try { r.parent = un(R.localNowPlayingPlayerPath.client.parentApplicationBundleIdentifier); } catch (e) {}
          const key = r.title + '|' + r.artist;
          if (key !== sentArt) {
            try {
              const art = un(raw('ArtworkData').base64EncodedStringWithOptions(0));
              if (art) { r.art = art; sentArt = key; }
            } catch (e) {}
          }
        }
      } catch (e) {}
      const line = $(JSON.stringify(r) + '\\n');
      out.writeData(line.dataUsingEncoding(4));
      delay(1);
    }
    """

    func start() {
        launchReader()
        let center = DistributedNotificationCenter.default()
        for name in ["com.spotify.client.PlaybackStateChanged", "com.apple.Music.playerInfo"] {
            center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                let info = note.userInfo ?? [:]
                DispatchQueue.main.async { self?.fallback(info, name) }
            }
        }
    }

    func stop() {
        stopped = true
        process?.terminate()
    }

    private func launchReader() {
        guard !stopped else { return }
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-l", "JavaScript", "-e", MusicCenter.script]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] file in
            let data = file.availableData
            if data.isEmpty { file.readabilityHandler = nil; return }
            self?.readQueue.async { self?.receive(data) }
        }
        task.terminationHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                self?.readQueue.async { self?.buffer.removeAll() }
                self?.launchReader()
            }
        }
        do {
            try task.run()
            process = task
        } catch {
            NSLog("MyNotch : lecture de la musique impossible : \(error)")
        }
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        while let end = buffer.firstIndex(of: 10) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer = Data(buffer[buffer.index(after: end)...])
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            var image: NSImage?
            if let text = json["art"] as? String, let bytes = Data(base64Encoded: text, options: .ignoreUnknownCharacters) {
                image = NSImage(data: bytes)
            }
            let color = image.flatMap { MusicCenter.averageColor($0) }
            DispatchQueue.main.async { [weak self] in self?.apply(json, image, color) }
        }
    }

    private func apply(_ json: [String: Any], _ image: NSImage?, _ color: Color?) {
        guard let newTitle = json["title"] as? String, !newTitle.isEmpty else {
            // Plus rien en lecture, sauf si les notifications de Spotify ou Musique disent le contraire
            if lastBridge != .distantPast && hasTrack { clear() }
            return
        }
        lastBridge = Date()
        let newArtist = json["artist"] as? String ?? ""
        let rate = json["rate"] as? Double ?? 0
        let isPlaying = (json["playing"] as? Bool ?? false) || rate > 0
        var place = json["elapsed"] as? Double ?? 0
        if isPlaying, let time = json["stamp"] as? Double {
            place += max(0, Date().timeIntervalSince1970 - time) * max(rate, 1)
        }
        let app = (json["parent"] as? String) ?? (json["app"] as? String) ?? ""
        update(title: newTitle, artist: newArtist, playing: isPlaying,
               duration: json["duration"] as? Double ?? 0, elapsed: place, app: app)
        if let image = image {
            artwork = image
            tint = color ?? .white
        }
    }

    // Secours sans autorisation : Spotify et Musique annoncent eux-memes leurs changements
    private func fallback(_ info: [AnyHashable: Any], _ name: String) {
        guard Date().timeIntervalSince(lastBridge) > 5 else { return }
        guard let newTitle = info["Name"] as? String else { return }
        let state = (info["Player State"] as? String ?? "").lowercased()
        let total = (info["Duration"] as? Double) ?? (info["Total Time"] as? Double) ?? 0
        let app = name.hasPrefix("com.spotify") ? "com.spotify.client" : "com.apple.Music"
        update(title: newTitle, artist: info["Artist"] as? String ?? "", playing: state == "playing",
               duration: total / 1000, elapsed: info["Playback Position"] as? Double ?? 0, app: app)
    }

    private func update(title newTitle: String, artist newArtist: String, playing isPlaying: Bool,
                        duration total: Double, elapsed place: Double, app: String) {
        let changed = newTitle != title || newArtist != artist
        let resumed = isPlaying != playing
        if changed {
            title = newTitle
            artist = newArtist
            artwork = nil
            tint = .white
        }
        if resumed { playing = isPlaying }
        if total != duration { duration = total }
        // On ne corrige la position que si elle a vraiment bouge
        if changed || resumed || abs(position(at: Date()) - place) > 1.5 {
            elapsed = place
            stamp = Date()
        }
        if app != source {
            source = app
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) {
                appIcon = NSWorkspace.shared.icon(forFile: url.path)
            } else {
                appIcon = nil
            }
        }
        if changed {
            onTrackChange?()
            findArtwork()
        }
        if changed || resumed { onChange?() }
    }

    // macOS ne transmet pas toujours la pochette : on la cherche dans le catalogue public d'Apple
    private func findArtwork() {
        let wantedTitle = title
        let wantedArtist = artist
        guard UserDefaults.standard.object(forKey: "onlineArtwork") as? Bool ?? true, !wantedArtist.isEmpty else { return }
        var parts = URLComponents(string: "https://itunes.apple.com/search")
        parts?.queryItems = [URLQueryItem(name: "term", value: "\(wantedArtist) \(wantedTitle)"),
                             URLQueryItem(name: "media", value: "music"), URLQueryItem(name: "entity", value: "song"),
                             URLQueryItem(name: "country", value: "FR"), URLQueryItem(name: "limit", value: "8")]
        guard let url = parts?.url else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let songs = json?["results"] as? [[String: Any]] ?? []
            // Titre et artiste doivent correspondre, pour ne pas afficher une mauvaise pochette
            let song = songs.first {
                MusicCenter.matches($0["trackName"] as? String ?? "", wantedTitle)
                    && MusicCenter.matches($0["artistName"] as? String ?? "", wantedArtist)
            }
            guard let small = song?["artworkUrl100"] as? String,
                  let large = URL(string: small.replacingOccurrences(of: "100x100", with: "300x300")) else { return }
            URLSession.shared.dataTask(with: large) { bytes, _, _ in
                guard let bytes = bytes, let image = NSImage(data: bytes) else { return }
                let color = MusicCenter.averageColor(image)
                DispatchQueue.main.async {
                    guard let self = self, self.title == wantedTitle, self.artist == wantedArtist, self.artwork == nil else { return }
                    self.artwork = image
                    self.tint = color ?? .white
                }
            }.resume()
        }.resume()
    }

    private static func matches(_ first: String, _ second: String) -> Bool {
        func clean(_ text: String) -> String {
            let plain = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
            // Ignore ce qui suit une parenthese ou un tiret : (feat. X), - Remastered
            let short = plain.components(separatedBy: " (")[0].components(separatedBy: " - ")[0]
            return String(short.filter { $0.isLetter || $0.isNumber })
        }
        let a = clean(first), b = clean(second)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || a.hasPrefix(b) || b.hasPrefix(a)
    }

    private func clear() {
        title = ""; artist = ""; playing = false; duration = 0; elapsed = 0
        artwork = nil; tint = .white; source = ""; appIcon = nil
        onChange?()
    }

    func openSource() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    // Couleur moyenne de la pochette, eclaircie pour rester lisible sur du noir
    private static func averageColor(_ image: NSImage) -> Color? {
        guard let data = image.tiffRepresentation, let input = CIImage(data: data),
              let filter = CIFilter(name: "CIAreaAverage") else { return nil }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: input.extent), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CIContext(options: nil)
        context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let base = NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        base.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: Double(hue), saturation: Double(min(saturation * 1.3, 0.75)), brightness: Double(max(brightness, 0.85)))
    }
}

// MARK: - Fichiers poses dans l'encoche
struct ShelfItem: Identifiable, Equatable {
    let url: URL
    var id: String { url.path }
}

final class Shelf: ObservableObject {
    @Published var items: [ShelfItem] = []
    @Published var previews: [String: NSImage] = [:]
    @Published var overAirDrop = false

    init() {
        let paths = UserDefaults.standard.stringArray(forKey: "shelf") ?? []
        items = paths.map { ShelfItem(url: URL(fileURLWithPath: $0)) }
    }

    private func save() {
        UserDefaults.standard.set(items.map { $0.url.path }, forKey: "shelf")
    }

    // Les fichiers deplaces ou supprimes ailleurs disparaissent de la liste
    func refresh() {
        let kept = items.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        if kept != items { items = kept; save() }
        for item in items where previews[item.id] == nil { loadPreview(item) }
    }

    func add(_ url: URL) {
        let item = ShelfItem(url: url)
        guard url.isFileURL, !items.contains(item) else { return }
        items.append(item)
        save()
        loadPreview(item)
    }

    func remove(_ item: ShelfItem) {
        items.removeAll { $0 == item }
        previews[item.id] = nil
        save()
    }

    func clear() {
        items = []
        previews = [:]
        save()
    }

    func icon(_ item: ShelfItem) -> NSImage {
        previews[item.id] ?? NSWorkspace.shared.icon(forFile: item.url.path)
    }

    private func loadPreview(_ item: ShelfItem) {
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 64, height: 64),
                                                   scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] result, _ in
            guard let image = result?.nsImage else { return }
            DispatchQueue.main.async { self?.previews[item.id] = image }
        }
    }

    // Lit les adresses des fichiers deposes
    static func read(_ providers: [NSItemProvider], _ done: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url = url {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { done(urls) }
    }
}

@MainActor
enum Share {
    static func airDrop(_ urls: [URL]) {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return }
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: urls)
    }
}

// MARK: - Minuteur
final class Countdown: ObservableObject {
    @Published var total: Double = 25 * 60
    @Published var remaining: Double = 25 * 60
    @Published var running = false
    private var end = Date()
    private var timer: Timer?
    var onFinish: (() -> Void)?
    var onChange: (() -> Void)?

    var isActive: Bool { running || remaining < total }
    var progress: Double { total > 0 ? remaining / total : 0 }
    var text: String {
        let seconds = Int(remaining.rounded(.up))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    func choose(_ minutes: Int) {
        pause()
        total = Double(minutes) * 60
        remaining = total
        onChange?()
    }

    func toggle() {
        if running { pause() } else { start() }
        onChange?()
    }

    func reset() {
        pause()
        remaining = total
        onChange?()
    }

    private func start() {
        if remaining <= 0 { remaining = total }
        end = Date().addingTimeInterval(remaining)
        running = true
        let ticker = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.tick() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    private func pause() {
        timer?.invalidate()
        timer = nil
        running = false
    }

    private func tick() {
        guard running else { return }
        remaining = max(0, end.timeIntervalSinceNow)
        if remaining <= 0 {
            pause()
            remaining = total
            onChange?()
            onFinish?()
        }
    }
}

// MARK: - Calendrier
struct AgendaEvent: Identifiable {
    let id: String
    let title: String
    let when: String
    let color: Color
}

final class Agenda: ObservableObject {
    @Published var events: [AgendaEvent] = []
    @Published var status = EKEventStore.authorizationStatus(for: .event)
    private let store = EKEventStore()

    init() {
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    func ask() {
        store.requestFullAccessToEvents { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    func refresh() {
        status = EKEventStore.authorizationStatus(for: .event)
        guard status == .fullAccess else { return }
        let now = Date()
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 2, to: start) else { return }
        let predicate = store.predicateForEvents(withStart: now, end: end, calendars: nil)
        let found = store.events(matching: predicate).sorted { $0.startDate < $1.startDate }
        let hours = DateFormatter()
        hours.locale = Locale(identifier: "fr_FR")
        hours.dateFormat = "HH:mm"
        var list: [AgendaEvent] = []
        for event in found.prefix(3) {
            let begin: Date = event.startDate
            let day = calendar.isDate(begin, inSameDayAs: now) || begin < now ? "" : "Demain "
            let hour = event.isAllDay ? "Journée" : hours.string(from: begin)
            let color = Color(cgColor: event.calendar.cgColor)
            list.append(AgendaEvent(id: "\(event.eventIdentifier ?? "")\(begin.timeIntervalSince1970)",
                                    title: event.title ?? "Sans titre", when: day + hour, color: color))
        }
        events = list
    }
}

// MARK: - Meteo (Open-Meteo)
final class Weather: ObservableObject {
    @Published var degrees: Double?
    @Published var code = 3
    private var last = Date.distantPast

    var icon: String {
        switch code {
        case 0: return "sun.max.fill"
        case 1, 2: return "cloud.sun.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }

    func refresh(_ prefs: Prefs, force: Bool = false) {
        guard force || Date().timeIntervalSince(last) > 900 else { return }
        last = Date()
        let latitude = prefs.latitude
        let address = "https://api.open-meteo.com/v1/forecast?latitude=\(latitude)&longitude=\(prefs.longitude)&current=temperature_2m,weather_code"
        guard let url = URL(string: address) else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let current = json["current"] as? [String: Any],
                  let value = current["temperature_2m"] as? Double else {
                DispatchQueue.main.async { self?.last = .distantPast }
                return
            }
            let newCode = current["weather_code"] as? Int ?? 3
            DispatchQueue.main.async {
                guard prefs.latitude == latitude else { return }
                self?.degrees = value
                self?.code = newCode
            }
        }.resume()
    }

    func find(_ name: String, _ prefs: Prefs, _ done: @escaping (Bool) -> Void) {
        var parts = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")
        parts?.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "count", value: "1"),
                             URLQueryItem(name: "language", value: "fr")]
        guard let url = parts?.url else { done(false); return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let first = (json?["results"] as? [[String: Any]])?.first
            DispatchQueue.main.async {
                guard let first = first, let latitude = first["latitude"] as? Double,
                      let longitude = first["longitude"] as? Double else { done(false); return }
                prefs.latitude = latitude
                prefs.longitude = longitude
                prefs.city = first["name"] as? String ?? name
                self?.refresh(prefs, force: true)
                done(true)
            }
        }.resume()
    }
}

// MARK: - Batterie
final class PowerCenter: ObservableObject {
    @Published var level: Int?
    @Published var plugged = false
    private var ready = false
    var onPlug: ((Bool, Int) -> Void)?
    var onLow: ((Int) -> Void)?

    var icon: String {
        if plugged { return "battery.100percent.bolt" }
        switch level ?? 100 {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    func start() {
        refresh()
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { pointer in
            guard let pointer = pointer else { return }
            let center = Unmanaged<PowerCenter>.fromOpaque(pointer).takeUnretainedValue()
            DispatchQueue.main.async { center.refresh() }
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
    }

    func refresh() {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for source in list {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  info["Type"] as? String == "InternalBattery",
                  let value = info["Current Capacity"] as? Int else { continue }
            let isPlugged = info["Power Source State"] as? String == "AC Power"
            let oldLevel = level
            let oldPlugged = plugged
            if level != value { level = value }
            if plugged != isPlugged { plugged = isPlugged }
            if ready {
                if oldPlugged != isPlugged { onPlug?(isPlugged, value) }
                if !isPlugged, let old = oldLevel {
                    for limit in [20, 10] where old > limit && value <= limit { onLow?(value) }
                }
            }
            ready = true
            return
        }
    }
}

// MARK: - Son
final class SoundCenter {
    private var observed = Set<AudioDeviceID>()
    private var device = AudioDeviceID(0)
    private var lastVolume: Float = -1
    private var lastMuted = false
    var onVolume: ((Float, Bool) -> Void)?
    var onDevice: ((String, Bool) -> Void)?

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static let volumeAddress = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
    private static let muteAddress = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
    private static let defaultAddress = address(kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal)

    func start() {
        var target = SoundCenter.defaultAddress
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &target, .main) { [weak self] _, _ in
            self?.deviceChanged(announce: true)
        }
        deviceChanged(announce: false)
    }

    private func deviceChanged(announce: Bool) {
        var target = SoundCenter.defaultAddress
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &target, 0, nil, &size, &id)
        guard status == noErr, id != 0, id != device else { return }
        device = id
        lastVolume = volume() ?? -1
        lastMuted = muted()
        if !observed.contains(id) {
            observed.insert(id)
            for item in [SoundCenter.volumeAddress, SoundCenter.muteAddress] {
                var watched = item
                AudioObjectAddPropertyListenerBlock(id, &watched, .main) { [weak self] _, _ in
                    self?.volumeChanged(id)
                }
            }
        }
        if announce { onDevice?(name(id), isBluetooth(id)) }
    }

    private func volumeChanged(_ id: AudioDeviceID) {
        guard id == device, let value = volume() else { return }
        let mute = muted()
        guard abs(value - lastVolume) > 0.001 || mute != lastMuted else { return }
        lastVolume = value
        lastMuted = mute
        onVolume?(value, mute)
    }

    func volume() -> Float? {
        var target = SoundCenter.volumeAddress
        guard AudioObjectHasProperty(device, &target) else { return nil }
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(device, &target, 0, nil, &size, &value) == noErr ? value : nil
    }

    func muted() -> Bool {
        var target = SoundCenter.muteAddress
        guard AudioObjectHasProperty(device, &target) else { return false }
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &target, 0, nil, &size, &value) == noErr && value != 0
    }

    // Renvoie faux si la sortie n'a pas de volume reglable (ecran HDMI par exemple)
    func change(by step: Float) -> Bool {
        guard let current = volume() else { return false }
        var target = SoundCenter.volumeAddress
        var writable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(device, &target, &writable) == noErr, writable.boolValue else { return false }
        var value = Float32(min(1, max(0, current + step)))
        let size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectSetPropertyData(device, &target, 0, nil, size, &value) == noErr else { return false }
        if muted() { _ = setMuted(false) }
        lastVolume = value
        lastMuted = false
        onVolume?(value, false)
        return true
    }

    func toggleMute() -> Bool {
        let wanted = !muted()
        guard setMuted(wanted) else { return false }
        lastMuted = wanted
        onVolume?(volume() ?? 0, wanted)
        return true
    }

    private func setMuted(_ wanted: Bool) -> Bool {
        var target = SoundCenter.muteAddress
        guard AudioObjectHasProperty(device, &target) else { return false }
        var value: UInt32 = wanted ? 1 : 0
        return AudioObjectSetPropertyData(device, &target, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    private func name(_ id: AudioDeviceID) -> String {
        var target = SoundCenter.address(kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &target, 0, nil, &size, &value) == noErr, let text = value else { return "Sortie audio" }
        return text.takeRetainedValue() as String
    }

    private func isBluetooth(_ id: AudioDeviceID) -> Bool {
        var target = SoundCenter.address(kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal)
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &target, 0, nil, &size, &value) == noErr else { return false }
        return value == kAudioDeviceTransportTypeBluetooth || value == kAudioDeviceTransportTypeBluetoothLE
    }
}

// MARK: - Luminosite de l'ecran du Mac
enum Brightness {
    private typealias Getter = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias Setter = @convention(c) (UInt32, Float) -> Int32
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static let getter: Getter? = {
        guard let symbol = dlsym(handle, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(symbol, to: Getter.self)
    }()
    private static let setter: Setter? = {
        guard let symbol = dlsym(handle, "DisplayServicesSetBrightness") else { return nil }
        return unsafeBitCast(symbol, to: Setter.self)
    }()

    private static func builtIn() -> UInt32? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    static func change(by step: Float) -> Float? {
        guard let display = builtIn(), let getter = getter, let setter = setter else { return nil }
        var value: Float = 0
        guard getter(display, &value) == 0 else { return nil }
        let wanted = min(1, max(0, value + step))
        return setter(display, wanted) == 0 ? wanted : nil
    }
}

// MARK: - Touches volume et luminosite
// Actif seulement si Tom coche l'option : demande l'autorisation Accessibilite.
final class MediaKeys {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    // Renvoie vrai si MyNotch a traite la touche
    var onKey: ((Int) -> Bool)?

    var active: Bool { tap != nil }

    func start(prompt: Bool) {
        guard tap == nil else { return }
        let options = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else { return }
        let callback: CGEventTapCallBack = { _, type, event, pointer in
            let pass = Unmanaged.passUnretained(event)
            guard let pointer = pointer else { return pass }
            let keys = Unmanaged<MediaKeys>.fromOpaque(pointer).takeUnretainedValue()
            return keys.handle(type, event) ? nil : pass
        }
        let mask = CGEventMask(1) << CGEventMask(14)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        tap = port
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    func stop() {
        guard let port = tap else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        if let source = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(port)
        tap = nil
        source = nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let port = tap { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        guard type.rawValue == 14, let key = NSEvent(cgEvent: event), key.subtype.rawValue == 8 else { return false }
        let code = (key.data1 & 0xFFFF0000) >> 16
        let isDown = ((key.data1 & 0xFF00) >> 8) == 0x0A
        // 0 et 1 : volume, 2 et 3 : luminosite, 7 : muet
        guard [0, 1, 2, 3, 7].contains(code) else { return false }
        guard isDown else { return false }
        return onKey?(code) ?? false
    }
}

// MARK: - Forme de l'encoche
struct NotchShape: Shape {
    var top: CGFloat
    var bottom: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(top, bottom) }
        set { top = newValue.first; bottom = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let left = rect.minX + top
        let right = rect.maxX - top
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.minY + top), control: CGPoint(x: left, y: rect.minY))
        path.addLine(to: CGPoint(x: left, y: rect.maxY - bottom))
        path.addQuadCurve(to: CGPoint(x: left + bottom, y: rect.maxY), control: CGPoint(x: left, y: rect.maxY))
        path.addLine(to: CGPoint(x: right - bottom, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: right, y: rect.maxY - bottom), control: CGPoint(x: right, y: rect.maxY))
        path.addLine(to: CGPoint(x: right, y: rect.minY + top))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: right, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

// MARK: - Interface
struct RootView: View {
    @ObservedObject var model: NotchModel
    let actions: NotchActions

    private var flare: CGFloat {
        if model.isOpen { return 12 }
        return model.live == .idle && !model.hovering ? 0 : 6
    }

    private var shape: NotchShape {
        NotchShape(top: flare, bottom: model.isOpen ? 26 : (model.live == .track ? 16 : 10))
    }

    var body: some View {
        VStack(spacing: 0) {
            notchBody
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private var notchBody: some View {
        ZStack(alignment: .top) {
            shape.fill(Color.black)
            content
        }
        .frame(width: model.size.width + flare * 2, height: model.size.height)
        .clipShape(shape)
        .contentShape(Rectangle())
        .shadow(color: .black.opacity(model.isOpen ? 0.45 : 0), radius: 14, y: 6)
        .onTapGesture { if !model.isOpen { actions.open(nil) } }
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            drop(providers)
            return true
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.8), value: model.size)
        .animation(.spring(response: 0.36, dampingFraction: 0.8), value: model.isOpen)
    }

    private func drop(_ providers: [NSItemProvider]) {
        let shelf = model.shelf
        Shelf.read(providers) { urls in urls.forEach { shelf.add($0) } }
    }

    @ViewBuilder private var content: some View {
        if model.isOpen {
            OpenView(model: model, power: model.power, actions: actions)
                // Taille finale des le depart : rien ne se deforme pendant l'animation
                .frame(width: NotchModel.openWidth, height: model.notch.height + NotchModel.openContent)
                .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
        } else {
            ClosedView(model: model, music: model.music, countdown: model.countdown)
                .transition(.opacity)
        }
    }
}

// Ce que les vues peuvent demander a la fenetre
struct NotchActions {
    var open: (NotchTab?) -> Void
    var settings: () -> Void
}

struct ClosedView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var music: MusicCenter
    @ObservedObject var countdown: Countdown

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                left.frame(width: model.sideWidth, height: model.notch.height)
                Color.clear.frame(width: model.notch.width, height: model.notch.height)
                right.frame(width: model.sideWidth, height: model.notch.height)
            }
            if model.live == .track {
                Text(music.artist.isEmpty ? music.title : "\(music.title) · \(music.artist)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                    .padding(.horizontal, 18)
                    .frame(height: 22)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    @ViewBuilder private var left: some View {
        switch model.live {
        case .idle:
            EmptyView()
        case .notice(let notice):
            HStack(spacing: 6) {
                Image(systemName: notice.icon).foregroundStyle(notice.tint)
                Text(notice.text).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.leading, 12)
        case .timer:
            Image(systemName: countdown.running ? "timer" : "pause.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.orange)
        case .music, .track:
            Artwork(music: music, side: model.notch.height - 12, radius: 5)
        }
    }

    @ViewBuilder private var right: some View {
        switch model.live {
        case .idle:
            EmptyView()
        case .notice(let notice):
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                if let level = notice.level {
                    LevelBar(level: level, tint: notice.tint).frame(width: 74, height: 5)
                } else {
                    Text(notice.value).lineLimit(1).monospacedDigit()
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(notice.tint)
            .padding(.trailing, 14)
        case .timer:
            Text(countdown.text)
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.orange)
        case .music, .track:
            Equalizer(playing: music.playing, tint: music.tint).frame(width: 18, height: 13)
        }
    }
}

struct LevelBar: View {
    let level: Double
    let tint: Color

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2))
                Capsule().fill(tint).frame(width: space.size.width * CGFloat(min(1, max(0, level))))
            }
        }
        .animation(.easeOut(duration: 0.12), value: level)
    }
}

struct Equalizer: View {
    let playing: Bool
    let tint: Color
    private static let speeds: [Double] = [5.1, 7.3, 6.2, 8.4]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: !playing)) { context in
            bars(context.date.timeIntervalSinceReferenceDate)
        }
    }

    private func bars(_ time: Double) -> some View {
        GeometryReader { space in
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<4, id: \.self) { index in
                    Capsule()
                        .fill(tint)
                        .frame(height: height(index, time, space.size.height))
                }
            }
            .frame(width: space.size.width, height: space.size.height)
        }
    }

    private func height(_ index: Int, _ time: Double, _ full: CGFloat) -> CGFloat {
        guard playing else { return 3 }
        let wave = sin(time * Equalizer.speeds[index] + Double(index) * 1.7)
        return 3 + (full - 3) * CGFloat((wave + 1) / 2)
    }
}

struct Artwork: View {
    @ObservedObject var music: MusicCenter
    let side: CGFloat
    let radius: CGFloat

    var body: some View {
        ZStack {
            if let image = music.artwork {
                Image(nsImage: image).resizable().scaledToFill()
            } else if let icon = music.appIcon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Color.white.opacity(0.1)
                Image(systemName: "music.note")
                    .font(.system(size: side * 0.4))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

// MARK: - Encoche ouverte
struct OpenView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var power: PowerCenter
    let actions: NotchActions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                tabs
                Spacer(minLength: model.notch.width)
                status
            }
            .padding(.horizontal, 16)
            .frame(height: model.notch.height)
            page
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(.white)
    }

    private var tabs: some View {
        HStack(spacing: 4) {
            ForEach(NotchTab.allCases) { tab in
                Button { model.tab = tab } label: {
                    Image(systemName: tab.icon)
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 32, height: 22)
                        .foregroundStyle(.white.opacity(model.tab == tab ? 1 : 0.5))
                        .background(Capsule().fill(Color.white.opacity(model.tab == tab ? 0.16 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tab.title)
                .accessibilityLabel(tab.title)
            }
        }
    }

    private var status: some View {
        HStack(spacing: 10) {
            if let level = power.level {
                HStack(spacing: 4) {
                    Text("\(level) %").monospacedDigit()
                    Image(systemName: power.icon)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
            }
            Button(action: actions.settings) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Réglages")
            .accessibilityLabel("Réglages")
        }
    }

    @ViewBuilder private var page: some View {
        switch model.tab {
        case .home: HomePage(model: model)
        case .files: FilesPage(shelf: model.shelf)
        case .timer: TimerPage(countdown: model.countdown)
        case .mirror: MirrorPage(camera: model.camera)
        }
    }
}

struct HomePage: View {
    let model: NotchModel

    var body: some View {
        HStack(spacing: 18) {
            MusicPanel(music: model.music).frame(maxWidth: .infinity)
            Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1)
            DayPanel(agenda: model.agenda, weather: model.weather, prefs: model.prefs).frame(width: 210)
        }
    }
}

struct MusicPanel: View {
    @ObservedObject var music: MusicCenter

    var body: some View {
        HStack(spacing: 14) {
            Button { music.openSource() } label: { Artwork(music: music, side: 96, radius: 12) }
                .buttonStyle(.plain)
                .accessibilityLabel("Ouvrir l'app de musique")
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(music.hasTrack ? music.title : "Rien en lecture")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(music.hasTrack ? music.artist : "Lance une musique ou une vidéo")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
                if music.duration > 0 { ProgressRow(music: music) }
                controls
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
    }

    private var controls: some View {
        HStack(spacing: 18) {
            button("backward.fill", 14, "Précédent") { music.previous() }
            button(music.playing ? "pause.fill" : "play.fill", 20, music.playing ? "Pause" : "Lecture") { music.toggle() }
            button("forward.fill", 14, "Suivant") { music.next() }
        }
        .frame(maxWidth: .infinity)
        .opacity(music.hasTrack ? 1 : 0.35)
        .disabled(!music.hasTrack)
    }

    private func button(_ icon: String, _ size: CGFloat, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size))
                .frame(width: 30, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct ProgressRow: View {
    @ObservedObject var music: MusicCenter

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 1)) { context in
            row(music.dragged ?? music.position(at: context.date))
        }
    }

    private func row(_ position: Double) -> some View {
        HStack(spacing: 6) {
            Text(clock(position)).frame(width: 32, alignment: .leading)
            GeometryReader { space in
                LevelBar(level: position / max(music.duration, 1), tint: music.tint)
                    .frame(height: 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in music.dragged = seconds(value.location.x, space.size.width) }
                        .onEnded { value in
                            music.seek(to: seconds(value.location.x, space.size.width))
                            music.dragged = nil
                        })
            }
            .frame(height: 12)
            Text(clock(music.duration)).frame(width: 32, alignment: .trailing)
        }
        .font(.system(size: 9, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(.white.opacity(0.6))
    }

    private func seconds(_ x: CGFloat, _ width: CGFloat) -> Double {
        let part = Double(min(1, max(0, x / max(width, 1))))
        return part * music.duration
    }

    private func clock(_ value: Double) -> String {
        let total = Int(value)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct DayPanel: View {
    @ObservedObject var agenda: Agenda
    @ObservedObject var weather: Weather
    @ObservedObject var prefs: Prefs

    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "EEEE d MMMM"
        return formatter
    }()

    private var today: String {
        let text = DayPanel.day.string(from: Date())
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(today)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                if let degrees = weather.degrees {
                    HStack(spacing: 5) {
                        Image(systemName: weather.icon).symbolRenderingMode(.multicolor)
                        Text("\(Int(degrees.rounded()))° · \(prefs.city)").lineLimit(1)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.7))
                }
            }
            events
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private var events: some View {
        if agenda.status == .fullAccess {
            if agenda.events.isEmpty {
                Text("Rien de prévu d'ici demain soir")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
            } else {
                ForEach(agenda.events) { event in line(event) }
            }
        } else if agenda.status == .notDetermined {
            Button("Afficher mon calendrier") { agenda.ask() }
                .buttonStyle(PillStyle())
        } else {
            Text("Calendrier non autorisé dans Réglages Système > Confidentialité")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.5))
        }
    }

    private func line(_ event: AgendaEvent) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(event.color).frame(width: 3, height: 14)
            Text(event.title).lineLimit(1)
            Spacer(minLength: 4)
            Text(event.when).foregroundStyle(.white.opacity(0.55)).fixedSize()
        }
        .font(.system(size: 11))
    }
}

struct PillStyle: ButtonStyle {
    var tint: Color = .white

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(tint.opacity(configuration.isPressed ? 0.3 : 0.15)))
            .contentShape(Capsule())
    }
}

struct FilesPage: View {
    @ObservedObject var shelf: Shelf

    var body: some View {
        HStack(spacing: 12) {
            airDrop
            if shelf.items.isEmpty { empty } else { list }
        }
    }

    private var airDrop: some View {
        Button { Share.airDrop(shelf.items.map { $0.url }) } label: {
            VStack(spacing: 6) {
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 22, weight: .medium))
                Text("AirDrop").font(.system(size: 11, weight: .semibold))
                Text(shelf.items.isEmpty ? "Dépose ici" : "Tout envoyer")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .foregroundStyle(Color(red: 0.4, green: 0.7, blue: 1))
            .frame(width: 104)
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.blue.opacity(shelf.overAirDrop ? 0.4 : 0.18)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onDrop(of: [UTType.fileURL], isTargeted: $shelf.overAirDrop) { providers in
            Shelf.read(providers) { urls in
                DispatchQueue.main.async { Share.airDrop(urls) }
            }
            return true
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "tray.and.arrow.down").font(.system(size: 20))
            Text("Glisse des fichiers ici pour les garder sous la main").font(.system(size: 11))
        }
        .foregroundStyle(.white.opacity(0.5))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.white.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(shelf.items) { item in tile(item) }
                }
            }
            HStack {
                Text(shelf.items.count == 1 ? "1 fichier" : "\(shelf.items.count) fichiers")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                Button("Vider") { shelf.clear() }.buttonStyle(PillStyle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func tile(_ item: ShelfItem) -> some View {
        VStack(spacing: 4) {
            Image(nsImage: shelf.icon(item))
                .resizable()
                .scaledToFit()
                .frame(width: 56, height: 56)
            Text(item.url.lastPathComponent)
                .font(.system(size: 10))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(width: 78)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { NSWorkspace.shared.open(item.url) }
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
        .help("Double-clic pour ouvrir, ou glisse-le où tu veux")
        .contextMenu {
            Button("Ouvrir") { NSWorkspace.shared.open(item.url) }
            Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Button("Envoyer par AirDrop") { Share.airDrop([item.url]) }
            Divider()
            Button("Retirer de l'encoche") { shelf.remove(item) }
        }
    }
}

struct TimerPage: View {
    @ObservedObject var countdown: Countdown
    private static let choices = [5, 10, 25, 45, 60]

    var body: some View {
        HStack(spacing: 26) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 7)
                Circle()
                    .trim(from: 0, to: CGFloat(countdown.progress))
                    .stroke(Color.orange, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(countdown.text).font(.system(size: 24, weight: .semibold)).monospacedDigit()
            }
            .frame(width: 116, height: 116)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    ForEach(TimerPage.choices, id: \.self) { minutes in
                        Button("\(minutes) min") { countdown.choose(minutes) }
                            .buttonStyle(PillStyle(tint: countdown.total == Double(minutes * 60) ? .orange : .white))
                    }
                }
                HStack(spacing: 8) {
                    Button(countdown.running ? "Pause" : "Démarrer") { countdown.toggle() }
                        .buttonStyle(PillStyle(tint: .orange))
                    if countdown.isActive {
                        Button("Remettre à zéro") { countdown.reset() }.buttonStyle(PillStyle())
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Miroir
final class CameraView: NSView {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "mynotch.camera")
    private var preview: AVCaptureVideoPreviewLayer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        self.layer?.addSublayer(layer)
        preview = layer
    }

    required init?(coder: NSCoder) { fatalError("non utilise") }

    override func layout() {
        super.layout()
        preview?.frame = bounds
    }

    func start() {
        let session = self.session
        queue.async { [weak self] in
            if session.inputs.isEmpty, let camera = AVCaptureDevice.default(for: .video),
               let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) {
                session.addInput(input)
            }
            session.startRunning()
            DispatchQueue.main.async {
                guard let connection = self?.preview?.connection, connection.isVideoMirroringSupported else { return }
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = true
            }
        }
    }

    func stop() {
        let session = self.session
        queue.async { session.stopRunning() }
    }
}

struct CameraPreview: NSViewRepresentable {
    func makeNSView(context: Context) -> CameraView {
        let view = CameraView(frame: .zero)
        view.start()
        return view
    }
    func updateNSView(_ view: CameraView, context: Context) {}
    static func dismantleNSView(_ view: CameraView, coordinator: ()) { view.stop() }
}

final class CameraAccess: ObservableObject {
    @Published var status = AVCaptureDevice.authorizationStatus(for: .video)

    func ask() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
            DispatchQueue.main.async { self?.status = AVCaptureDevice.authorizationStatus(for: .video) }
        }
    }
}

struct MirrorPage: View {
    @ObservedObject var camera: CameraAccess

    var body: some View {
        ZStack {
            if camera.status == .authorized {
                CameraPreview()
                    .frame(width: 250)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else if camera.status == .notDetermined {
                Button("Activer la caméra") { camera.ask() }.buttonStyle(PillStyle())
            } else {
                Text("Caméra non autorisée dans Réglages Système > Confidentialité et sécurité")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Fenetre de reglages
// Pas de @State dans ce fichier : il demande Xcode complet avec les outils Apple recents
final class SettingsState: ObservableObject {
    @Published var login = SMAppService.mainApp.status == .enabled
    @Published var city = ""
    @Published var cityMessage = ""
}

struct SettingsView: View {
    @ObservedObject var prefs: Prefs
    let weather: Weather
    @ObservedObject var state: SettingsState

    var body: some View {
        Form {
            Section("Encoche") {
                Toggle("Ouvrir au passage de la souris", isOn: $prefs.openOnHover)
                Toggle("Petite vibration du trackpad à l'ouverture", isOn: $prefs.haptics)
                Toggle("Afficher aussi sur un écran sans encoche", isOn: $prefs.plainScreens)
            }
            Section("Ce qui s'affiche") {
                Toggle("Musique en cours", isOn: $prefs.liveMusic)
                Toggle("Titre à chaque nouveau morceau", isOn: $prefs.announceTrack)
                Toggle("Chercher la pochette en ligne (Apple Music)", isOn: $prefs.onlineArtwork)
                Toggle("Volume", isOn: $prefs.showVolume)
                Toggle("Batterie : branchement et niveau faible", isOn: $prefs.showBattery)
                Toggle("Changement de casque ou d'enceinte", isOn: $prefs.showAudioDevice)
            }
            Section {
                Toggle("Remplacer les affichages volume et luminosité d'Apple", isOn: $prefs.replaceHUD)
            } footer: {
                Text("Demande l'autorisation Accessibilité, pour recevoir ces touches à la place du Mac.")
            }
            Section("Météo") {
                HStack {
                    TextField("Ville", text: $state.city, prompt: Text(prefs.city)).onSubmit { search() }
                    Button("Valider") { search() }
                }
                if !state.cityMessage.isEmpty { Text(state.cityMessage).foregroundStyle(.secondary) }
            }
            Section("App") {
                Toggle("Ouvrir au démarrage du Mac", isOn: $state.login)
                Toggle("Mises à jour automatiques", isOn: $prefs.autoUpdate)
                HStack {
                    Text("Version \(Updater.build)")
                    Spacer()
                    Button("Rechercher une mise à jour") { Updater.check(manual: true) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 620)
        .onChange(of: state.login) { _, wanted in setLogin(wanted) }
    }

    private func setLogin(_ wanted: Bool) {
        let enabled = SMAppService.mainApp.status == .enabled
        guard wanted != enabled else { return }
        do {
            if wanted { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("MyNotch : ouverture au demarrage : \(error)")
        }
        state.login = SMAppService.mainApp.status == .enabled
    }

    private func search() {
        let name = state.city.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        weather.find(name, prefs) { found in
            state.cityMessage = found ? "Météo réglée sur \(prefs.city)." : "Ville introuvable."
            if found { state.city = "" }
        }
    }
}

// MARK: - Mises a jour depuis le GitHub de Tom
enum Updater {
    static let source = "https://raw.githubusercontent.com/Maradantom/mynotch/main/installer-mynotch.sh"
    static var build: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0 }

    static func check(manual: Bool) {
        guard let url = URL(string: source) else { return }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let script = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            DispatchQueue.main.async { handle(script, status: status, manual: manual) }
        }.resume()
    }

    private static func handle(_ script: String, status: Int, manual: Bool) {
        // Fichier complet uniquement : debut, numero de version et marque de fin
        let line = script.components(separatedBy: "\n").first { $0.hasPrefix("BUILD=") } ?? ""
        guard status == 200, script.hasPrefix("#!/bin/bash"),
              script.contains("\n# FIN-MYNOTCH\n"),
              let latest = Int(line.dropFirst(6)) else {
            if manual { say("Impossible de vérifier les mises à jour pour le moment.") }
            return
        }
        guard latest > build else {
            if manual { say("MyNotch est à jour (version \(build)).") }
            return
        }
        // Une version qui n'a pas pu s'installer n'est pas retentee en boucle
        let store = UserDefaults.standard
        if !manual && store.integer(forKey: "triedBuild") == latest { return }
        store.set(latest, forKey: "triedBuild")
        install(script, latest)
        if manual { say("La version \(latest) s'installe. MyNotch va redémarrer tout seul.") }
    }

    private static func install(_ script: String, _ latest: Int) {
        let file = NSTemporaryDirectory() + "mynotch-\(latest).sh"
        let log = NSHomeDirectory() + "/Library/Logs/MyNotch.log"
        do {
            try script.write(toFile: file, atomically: true, encoding: .utf8)
            // Groupe de processus a part : l'installation survit a la fermeture de MyNotch
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", "set -m; nohup /bin/bash \"$1\" > \"$2\" 2>&1 < /dev/null &", "mynotch", file, log]
            try process.run()
        } catch {
            NSLog("MyNotch : mise a jour impossible : \(error)")
        }
    }

    private static func say(_ text: String) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = text
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}

// MARK: - Fenetre
final class NotchHostingView: NSHostingView<RootView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    // Sinon macOS repousse la fenetre sous la barre des menus
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let prefs = Prefs()
    private lazy var model = NotchModel(prefs: prefs)
    private let keys = MediaKeys()
    private var panel: NotchPanel?
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var monitors: [Any] = []
    private var openWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?
    private var dragCount = 0
    private var draggingFile = false
    private var screenFrame = NSRect.zero
    private var keysPrompted = false
    private var waitingForMouse = false
    private var placedPlain = true

    func applicationDidFinishLaunching(_ notification: Notification) {
        makePanel()
        makeStatusItem()
        connect()
        watchMouse()
        NotificationCenter.default.addObserver(self, selector: #selector(place), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // Une fois par heure : mises a jour. Toutes les 3 s : autorisation des touches si elle manque.
        Timer.scheduledTimer(timeInterval: 3600, target: self, selector: #selector(hourly), userInfo: nil, repeats: true)
        Timer.scheduledTimer(timeInterval: 3, target: self, selector: #selector(syncKeys), userInfo: nil, repeats: true)
        syncKeys()
        hourly()
        model.show(Notice(icon: "sparkles", text: "MyNotch", value: "Prêt"), seconds: 3)
    }

    func applicationWillTerminate(_ notification: Notification) {
        keys.stop()
        model.music.stop()
    }

    @objc private func hourly() {
        model.weather.refresh(prefs)
        if prefs.autoUpdate { Updater.check(manual: false) }
    }

    @objc private func syncKeys() {
        if prefs.plainScreens != placedPlain { place() }
        if prefs.replaceHUD {
            if !keys.active {
                keys.start(prompt: !keysPrompted)
                keysPrompted = true
            }
        } else {
            keys.stop()
            keysPrompted = false
        }
    }

    // MARK: Liens entre les donnees et l'affichage
    private func connect() {
        let model = self.model
        let prefs = self.prefs
        model.music.onTrackChange = { model.announceTrack() }
        // L'etat ferme depend de ces objets : on previent le modele principal
        model.music.onChange = { model.objectWillChange.send() }
        model.countdown.onChange = { model.objectWillChange.send() }
        model.countdown.onFinish = {
            NSSound(named: "Glass")?.play()
            model.show(Notice(icon: "bell.fill", text: "Minuteur", value: "Terminé", tint: .orange), seconds: 6)
        }
        model.power.onPlug = { plugged, level in
            guard prefs.showBattery else { return }
            let icon = plugged ? "bolt.fill" : "battery.75percent"
            model.show(Notice(icon: icon, text: plugged ? "Branché" : "Débranché", value: "\(level) %", tint: plugged ? .green : .white))
        }
        model.power.onLow = { level in
            guard prefs.showBattery else { return }
            model.show(Notice(icon: "battery.25percent", text: "Batterie", value: "\(level) %", tint: .red), seconds: 5)
        }
        model.sound.onVolume = { volume, muted in
            guard prefs.showVolume || prefs.replaceHUD else { return }
            let icon = muted || volume == 0 ? "speaker.slash.fill" : (volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill")
            model.show(Notice(icon: icon, text: muted ? "Muet" : "Volume", level: muted ? 0 : Double(volume)), seconds: 1.4)
        }
        model.sound.onDevice = { name, bluetooth in
            guard prefs.showAudioDevice else { return }
            let isAirPods = name.lowercased().contains("airpods")
            let icon = isAirPods ? "airpodspro" : (bluetooth ? "headphones" : "hifispeaker.fill")
            model.show(Notice(icon: icon, text: name, value: "Connecté"), seconds: 3)
        }
        keys.onKey = { code in
            let step: Float = 1.0 / 16.0
            switch code {
            case 0: return model.sound.change(by: step)
            case 1: return model.sound.change(by: -step)
            case 7: return model.sound.toggleMute()
            default:
                guard let value = Brightness.change(by: code == 2 ? step : -step) else { return false }
                model.show(Notice(icon: "sun.max.fill", text: "Luminosité", level: Double(value)), seconds: 1.4)
                return true
            }
        }
        model.music.start()
        model.power.start()
        model.sound.start()
    }

    // MARK: Fenetre
    private func makePanel() {
        let window = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovable = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.acceptsMouseMovedEvents = true
        window.ignoresMouseEvents = true
        let actions = NotchActions(open: { [weak self] tab in self?.open(tab) },
                                   settings: { [weak self] in self?.showSettings() })
        let view = NotchHostingView(rootView: RootView(model: model, actions: actions))
        view.sizingOptions = []
        view.safeAreaRegions = []
        window.contentView = view
        panel = window
        place()
    }

    @objc private func place() {
        guard let panel = panel else { return }
        placedPlain = prefs.plainScreens
        let real = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
        guard let screen = real ?? (prefs.plainScreens ? NSScreen.screens.first : nil) else {
            screenFrame = .zero
            panel.orderOut(nil)
            return
        }
        screenFrame = screen.frame
        model.hasRealNotch = real != nil
        if real != nil {
            let left = screen.auxiliaryTopLeftArea?.width ?? 0
            let right = screen.auxiliaryTopRightArea?.width ?? 0
            let width = left > 0 && right > 0 ? screen.frame.width - left - right : 190
            model.notch = CGSize(width: width, height: screen.safeAreaInsets.top)
        } else {
            let bar = screen.frame.maxY - screen.visibleFrame.maxY
            model.notch = CGSize(width: 170, height: max(24, min(bar, 34)))
        }
        let width = NotchModel.openWidth + 80
        let height = model.notch.height + NotchModel.openContent + 60
        panel.setFrame(NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height), display: true)
        panel.orderFrontRegardless()
    }

    // MARK: Souris
    private func watchMouse() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            DispatchQueue.main.async { self?.mouse(type) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            DispatchQueue.main.async { self?.mouse(type) }
            return event
        }) { monitors.append(local) }
    }

    // Zone visible de l'encoche, a l'ecran
    private func area(margin: CGFloat) -> NSRect {
        let size = model.size
        return NSRect(x: screenFrame.midX - size.width / 2 - margin, y: screenFrame.maxY - size.height - margin,
                      width: size.width + margin * 2, height: size.height + margin + 4)
    }

    private func mouse(_ type: NSEvent.EventType) {
        guard let panel = panel, screenFrame != .zero else { return }
        let point = NSEvent.mouseLocation
        let board = NSPasteboard(name: .drag)
        switch type {
        case .leftMouseDown:
            dragCount = board.changeCount
            draggingFile = false
        case .leftMouseDragged:
            if !draggingFile, board.changeCount != dragCount, board.types?.contains(.fileURL) == true { draggingFile = true }
            if draggingFile, !model.isOpen, area(margin: 60).contains(point) { open(.files) }
        case .leftMouseUp:
            draggingFile = false
        default:
            break
        }
        let inside = area(margin: model.isOpen ? 10 : 0).contains(point)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        if inside {
            waitingForMouse = false
            closeWork?.cancel()
            closeWork = nil
            if !model.isOpen {
                if !model.hovering { model.hovering = true }
                if prefs.openOnHover, NSEvent.pressedMouseButtons == 0 { scheduleOpen() }
            }
        } else {
            openWork?.cancel()
            openWork = nil
            if model.hovering { model.hovering = false }
            if waitingForMouse && type != .leftMouseDown { return }
            if model.isOpen, closeWork == nil, draggingFile || waitingForMouse || NSEvent.pressedMouseButtons == 0 { scheduleClose() }
        }
    }

    private func scheduleOpen() {
        guard openWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.openWork = nil
            self?.open(nil)
        }
        openWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    private func scheduleClose() {
        let work = DispatchWorkItem { [weak self] in
            self?.closeWork = nil
            self?.close()
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func open(_ tab: NotchTab?) {
        openWork?.cancel()
        openWork = nil
        if let tab = tab { model.tab = tab }
        guard !model.isOpen else { return }
        model.shelf.refresh()
        model.agenda.refresh()
        model.weather.refresh(prefs)
        model.hovering = false
        model.isOpen = true
        panel?.ignoresMouseEvents = false
        if prefs.haptics { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    }

    private func close() {
        waitingForMouse = false
        model.isOpen = false
        // La camera ne se rallume jamais toute seule a l'ouverture suivante
        if model.tab == .mirror { model.tab = .home }
        panel?.ignoresMouseEvents = true
    }

    // MARK: Barre des menus
    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "macbook", accessibilityDescription: "MyNotch")
        let menu = NSMenu()
        menu.addItem(withTitle: "Ouvrir l'encoche", action: #selector(openFromMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Réglages…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Rechercher une mise à jour", action: #selector(checkUpdate), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quitter MyNotch", action: #selector(quit), keyEquivalent: "q").target = self
        item.menu = menu
        statusItem = item
    }

    @objc private func openFromMenu() {
        waitingForMouse = true
        open(nil)
    }
    @objc private func checkUpdate() { Updater.check(manual: true) }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func showSettings() {
        close()
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: SettingsView(prefs: prefs, weather: model.weather, state: SettingsState()))
            let window = NSWindow(contentViewController: controller)
            window.title = "Réglages de MyNotch"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

@main
struct MyNotchMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
SWIFT

cat > "$NEW/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>MyNotch</string>
  <key>CFBundleExecutable</key><string>MyNotch</string>
  <key>CFBundleIconFile</key><string>MyNotch</string>
  <key>CFBundleIdentifier</key><string>local.mynotch.app</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>fr</string>
  <key>CFBundleLocalizations</key><array><string>fr</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSCameraUsageDescription</key><string>Pour le miroir dans l'encoche. Rien n'est enregistré.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Pour afficher tes prochains événements dans l'encoche.</string>
</dict>
</plist>
PLIST

/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$NEW/Contents/Info.plist"

mkdir -p "$NEW/Contents/Resources"
base64 -D > "$NEW/Contents/Resources/MyNotch.icns" <<'ICONE'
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
IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIi
IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIi
IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIi
IqLSE043gFyN7w8i75NON4DciR185RI2j8LynrA+h4i8Q1oeB76WNv/GJKECsWOvDGKEzfqc/N8D
3ydEnjTaBGC4jRTGjl1NA4FcK/A1EwAi9Y0nAcgU+JoUwo5dDdYgb30cNgl4y9rZc6oC/tOFpi/O
GIHZiRRaEmlUJzIIJVIIRJPSl0hJkUpnhKbriPanRUayLyByC00TCPl0mUmnYRqa9OlaJuBDIqCj
36ejz6ehW9cyh3SZfCWTTr3Qm0g8+auHtr86iuCf/731kZ2AxzEB8C5roLf7ekjQv/T0k9qmtfiv
yMjgqr6MPr8rKluORmUwDV34/X5omu70ayKiMstk0ujv74ch0rIhqMXqQjgQNtJbkIlv3Hkk8af7
n9hxcIRKQMayMRnwKCYA3iIsQV4rEPw1AOIdF568PKiH3hyFufJIb2b60ajmDwSDEEIb9f9QygxS
qRSklEilUrmfSaTT6TK+TCIqhq7rECLbnRuGASFE7rG4z3o8FsOksOxvDIudQSQ3JxKxX/3kwW1P
FqgCZCzfp5kMeAsTAG+wC/gnJABnzm6qPfXk1nf1C//lh6Ni7uE+EfD7AwX/qJQS/f1xxONx9Pcn
EI/HkUj0I5FIIplMIpVKIZPJTOgLJaLS0TQNpmnCMAz4fCb8/gD8fj/8fh8CgQD8/sBg4mCnvz+O
kJ5Mt1VhZ5WeuPuF7Ye+tXHH4S5LEiBzwZ+VAY9hAuBe1jN63S7wrzt1WvPctoaPtyf1y3cfE5NM
v/0ZvpQSfX296O3tQzQaRSwWQywWY4AnqmCapiEYDCIYDCIUCiESCSMcjtgmBVJmkOyPYVoNDtf7
UnfvOHDg6w8+c/CwTeDP5FUE8pMBchkmAO4jLMHeGvj1+a214bNPm/GvnUnzmt3HRLPhC57wgZUy
g56eHhw71o3e3h709UUZ7IloRJqmIRwOIRKpQk1NNaqqqk44qZBSItkfxYwaHKwzU7/763M7v/ba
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
6j7fV985dQogIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIi
IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIi
IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIi
IiIiIiIiIiIiIiIiIiIiIiIiIqLSE043gFyN7w8i75NON4DciR185RI2j8LynrA+h4i8Q1oeB76W
Nv/GJKECsWOvDGKEzfqc/N8D3ydEnjTaBGC4jRTGjl1NA4FcK/A1EwAi9Y0nAcgU+JoUwo5dDdYg
b30cNgl4y9rZc6oC/tOFpi/OGIHZiRRaEmlUJzIIJVIIRJPSl0hJkUpnhKbriPanRUayLyByC00T
CPl0mUmnYRqa9OlaJuBDIqCj36ejz6ehW9cyh3SZfCWTTr3Qm0g8+auHtr86iuCf/731kZ2AxzEB
8C5roLf7ekjQv/T0k9qmtfivyMjgqr6MPr8rKluORmUwDV34/X5omu70ayKiMstk0ujv74ch0rIh
qMXqQjgQNtJbkIlv3Hkk8af7n9hxcIRKQMayMRnwKCYA3iIsQV4rEPw1AOIdF568PKiH3hyFufJI
b2b60ajmDwSDEEIb9f9QygxSqRSklEilUrmfSaTT6TK+TCIqhq7rECLbnRuGASFE7rG4z3o8FsOk
sOxvDIudQSQ3JxKxX/3kwW1PFqgCZCzfp5kMeAsTAG+wC/gnJABnzm6qPfXk1nf1C//lh6Ni7uE+
EfD7AwX/qJQS/f1xxONx9PcnEI/HkUj0I5FIIplMIpVKIZPJTOgLJaLS0TQNpmnCMAz4fCb8/gD8
fj/8fh8CgQD8/sBg4mCnvz+OkJ5Mt1VhZ5WeuPuF7Ye+tXHH4S5LEiBzwZ+VAY9hAuBe1jN63S7w
rzt1WvPctoaPtyf1y3cfE5NMv/0ZvpQSfX296O3tQzQaRSwWQywWY4AnqmCapiEYDCIYDCIUCiES
CSMcjtgmBVJmkOyPYVoNDtf7UnfvOHDg6w8+c/CwTeDP5FUE8pMBchkmAO4jLMHeGvj1+a214bNP
m/GvnUnzmt3HRLPhC57wgZUyg56eHhw71o3e3h709UUZ7IloRJqmIRwOIRKpQk1NNaqqqk44qZBS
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
fbtyv13gH2kCIM/6y4QJwMSwBvnhKgCF7iVglwSMuypARDQO1rN9aRnvt7u8bzRn/1zOdwLwLG5i
yGG2zAg/y9j8Ddg8gskAEU0Aa6BPFzjDH+46fruV/Lii3wRjwJh4Ypgzf63Az6wrCNpNEsz/WuT9
v4iIxst6QmI9SSlU7rdLDIYbDmDgn0AMEM7RRij75/+bsEkGhrtiwG4DjzcRjUJ+dXGkyqX1uv50
gUQgbZMUMPA7jAHBedZEoND3dlUAu7UDhksC7JIBvgeIKpfdkOJIW6HFfOzO/gsF/wzH+Z3Hzt89
7AJ8fiVgpCqAtRIwXDKAYb6GzfuC7xMi77GeVUvL19agD5tgD5tgbxf0Cy3tW2g4gIHfBdixu481
0BeqAljP/O0uGRzuqoHRJADDvT/43iFyj+FK6HYThkdKAIYb47f+bKCEbz3ztwv+LPW7CDtx97IG
+NHMARiuCjCa4YH8/zeYABB5xlgTgNFcnVTo7H+kSkDa8lxyGXbi3jBc2b/Ys/+xzA+we5/wvUPk
HnYBttAlw6MZ5x/p7H80CYBk4Hc3duLeIiyBfrwJgGb5u0wAiLxprAkACqxFMtzZf6GJgGkGfW9h
J+5ddsmANQkoFPwLzQdgAkDkTeNJAOzK/qOZC8AzfY9jJ64Ga3Af7kqAQgsGMQEg8q5SJAB2ScBw
cwEY9D2Onbia7IJ9oWEAMAEg8rxSJQDDBX4GfMWwE68Mo534V8zVAHzvELnHaBIAjDL4W59DimIn
XrnszvKZABB503gSgEK/T4pjJ07D4ToARN4wXABncCciIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIi
IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIi
IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIqJh/H+D
RWj4eB7arQAAAABJRU5ErkJggg==
ICONE

echo "Compilation en cours..."
if ! xcrun swiftc -O -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
  "$TMP/MyNotch.swift" -o "$NEW/Contents/MacOS/MyNotch"; then
  echo "La compilation a echoue. Copie les lignes ci-dessus et envoie-les a Claude."
  exit 1
fi
# Identite stable d'une version a l'autre, pour que macOS garde les autorisations
codesign --force --sign - --identifier local.mynotch.app \
  --requirements '=designated => identifier "local.mynotch.app"' "$NEW"

pkill -x MyNotch 2>/dev/null && sleep 1 || true
rm -rf "$APP"
mv "$NEW" "$APP"
touch "$APP"
open "$APP"
echo "C'est bon, MyNotch est lance."
# FIN-MYNOTCH
