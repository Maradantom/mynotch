#!/bin/bash
# MyNotch : compile et installe une encoche interactive pour Mac.
# Installe uniquement dans ~/Applications/MyNotch.app
# Desinstaller : quitter MyNotch puis mettre ce fichier .app a la corbeille.
set -euo pipefail
BUILD=8
VERSION=1.4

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
import Carbon.HIToolbox
import AudioToolbox
import Combine
import CoreAudio
import CoreImage
import CoreMediaIO
import EventKit
import IOBluetooth
import IOKit.ps
import QuickLookThumbnailing
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Apparence
struct Look: Codable, Equatable {
    var scale = 1.0          // taille de l'encoche ouverte
    var openRadius = 26.0    // arrondis du bas, ouverte
    var flare = 12.0         // courbe qui rejoint le haut de l'ecran
    var closedWidth = 0.0    // ajustements de l'encoche fermee
    var closedHeight = 0.0
    var closedRadius = 10.0
    var border = 0.0
    var borderOpacity = 0.5
    var borderFromMusic = false
    var borderWhenClosed = true
    var red = 1.0
    var green = 1.0
    var blue = 1.0
    var shadow = true
    var opacity = 1.0        // fond de l'encoche ouverte
    var liquid = 0.0         // 0 : flou simple, 1 : verre liquide
    var fillRed = 0.0
    var fillGreen = 0.0
    var fillBlue = 0.0
    var fillWhenClosed = false

    var fill: Color { Color(.sRGB, red: fillRed, green: fillGreen, blue: fillBlue, opacity: 1) }
    // Fond clair : les textes passent en noir
    var isLight: Bool { opacity > 0.3 && 0.299 * fillRed + 0.587 * fillGreen + 0.114 * fillBlue > 0.6 }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }

    static func load() -> Look {
        guard let data = UserDefaults.standard.data(forKey: "look"),
              let look = try? JSONDecoder().decode(Look.self, from: data) else { return Look() }
        return look
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: "look") }
    }

    // Vrai si seuls des reglages de l'encoche fermee ont change
    func sameOpenLook(as other: Look) -> Bool {
        var copy = other
        copy.closedWidth = closedWidth
        copy.closedHeight = closedHeight
        copy.closedRadius = closedRadius
        copy.borderWhenClosed = borderWhenClosed
        copy.fillWhenClosed = fillWhenClosed
        return copy == self
    }
}

// Un reglage ajoute plus tard ne doit pas effacer les autres
extension Look {
    init(from decoder: Decoder) throws {
        self.init()
        let box = try decoder.container(keyedBy: CodingKeys.self)
        scale = try box.decodeIfPresent(Double.self, forKey: .scale) ?? scale
        openRadius = try box.decodeIfPresent(Double.self, forKey: .openRadius) ?? openRadius
        flare = try box.decodeIfPresent(Double.self, forKey: .flare) ?? flare
        closedWidth = try box.decodeIfPresent(Double.self, forKey: .closedWidth) ?? closedWidth
        closedHeight = try box.decodeIfPresent(Double.self, forKey: .closedHeight) ?? closedHeight
        closedRadius = try box.decodeIfPresent(Double.self, forKey: .closedRadius) ?? closedRadius
        border = try box.decodeIfPresent(Double.self, forKey: .border) ?? border
        borderOpacity = try box.decodeIfPresent(Double.self, forKey: .borderOpacity) ?? borderOpacity
        borderFromMusic = try box.decodeIfPresent(Bool.self, forKey: .borderFromMusic) ?? borderFromMusic
        borderWhenClosed = try box.decodeIfPresent(Bool.self, forKey: .borderWhenClosed) ?? borderWhenClosed
        red = try box.decodeIfPresent(Double.self, forKey: .red) ?? red
        green = try box.decodeIfPresent(Double.self, forKey: .green) ?? green
        blue = try box.decodeIfPresent(Double.self, forKey: .blue) ?? blue
        shadow = try box.decodeIfPresent(Bool.self, forKey: .shadow) ?? shadow
        opacity = try box.decodeIfPresent(Double.self, forKey: .opacity) ?? opacity
        liquid = try box.decodeIfPresent(Double.self, forKey: .liquid) ?? liquid
        fillRed = try box.decodeIfPresent(Double.self, forKey: .fillRed) ?? fillRed
        fillGreen = try box.decodeIfPresent(Double.self, forKey: .fillGreen) ?? fillGreen
        fillBlue = try box.decodeIfPresent(Double.self, forKey: .fillBlue) ?? fillBlue
        fillWhenClosed = try box.decodeIfPresent(Bool.self, forKey: .fillWhenClosed) ?? fillWhenClosed
    }
}

// Colonne de droite de l'accueil
enum SideWidget: String, CaseIterable, Identifiable {
    case day, month, reminders, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .day: return "Journée et événements"
        case .month: return "Calendrier du mois"
        case .reminders: return "Rappels"
        case .none: return "Rien"
        }
    }
}

// MARK: - Reglages
final class Prefs: ObservableObject {
    static let store = UserDefaults.standard

    private static func flag(_ key: String, _ fallback: Bool) -> Bool {
        store.object(forKey: key) == nil ? fallback : store.bool(forKey: key)
    }

    @Published var look = Look.load() { didSet { look.save() } }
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
    @Published var gestures = Prefs.flag("gestures", true) { didSet { Prefs.store.set(gestures, forKey: "gestures") } }
    @Published var hotKey = Prefs.flag("hotKey", true) { didSet { Prefs.store.set(hotKey, forKey: "hotKey") } }
    @Published var showUnlock = Prefs.flag("showUnlock", true) { didSet { Prefs.store.set(showUnlock, forKey: "showUnlock") } }
    @Published var showDownloads = Prefs.flag("showDownloads", false) { didSet { Prefs.store.set(showDownloads, forKey: "showDownloads") } }
    @Published var hiddenTabs: Set<String> = Set(Prefs.store.stringArray(forKey: "hiddenTabs") ?? []) { didSet { Prefs.store.set(Array(hiddenTabs), forKey: "hiddenTabs") } }
    @Published var closeOutside = Prefs.flag("closeOutside", false) { didSet { Prefs.store.set(closeOutside, forKey: "closeOutside") } }
    @Published var showBluetooth = Prefs.flag("showBluetooth", false) { didSet { Prefs.store.set(showBluetooth, forKey: "showBluetooth") } }
    @Published var showPrivacy = Prefs.flag("showPrivacy", true) { didSet { Prefs.store.set(showPrivacy, forKey: "showPrivacy") } }
    @Published var showEvents = Prefs.flag("showEvents", true) { didSet { Prefs.store.set(showEvents, forKey: "showEvents") } }
    @Published var hideBanner = Prefs.flag("hideBanner", true) { didSet { Prefs.store.set(hideBanner, forKey: "hideBanner") } }
    @Published var showNotifications = Prefs.flag("showNotifications", true) { didSet { Prefs.store.set(showNotifications, forKey: "showNotifications") } }
    @Published var openDelay: Double = Prefs.store.object(forKey: "openDelay") as? Double ?? 0.18 { didSet { Prefs.store.set(openDelay, forKey: "openDelay") } }
    @Published var sideWidget = SideWidget(rawValue: Prefs.store.string(forKey: "sideWidget") ?? "") ?? .day { didSet { Prefs.store.set(sideWidget.rawValue, forKey: "sideWidget") } }
    @Published var tabOrder: [String] = Prefs.store.stringArray(forKey: "tabOrder") ?? [] { didSet { Prefs.store.set(tabOrder, forKey: "tabOrder") } }
    @Published var autoUpdate = Prefs.flag("autoUpdate", true) { didSet { Prefs.store.set(autoUpdate, forKey: "autoUpdate") } }
    @Published var city: String = Prefs.store.string(forKey: "city") ?? "Lyon" { didSet { Prefs.store.set(city, forKey: "city") } }
    @Published var latitude: Double = Prefs.store.object(forKey: "latitude") as? Double ?? 45.76 { didSet { Prefs.store.set(latitude, forKey: "latitude") } }
    @Published var longitude: Double = Prefs.store.object(forKey: "longitude") as? Double ?? 4.84 { didSet { Prefs.store.set(longitude, forKey: "longitude") } }
}

// MARK: - Etats de l'encoche
enum NotchTab: String, CaseIterable, Identifiable {
    case home, files, clipboard, notes, apps, timer, weather, tools, mirror
    var id: String { rawValue }

    static func visible(_ prefs: Prefs) -> [NotchTab] {
        ordered(prefs).filter { $0 == .home || !prefs.hiddenTabs.contains($0.rawValue) }
    }

    // Ordre choisi, puis les onglets ajoutes depuis
    static func ordered(_ prefs: Prefs) -> [NotchTab] {
        let chosen = prefs.tabOrder.compactMap { NotchTab(rawValue: $0) }.filter { bar.contains($0) }
        return chosen + bar.filter { !chosen.contains($0) }
    }

    // Le miroir s'ouvre depuis les outils
    static let bar: [NotchTab] = [.home, .files, .clipboard, .notes, .apps, .timer, .weather, .tools]

    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .files: return "tray.fill"
        case .clipboard: return "doc.on.clipboard.fill"
        case .notes: return "note.text"
        case .apps: return "square.stack.3d.up.fill"
        case .weather: return "cloud.sun.fill"
        case .tools: return "square.grid.2x2.fill"
        case .timer: return "timer"
        case .mirror: return "web.camera.fill"
        }
    }

    var title: String {
        switch self {
        case .home: return "Accueil"
        case .files: return "Fichiers"
        case .clipboard: return "Presse-papiers"
        case .notes: return "Notes et rappels"
        case .apps: return "Apps et sites"
        case .weather: return "Météo"
        case .tools: return "Outils"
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
    var detail: String = ""
    var image: NSImage? = nil
}

// Apercu force pendant les reglages
enum PreviewMode { case open, closed }

enum LiveState: Equatable {
    case idle
    case notice(Notice)
    case timer
    case music
    case track
    case waiting    // alertes repliees, en attente d'une reponse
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
    let clipboard = Clipboard()
    let notes = Notes()
    let awake = Awake()
    let stats = SystemStats()
    let shortcuts = AppleShortcuts()
    let launcher = Launcher()
    let inbox = Inbox()
    lazy var routes = AudioRoutes(sound: sound)

    @Published var preview: PreviewMode?
    @Published var isOpen = false
    @Published var hovering = false
    @Published var tab: NotchTab = .home
    @Published var notice: Notice?
    @Published var showingTrack = false
    @Published var notch = CGSize(width: 190, height: 32)
    @Published var hasRealNotch = true

    static let baseWidth: CGFloat = 660
    static let openContent: CGFloat = 148
    static let maxScale: CGFloat = 1.5

    var scale: CGFloat { min(NotchModel.maxScale, max(0.8, CGFloat(prefs.look.scale))) }

    // Assez large pour que les onglets ne passent jamais sous l'encoche
    var openWidth: CGFloat {
        let tabs = CGFloat(NotchTab.visible(prefs).count) * 30 + 20
        return max(NotchModel.baseWidth * scale, notch.width + max(tabs, 130) * 2)
    }

    // Marges mesurees depuis la bordure
    var margin: CGFloat { Design.margin + CGFloat(prefs.look.border) }
    var innerRadius: CGFloat { max(4, CGFloat(prefs.look.openRadius) / scale - margin) }
    var barHeight: CGFloat { notch.height + CGFloat(prefs.look.closedHeight) }
    var closedInset: CGFloat { Design.closedMargin + (prefs.look.borderWhenClosed ? CGFloat(prefs.look.border) : 0) }
    var closedArt: CGFloat { max(10, barHeight - Design.closedMargin - closedInset) }
    var closedArtRadius: CGFloat { max(3, CGFloat(prefs.look.closedRadius) - closedInset) }

    var openSize: CGSize { CGSize(width: openWidth, height: notch.height + NotchModel.openContent * scale) }

    private var noticeWork: DispatchWorkItem?
    private var trackWork: DispatchWorkItem?

    init(prefs: Prefs) { self.prefs = prefs }

    var live: LiveState {
        if let notice = notice { return .notice(notice) }
        if !inbox.messages.isEmpty && !inbox.expanded { return .waiting }
        if countdown.isActive { return .timer }
        if prefs.liveMusic && music.hasTrack && music.playing {
            return showingTrack ? .track : .music
        }
        // Encoche fermee en cours de reglage : on montre un exemple
        return preview == .closed ? .music : .idle
    }

    // Largeur ajoutee de chaque cote de l'encoche quand elle est fermee
    var sideWidth: CGFloat {
        switch live {
        case .idle: return 0
        case .notice: return 112
        case .timer: return 60
        case .music, .track, .waiting: return closedInset + closedArt + Design.closedMargin
        }
    }

    var size: CGSize {
        if isOpen {
            return openSize
        }
        var width = notch.width + CGFloat(prefs.look.closedWidth) + sideWidth * 2
        var height = barHeight
        if live == .track { height += 28 }
        if case .notice(let notice) = live, !notice.detail.isEmpty { height += 28 }
        if hovering { width += 8; height += 4 }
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
    private var covers: [String: (NSImage, Color)] = [:]
    private var spotifyTracks: [String: String] = [:]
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
        else { sentArt = ''; }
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
            // Sans « deliverImmediately », macOS garde ces annonces jusqu'a ce que MyNotch soit l'app active
            center.addObserver(self, selector: #selector(playerChanged(_:)), name: Notification.Name(name), object: nil,
                               suspensionBehavior: .deliverImmediately)
        }
    }

    @objc private func playerChanged(_ note: Notification) {
        let info = note.userInfo ?? [:]
        let name = note.name.rawValue
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            // L'identifiant Spotify donne la bonne pochette a coup sur
            if let id = info["Track ID"] as? String, id.hasPrefix("spotify:track:"), let song = info["Name"] as? String {
                self.spotifyTracks[song] = id
                if self.spotifyTracks.count > 100 { self.spotifyTracks = [song: id] }
            }
            self.fallback(info, name)
            if self.artwork == nil, self.hasTrack { self.findArtwork() }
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
        if let image = image { setArtwork(image, color, for: key) }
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

    private var key: String { title + "|" + artist }

    private func setArtwork(_ image: NSImage, _ color: Color?, for wanted: String) {
        if covers.count > 60 { covers.removeAll() }
        covers[wanted] = (image, color ?? .white)
        guard wanted == key else { return }
        artwork = image
        tint = color ?? .white
    }

    // macOS ne transmet pas toujours la pochette. Dans l'ordre : deja vue, Spotify, Apple Music, Deezer.
    private func findArtwork(attempt: Int = 0) {
        let wanted = key
        if let known = covers[wanted] {
            artwork = known.0
            tint = known.1
            return
        }
        guard UserDefaults.standard.object(forKey: "onlineArtwork") as? Bool ?? true else { return }
        let song = title
        let singer = artist
        var sources: [(@escaping (String?) -> Void) -> Void] = []
        if let id = spotifyTracks[song] { sources.append { MusicCenter.spotify(id, $0) } }
        if !singer.isEmpty {
            sources.append { MusicCenter.apple(song, singer, $0) }
            sources.append { MusicCenter.deezer(song, singer, $0) }
        }
        tryNext(sources, wanted)
        // Reseau lent ou annonce en retard : deux nouveaux essais
        if attempt < 2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + (attempt == 0 ? 4 : 12)) { [weak self] in
                guard let self = self, self.key == wanted, self.artwork == nil else { return }
                self.findArtwork(attempt: attempt + 1)
            }
        }
    }

    private func tryNext(_ sources: [(@escaping (String?) -> Void) -> Void], _ wanted: String) {
        guard let source = sources.first else { return }
        let rest = Array(sources.dropFirst())
        source { [weak self] address in
            guard let address = address, let url = URL(string: address), url.scheme == "https" else {
                DispatchQueue.main.async { self?.tryNext(rest, wanted) }
                return
            }
            URLSession.shared.dataTask(with: url) { bytes, _, _ in
                let image = bytes.flatMap { NSImage(data: $0) }
                let color = image.flatMap { MusicCenter.averageColor($0) }
                DispatchQueue.main.async {
                    guard let self = self, self.key == wanted, self.artwork == nil else { return }
                    if let image = image { self.setArtwork(image, color, for: wanted) } else { self.tryNext(rest, wanted) }
                }
            }.resume()
        }
    }

    private static func fetch(_ address: String, _ query: [String: String], _ done: @escaping ([String: Any]?) -> Void) {
        var parts = URLComponents(string: address)
        parts?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts?.url else { done(nil); return }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            done(data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        }.resume()
    }

    private static func spotify(_ id: String, _ done: @escaping (String?) -> Void) {
        fetch("https://open.spotify.com/oembed", ["url": id]) { done($0?["thumbnail_url"] as? String) }
    }

    // Titre et artiste doivent correspondre, pour ne pas afficher une mauvaise pochette
    private static func apple(_ title: String, _ artist: String, _ done: @escaping (String?) -> Void) {
        fetch("https://itunes.apple.com/search", ["term": "\(artist) \(title)", "media": "music", "entity": "song", "country": "FR", "limit": "8"]) { json in
            let songs = json?["results"] as? [[String: Any]] ?? []
            let song = songs.first { matches($0["trackName"] as? String ?? "", title) && matches($0["artistName"] as? String ?? "", artist) }
            done((song?["artworkUrl100"] as? String)?.replacingOccurrences(of: "100x100", with: "400x400"))
        }
    }

    private static func deezer(_ title: String, _ artist: String, _ done: @escaping (String?) -> Void) {
        fetch("https://api.deezer.com/search", ["q": "\(artist) \(title)", "limit": "8"]) { json in
            let songs = json?["data"] as? [[String: Any]] ?? []
            let song = songs.first {
                let singer = ($0["artist"] as? [String: Any])?["name"] as? String ?? ""
                return matches($0["title"] as? String ?? "", title) && matches(singer, artist)
            }
            done((song?["album"] as? [String: Any])?["cover_big"] as? String)
        }
    }

    private static func matches(_ first: String, _ second: String) -> Bool {
        func clean(_ text: String) -> String {
            let plain = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
            // Ignore ce qui suit une parenthese ou un tiret : (feat. X), - Remastered
            // et les artistes invites : A, B ou A feat. B
            var short = plain
            for mark in [" (", " [", " - ", " feat", " ft.", ", ", " & ", " x "] { short = short.components(separatedBy: mark)[0] }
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
    @Published var message: String?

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

    func zip(_ list: [ShelfItem]) {
        message = "Compression…"
        FileActions.zip(list.map { $0.url }) { [weak self] url in self?.finish(url) }
    }

    func convert(_ item: ShelfItem, _ format: String, _ kind: String) {
        message = "Conversion…"
        FileActions.convert(item.url, format, kind) { [weak self] url in self?.finish(url) }
    }

    // Le resultat est cree a cote de l'original et ajoute dans l'encoche
    private func finish(_ url: URL?) {
        if let url = url { add(url) }
        message = url == nil ? "Ça n'a pas marché" : "C'est prêt"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.message = nil }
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

    static func menu(_ urls: [URL]) {
        guard !urls.isEmpty, let view = NSApp.windows.first(where: { $0 is NotchPanel })?.contentView else { return }
        let picker = NSSharingServicePicker(items: urls)
        let y = view.isFlipped ? view.bounds.height - 90 : 90
        picker.show(relativeTo: NSRect(x: view.bounds.midX, y: y, width: 1, height: 1), of: view, preferredEdge: .minY)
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

    // Ajoute ou retire des minutes, meme pendant le decompte
    func adjust(_ minutes: Int) {
        let step = Double(minutes) * 60
        guard remaining + step >= 60 else { return }
        remaining += step
        total = max(remaining, total + step)
        end = end.addingTimeInterval(step)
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
    let start: Date
    let link: URL?
}

final class Agenda: ObservableObject {
    @Published var events: [AgendaEvent] = []
    @Published var status = EKEventStore.authorizationStatus(for: .event)
    private let store = EKEventStore()
    private var soon: [(String, String, Date)] = []
    private var announced = Set<String>()
    var onSoon: ((String, Int) -> Void)?

    // Appele regulierement : previent une fois, cinq minutes avant
    func checkSoon() {
        for (id, title, start) in soon {
            let left = start.timeIntervalSinceNow
            let key = id + "\(start.timeIntervalSince1970)"
            guard left > 0, left <= 300, !announced.contains(key) else { continue }
            announced.insert(key)
            onSoon?(title, max(1, Int((left / 60).rounded())))
            return
        }
    }

    private static func link(_ event: EKEvent) -> URL? {
        let text = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }.joined(separator: " ")
        guard let finder = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let services = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "whereby.com"]
        return finder.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { $0.url }.first { url in
            guard let host = url.host?.lowercased() else { return false }
            return services.contains { host == $0 || host.hasSuffix("." + $0) }
        }
    }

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
        soon = found.filter { !$0.isAllDay }.prefix(10).map { ($0.eventIdentifier ?? "", $0.title ?? "Événement", $0.startDate) }
        for event in found.prefix(3) {
            let begin: Date = event.startDate
            let day = calendar.isDate(begin, inSameDayAs: now) || begin < now ? "" : "Demain "
            let hour = event.isAllDay ? "Journée" : hours.string(from: begin)
            let color = Color(cgColor: event.calendar.cgColor)
            list.append(AgendaEvent(id: "\(event.eventIdentifier ?? "")\(begin.timeIntervalSince1970)",
                                    title: event.title ?? "Sans titre", when: day + hour, color: color, start: begin, link: Agenda.link(event)))
        }
        events = list
    }
}

// MARK: - Meteo (Open-Meteo)
struct WeatherSlot: Identifiable {
    let id: String
    let title: String
    let code: Int
    let value: String
}

final class Weather: ObservableObject {
    @Published var degrees: Double?
    @Published var hours: [WeatherSlot] = []
    @Published var days: [WeatherSlot] = []
    @Published var code = 3
    private var last = Date.distantPast

    var icon: String { Weather.icon(code) }

    static func icon(_ code: Int) -> String {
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

    var label: String {
        switch code {
        case 0: return "Ciel dégagé"
        case 1, 2: return "Peu nuageux"
        case 45, 48: return "Brouillard"
        case 51...57: return "Bruine"
        case 61...67, 80...82: return "Pluie"
        case 71...77, 85, 86: return "Neige"
        case 95...99: return "Orage"
        default: return "Couvert"
        }
    }

    private static func readHours(_ json: [String: Any], now: String) -> [WeatherSlot] {
        guard let block = json["hourly"] as? [String: Any], let times = block["time"] as? [String],
              let values = block["temperature_2m"] as? [Double], let codes = block["weather_code"] as? [Int] else { return [] }
        // Les heures sont au format 2026-12-27T14:00 : l'ordre alphabetique est l'ordre du temps
        let first = times.firstIndex { $0 > now } ?? 0
        return (0..<7).compactMap { step in
            let index = first + step
            guard index < times.count, index < values.count, index < codes.count else { return nil }
            return WeatherSlot(id: times[index], title: "\(times[index].suffix(5).prefix(2)) h", code: codes[index],
                               value: "\(Int(values[index].rounded()))°")
        }
    }

    private static func readDays(_ json: [String: Any]) -> [WeatherSlot] {
        guard let block = json["daily"] as? [String: Any], let times = block["time"] as? [String],
              let highs = block["temperature_2m_max"] as? [Double], let lows = block["temperature_2m_min"] as? [Double],
              let codes = block["weather_code"] as? [Int] else { return [] }
        let reader = DateFormatter()
        reader.locale = Locale(identifier: "en_US_POSIX")
        reader.dateFormat = "yyyy-MM-dd"
        let writer = DateFormatter()
        writer.locale = Locale(identifier: "fr_FR")
        writer.dateFormat = "EEE"
        let count = min(times.count, highs.count, lows.count, codes.count)
        return (0..<count).map { index in
            let day = reader.date(from: times[index]).map { writer.string(from: $0) } ?? ""
            return WeatherSlot(id: times[index], title: index == 0 ? "Auj." : day, code: codes[index],
                               value: "\(Int(highs[index].rounded()))° / \(Int(lows[index].rounded()))°")
        }
    }

    func refresh(_ prefs: Prefs, force: Bool = false) {
        guard force || Date().timeIntervalSince(last) > 900 else { return }
        last = Date()
        let latitude = prefs.latitude
        let address = "https://api.open-meteo.com/v1/forecast?latitude=\(latitude)&longitude=\(prefs.longitude)&current=temperature_2m,weather_code&hourly=temperature_2m,weather_code&daily=weather_code,temperature_2m_max,temperature_2m_min&forecast_days=6&timezone=auto"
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
            let nextHours = Weather.readHours(json, now: current["time"] as? String ?? "")
            let nextDays = Weather.readDays(json)
            DispatchQueue.main.async {
                guard prefs.latitude == latitude else { return }
                self?.degrees = value
                self?.code = newCode
                self?.hours = nextHours
                self?.days = nextDays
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

    func outputs() -> [AudioOutput] {
        var target = SoundCenter.address(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
        var size = UInt32(0)
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &target, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &target, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { id in
            var streams = SoundCenter.address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput)
            var length = UInt32(0)
            return AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &length) == noErr && length > 0
        }.map { AudioOutput(id: $0, name: name($0), selected: $0 == device) }
    }

    func select(_ id: AudioDeviceID) {
        var target = SoundCenter.defaultAddress
        var value = id
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &target, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &value)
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

// MARK: - Presse-papiers
struct ClipItem: Identifiable, Equatable {
    let id = UUID()
    var text: String?
    var image: NSImage?

    static func == (first: ClipItem, second: ClipItem) -> Bool { first.id == second.id }
}

// L'historique reste en memoire : rien n'est ecrit sur le disque, et les mots de passe sont ignores
final class Clipboard: ObservableObject {
    @Published var items: [ClipItem] = []
    @Published var copied: UUID?
    @Published var enabled = UserDefaults.standard.bool(forKey: "clipboard") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "clipboard")
            if enabled { start() } else { stop() }
        }
    }
    private var count = NSPasteboard.general.changeCount
    private var timer: Timer?

    func start() {
        guard enabled, timer == nil else { return }
        count = NSPasteboard.general.changeCount
        let ticker = Timer(timeInterval: 0.8, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.check() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        items = []
    }

    private func check() {
        let board = NSPasteboard.general
        guard board.changeCount != count else { return }
        count = board.changeCount
        let types = (board.types ?? []).map { $0.rawValue }
        let secret = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword"]
        guard !types.contains(where: { secret.contains($0) }) else { return }
        if let text = board.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.removeAll { $0.text == text }
            items.insert(ClipItem(text: text, image: nil), at: 0)
        } else if types.contains(NSPasteboard.PasteboardType.png.rawValue) || types.contains(NSPasteboard.PasteboardType.tiff.rawValue),
                  let image = NSImage(pasteboard: board) {
            items.insert(ClipItem(text: nil, image: image), at: 0)
        }
        if items.count > 20 { items.removeLast(items.count - 20) }
    }

    func copy(_ item: ClipItem) {
        let board = NSPasteboard.general
        board.clearContents()
        if let text = item.text { board.setString(text, forType: .string) }
        if let image = item.image { board.writeObjects([image]) }
        count = board.changeCount
        copied = item.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            if self?.copied == item.id { self?.copied = nil }
        }
    }

    func remove(_ item: ClipItem) { items.removeAll { $0 == item } }
}

// MARK: - Notes et rappels
struct Todo: Identifiable {
    let id: String
    let title: String
    let reminder: EKReminder
}

final class Notes: ObservableObject {
    @Published var text = UserDefaults.standard.string(forKey: "note") ?? "" {
        didSet { UserDefaults.standard.set(text, forKey: "note") }
    }
    @Published var todos: [Todo] = []
    @Published var status = EKEventStore.authorizationStatus(for: .reminder)
    private let store = EKEventStore()

    func ask() {
        store.requestFullAccessToReminders { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    func refresh() {
        status = EKEventStore.authorizationStatus(for: .reminder)
        guard status == .fullAccess else { return }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        store.fetchReminders(matching: predicate) { [weak self] found in
            let list = (found ?? []).sorted { Notes.due($0) < Notes.due($1) }.prefix(12)
                .map { Todo(id: $0.calendarItemIdentifier, title: $0.title ?? "Sans titre", reminder: $0) }
            DispatchQueue.main.async { self?.todos = Array(list) }
        }
    }

    private static func due(_ reminder: EKReminder) -> Date {
        reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) } ?? .distantFuture
    }

    func complete(_ todo: Todo) {
        todo.reminder.isCompleted = true
        do {
            try store.save(todo.reminder, commit: true)
            todos.removeAll { $0.id == todo.id }
        } catch {
            todo.reminder.isCompleted = false
            NSLog("MyNotch : rappel non enregistre : \(error)")
        }
    }
}

// MARK: - Garder le Mac eveille
final class Awake: ObservableObject {
    @Published var active = false
    private var token: NSObjectProtocol?

    func toggle() {
        if let current = token {
            ProcessInfo.processInfo.endActivity(current)
            token = nil
        } else {
            token = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled],
                                                          reason: "MyNotch garde le Mac eveille")
        }
        active = token != nil
    }
}

// MARK: - Etat du Mac
final class SystemStats: ObservableObject {
    @Published var cpu: Double = 0
    @Published var memory: Double = 0
    @Published var disk: Double = 0
    @Published var diskFree = ""
    private var timer: Timer?
    private var lastBusy: Double = 0
    private var lastTotal: Double = 0

    // Mesure seulement quand la page est affichee
    func start() {
        guard timer == nil else { return }
        update()
        let ticker = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.update() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func update() {
        readProcessor()
        readMemory()
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        if let values = try? home.resourceValues(forKeys: keys), let total = values.volumeTotalCapacity,
           let free = values.volumeAvailableCapacityForImportantUsage, total > 0 {
            disk = 1 - Double(free) / Double(total)
            diskFree = "\(Int(Double(free) / 1_000_000_000)) Go libres"
        }
    }

    private func readProcessor() {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { raw in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, raw, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        let user = Double(info.cpu_ticks.0)
        let system = Double(info.cpu_ticks.1)
        let idle = Double(info.cpu_ticks.2)
        let nice = Double(info.cpu_ticks.3)
        let busy = user + system + nice
        let total = busy + idle
        if lastTotal > 0, total > lastTotal { cpu = max(0, min(1, (busy - lastBusy) / (total - lastTotal))) }
        lastBusy = busy
        lastTotal = total
    }

    private func readMemory() {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { raw in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, raw, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        let pages = Double(info.active_count) + Double(info.wire_count) + Double(info.compressor_page_count)
        let used = pages * Double(getpagesize())
        memory = min(1, used / Double(ProcessInfo.processInfo.physicalMemory))
    }
}

// MARK: - Raccourcis de l'app Raccourcis
final class AppleShortcuts: ObservableObject {
    @Published var names: [String] = []
    @Published var running: String?

    func refresh() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["list"]
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let list = (String(data: data, encoding: .utf8) ?? "").components(separatedBy: "\n").filter { !$0.isEmpty }
            DispatchQueue.main.async { self?.names = list }
        }
    }

    func run(_ name: String) {
        guard running == nil else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        process.arguments = ["run", name]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.running = nil }
        }
        do {
            try process.run()
            running = name
        } catch {
            NSLog("MyNotch : raccourci impossible : \(error)")
        }
    }
}

// MARK: - Telechargements
final class Downloads {
    private var source: DispatchSourceFileSystemObject?
    private var known = Set<String>()
    private let folder = NSHomeDirectory() + "/Downloads"
    var onFinish: ((URL) -> Void)?

    var active: Bool { source != nil }

    func start() {
        guard source == nil else { return }
        let descriptor = open(folder, O_EVTONLY)
        guard descriptor >= 0 else { return }
        known = Set(list())
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        watcher.setEventHandler { [weak self] in self?.changed() }
        watcher.setCancelHandler { Darwin.close(descriptor) }
        watcher.resume()
        source = watcher
    }

    func stop() {
        source?.cancel()
        source = nil
    }

    // Les fichiers en cours portent une extension provisoire selon le navigateur
    private func list() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.filter { name in
            !name.hasPrefix(".") && ![".crdownload", ".download", ".part", ".opdownload"].contains { name.hasSuffix($0) }
        }
    }

    private func changed() {
        let now = Set(list())
        let fresh = now.subtracting(known)
        known = now
        guard let name = fresh.sorted().first else { return }
        onFinish?(URL(fileURLWithPath: folder + "/" + name))
    }
}

// MARK: - Raccourci clavier global (controle + option + N)
final class HotKey {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var onPress: (() -> Void)?

    func start() {
        guard key == nil else { return }
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let callback: EventHandlerUPP = { _, _, pointer in
                guard let pointer = pointer else { return noErr }
                let hotKey = Unmanaged<HotKey>.fromOpaque(pointer).takeUnretainedValue()
                DispatchQueue.main.async { hotKey.onPress?() }
                return noErr
            }
            InstallEventHandler(GetApplicationEventTarget(), callback, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x4D594E54), id: 1)
        RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &key)
    }

    func stop() {
        if let key = key { UnregisterEventHotKey(key) }
        key = nil
    }
}

// MARK: - Outils en ligne de commande d'Apple
enum Tool {
    static func run(_ path: String, _ arguments: [String], _ done: @escaping (Bool) -> Void = { _ in }) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { finished in
            let success = finished.terminationStatus == 0
            DispatchQueue.main.async { done(success) }
        }
        do { try process.run() } catch {
            NSLog("MyNotch : \(path) : \(error)")
            DispatchQueue.main.async { done(false) }
        }
    }
}

// MARK: - Actions sur les fichiers
enum FileActions {
    static let formats = [("JPEG", "jpeg", "jpg"), ("PNG", "png", "png"), ("HEIC", "heic", "heic"), ("PDF", "pdf", "pdf")]

    static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }

    // Ne remplace jamais un fichier existant
    static func free(_ folder: URL, _ name: String, _ kind: String) -> URL {
        var url = folder.appendingPathComponent("\(name).\(kind)")
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(number).\(kind)")
            number += 1
        }
        return url
    }

    static func zip(_ urls: [URL], _ done: @escaping (URL?) -> Void) {
        guard let first = urls.first else { return }
        let folder = first.deletingLastPathComponent()
        if urls.count == 1 {
            let target = free(folder, first.deletingPathExtension().lastPathComponent, "zip")
            Tool.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", first.path, target.path]) { done($0 ? target : nil) }
            return
        }
        let target = free(folder, "Archive", "zip")
        DispatchQueue.global(qos: .userInitiated).async {
            let files = FileManager.default
            let temporary = files.temporaryDirectory.appendingPathComponent("mynotch-" + UUID().uuidString)
            do {
                try files.createDirectory(at: temporary, withIntermediateDirectories: true)
                for url in urls {
                    let base = url.deletingPathExtension().lastPathComponent
                    var copy = temporary.appendingPathComponent(url.lastPathComponent)
                    if files.fileExists(atPath: copy.path) { copy = free(temporary, base, url.pathExtension) }
                    try files.copyItem(at: url, to: copy)
                }
            } catch {
                try? files.removeItem(at: temporary)
                DispatchQueue.main.async { done(nil) }
                return
            }
            Tool.run("/usr/bin/ditto", ["-c", "-k", temporary.path, target.path]) { success in
                try? files.removeItem(at: temporary)
                done(success ? target : nil)
            }
        }
    }

    static func convert(_ url: URL, _ format: String, _ kind: String, _ done: @escaping (URL?) -> Void) {
        let target = free(url.deletingLastPathComponent(), url.deletingPathExtension().lastPathComponent, kind)
        Tool.run("/usr/bin/sips", ["-s", "format", format, url.path, "--out", target.path]) { success in
            done(success && FileManager.default.fileExists(atPath: target.path) ? target : nil)
        }
    }

    static func preview(_ url: URL) { Tool.run("/usr/bin/qlmanage", ["-p", url.path]) }
}

// MARK: - Sorties audio
struct AudioOutput: Identifiable {
    let id: AudioDeviceID
    let name: String
    let selected: Bool
}

final class AudioRoutes: ObservableObject {
    @Published var outputs: [AudioOutput] = []
    @Published var volume: Double?
    private let sound: SoundCenter

    init(sound: SoundCenter) { self.sound = sound }

    func refresh() {
        outputs = sound.outputs()
        volume = sound.volume().map { Double($0) }
    }

    func select(_ output: AudioOutput) {
        sound.select(output.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refresh() }
    }

    func set(_ value: Double) {
        guard let current = sound.volume() else { return }
        if sound.change(by: Float(value) - current) { volume = value }
    }
}

// MARK: - Apps et sites favoris
struct RunningApp: Identifiable {
    let id: pid_t
    let name: String
    let icon: NSImage
    let active: Bool
}

final class Launcher: ObservableObject {
    @Published var favorites = UserDefaults.standard.stringArray(forKey: "favorites") ?? [] {
        didSet { UserDefaults.standard.set(favorites, forKey: "favorites") }
    }
    @Published var running: [RunningApp] = []

    func refresh() {
        running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .map { RunningApp(id: $0.processIdentifier, name: $0.localizedName ?? "App",
                              icon: $0.icon ?? NSWorkspace.shared.icon(for: .application), active: $0.isActive) }
    }

    static func isSite(_ item: String) -> Bool { item.hasPrefix("http") }

    static func title(_ item: String) -> String {
        if isSite(item) { return URL(string: item)?.host?.replacingOccurrences(of: "www.", with: "") ?? item }
        return FileManager.default.displayName(atPath: item).replacingOccurrences(of: ".app", with: "")
    }

    func add(_ item: String) {
        if !favorites.contains(item) { favorites.append(item) }
    }

    func remove(_ item: String) { favorites.removeAll { $0 == item } }

    func open(_ item: String) {
        if Launcher.isSite(item) {
            if let url = URL(string: item) { NSWorkspace.shared.open(url) }
        } else {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: item), configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        }
    }

    func activate(_ app: RunningApp) {
        guard let url = NSRunningApplication(processIdentifier: app.id)?.bundleURL else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    func quit(_ app: RunningApp) {
        NSRunningApplication(processIdentifier: app.id)?.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refresh() }
    }
}

// MARK: - Appareils Bluetooth
final class BluetoothWatch: NSObject {
    private var token: IOBluetoothUserNotification?
    private var began = Date()
    var onChange: ((String, Bool, Int?) -> Void)?

    var active: Bool { token != nil }

    func start() {
        guard token == nil else { return }
        began = Date()
        token = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(connected(_:device:)))
    }

    func stop() {
        token?.unregister()
        token = nil
    }

    @objc private func connected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        device.register(forDisconnectNotification: self, selector: #selector(disconnected(_:device:)))
        // macOS annonce d'abord les appareils deja connectes
        guard Date().timeIntervalSince(began) > 4 else { return }
        let name = device.name ?? "Bluetooth"
        let level = battery(device)
        DispatchQueue.main.async { [weak self] in self?.onChange?(name, true, level) }
    }

    @objc private func disconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        note.unregister()
        guard active else { return }
        let name = device.name ?? "Bluetooth"
        DispatchQueue.main.async { [weak self] in self?.onChange?(name, false, nil) }
    }

    private func battery(_ device: IOBluetoothDevice) -> Int? {
        for key in ["batteryPercentSingle", "batteryPercentCombined", "batteryPercentLeft"] where device.responds(to: NSSelectorFromString(key)) {
            if let value = device.value(forKey: key) as? Int, value > 0, value <= 100 { return value }
        }
        return nil
    }
}

// MARK: - Micro et camera utilises
final class PrivacyWatch {
    private var microphone = false
    private var camera = false
    private var ready = false
    var onUse: ((Bool) -> Void)?

    func check() {
        let newMicrophone = PrivacyWatch.microphoneInUse()
        let newCamera = PrivacyWatch.cameraInUse()
        if ready {
            if newCamera && !camera { onUse?(true) } else if newMicrophone && !microphone { onUse?(false) }
        }
        microphone = newMicrophone
        camera = newCamera
        ready = true
    }

    private static func microphoneInUse() -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr, device != 0 else { return false }
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        address.mScope = kAudioDevicePropertyScopeInput
        var value = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr && value != 0
    }

    private static func cameraInUse() -> Bool {
        var address = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size = UInt32(0)
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, &size) == 0, size > 0 else { return false }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used = UInt32(0)
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, size, &used, &devices) == 0 else { return false }
        address.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
        for device in devices {
            var value = UInt32(0)
            let length = UInt32(MemoryLayout<UInt32>.size)
            if CMIOObjectGetPropertyData(device, &address, 0, nil, length, &used, &value) == 0, value != 0 { return true }
        }
        return false
    }
}

// MARK: - Notifications des apps dans l'encoche
// macOS ne les partage pas : MyNotch lit la banniere d'Apple avec l'autorisation Accessibilite,
// la sort de l'ecran et la remplace par sa propre carte. Rien n'est enregistre.
struct Message: Identifiable {
    struct Action: Identifiable {
        let id: String
        let label: String
    }

    let id: String
    let app: String
    let title: String
    let body: String
    let icon: NSImage?
    let bundle: URL?
    let element: AXUIElement
    let actions: [Action]
    let close: String?
    let stays: Bool
    let date = Date()
}

final class Inbox: ObservableObject {
    @Published var messages: [Message] = []
    @Published var expanded = false
    @Published var trusted = AXIsProcessTrusted()
    var hovering = false
    var cardHeight: CGFloat = 80
    var hidesBanner = true
    var onChange: (() -> Void)?

    private var observer: AXObserver?
    private var application: AXUIElement?
    private var process: pid_t = 0
    private var pending = false
    private var timer: Timer?
    private var moved: AXUIElement?
    private var origin = CGPoint.zero
    private var seen: [String: Date] = [:]
    private var shownUntil = Date.distantPast
    private var lastState = ""
    private var poll: Timer?
    private var watched: AXUIElement?

    // MARK: Observation
    func sync(_ wanted: Bool, hide: Bool, prompt: Bool) {
        hidesBanner = hide
        let allowed = AXIsProcessTrusted()
        if allowed != trusted { trusted = allowed }
        let state = "voulu \(wanted), autorise \(allowed), centre \(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").count), ecoute \(observer != nil), cartes \(messages.count)"
        if state != lastState { lastState = state; NSLog("MyNotch notifications : %@", state) }
        let current = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first?.processIdentifier ?? 0
        if !wanted || !allowed || current != process { stop() }
        guard wanted else { return }
        guard allowed else {
            if prompt { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
            return
        }
        guard observer == nil, current != 0 else { return }
        let callback: AXObserverCallback = { _, _, _, pointer in
            guard let pointer = pointer else { return }
            Unmanaged<Inbox>.fromOpaque(pointer).takeUnretainedValue().changed()
        }
        var created: AXObserver?
        guard AXObserverCreate(current, callback, &created) == .success, let made = created else { return }
        let target = AXUIElementCreateApplication(current)
        // Une app bloquee ne doit pas figer l'encoche
        AXUIElementSetMessagingTimeout(target, 0.5)
        let context = Unmanaged.passUnretained(self).toOpaque()
        for name in ["AXWindowCreated", "AXCreated", "AXLayoutChanged", "AXUIElementDestroyed"] {
            AXObserverAddNotification(made, target, name as CFString, context)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .commonModes)
        observer = made
        application = target
        process = current
        // macOS ne previent pas quand la fenetre existait deja : verification legere en plus
        let ticker = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.scan() }
        }
        ticker.tolerance = 0.1
        RunLoop.main.add(ticker, forMode: .common)
        poll = ticker
        scan()
    }

    func stop() {
        restore()
        if let observer = observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        observer = nil
        application = nil
        process = 0
        poll?.invalidate()
        poll = nil
        watched = nil
        timer?.invalidate()
        timer = nil
        if !messages.isEmpty { messages = []; expanded = false; onChange?() }
    }

    private func changed() {
        guard !pending else { return }
        pending = true
        // Tres court : la banniere doit partir avant d'etre visible
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            self?.pending = false
            self?.scan()
        }
    }

    // MARK: Lecture
    private func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] { value(element, "AXChildren") as? [AXUIElement] ?? [] }

    private func point(_ element: AXUIElement) -> CGPoint? {
        guard let raw = value(element, "AXPosition"), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var result = CGPoint.zero
        return AXValueGetValue(raw as! AXValue, .cgPoint, &result) ? result : nil
    }

    private func size(_ element: AXUIElement) -> CGSize {
        guard let raw = value(element, "AXSize"), CFGetTypeID(raw) == AXValueGetTypeID() else { return .zero }
        var result = CGSize.zero
        return AXValueGetValue(raw as! AXValue, .cgSize, &result) ? result : .zero
    }

    private func scan() {
        guard let application = application else { return }
        var found: [Message] = []
        for window in value(application, "AXWindows") as? [AXUIElement] ?? [] {
            // Les widgets du bureau sont aussi des fenetres de cette app : on n'y touche pas
            guard value(window, "AXSubrole") as? String == "AXSystemDialog" else { continue }
            watch(window)
            var banners: [AXUIElement] = []
            var panelOpen = false
            explore(window, 0, &banners, &panelOpen)
            if panelOpen || banners.isEmpty {
                // Centre de notifications ouvert par Tom : il doit rester a sa place
                if let moved = moved, CFEqual(moved, window) { restore() }
                if panelOpen { return }
            } else {
                if hidesBanner { hide(window) }
                found += banners.compactMap { read($0) }
            }
        }
        receive(found)
    }

    // La fenetre elle-meme signale plus vite l'arrivee d'une banniere
    private func watch(_ window: AXUIElement) {
        if let watched = watched, CFEqual(watched, window) { return }
        guard let observer = observer else { return }
        watched = window
        let context = Unmanaged.passUnretained(self).toOpaque()
        for name in ["AXCreated", "AXLayoutChanged", "AXUIElementDestroyed"] {
            AXObserverAddNotification(observer, window, name as CFString, context)
        }
    }

    private func explore(_ element: AXUIElement, _ depth: Int, _ banners: inout [AXUIElement], _ panelOpen: inout Bool) {
        guard depth < 9 else { return }
        let kind = value(element, "AXSubrole") as? String ?? ""
        if kind.hasPrefix("AXNotificationCenterBanner") || kind.hasPrefix("AXNotificationCenterAlert") {
            banners.append(element)
            return
        }
        if value(element, "AXIdentifier") as? String == "widgets-overlay-view" {
            if size(element).width > 1 { panelOpen = true }
            return
        }
        for child in children(element) { explore(child, depth + 1, &banners, &panelOpen) }
    }

    private func texts(_ element: AXUIElement, _ depth: Int = 0) -> [(String, String)] {
        guard depth < 6 else { return [] }
        if value(element, "AXRole") as? String == "AXStaticText", let text = value(element, "AXValue") as? String, !text.isEmpty {
            return [(value(element, "AXIdentifier") as? String ?? "", text)]
        }
        return children(element).flatMap { texts($0, depth + 1) }
    }

    private func read(_ banner: AXUIElement) -> Message? {
        let lines = texts(banner)
        let label = value(banner, "AXDescription") as? String ?? ""
        guard let title = lines.first(where: { $0.0 == "title" })?.1 ?? lines.first?.1 ?? (label.isEmpty ? nil : label) else { return nil }
        let body = lines.filter { ($0.0 == "subtitle" || $0.0 == "body" || $0.0.isEmpty) && $0.1 != title }.map { $0.1 }.joined(separator: "\n")
        let id = (value(banner, "AXIdentifier") as? String ?? "") + title + body
        if let known = messages.first(where: { $0.id == id }) { return known }
        var names: CFArray?
        AXUIElementCopyActionNames(banner, &names)
        var close: String?
        var actions: [Message.Action] = []
        // Format : « Name:Fermer », puis des lignes techniques
        for raw in names as? [String] ?? [] where raw.hasPrefix("Name:") {
            let name = String(raw.dropFirst(5).split(separator: "\n").first ?? "")
            let small = name.lowercased()
            if ["close", "clear", "clear all", "fermer", "effacer", "tout effacer"].contains(small) { close = close ?? raw; continue }
            if small.contains("detail") || small.contains("détail") { continue }
            actions.append(Message.Action(id: raw, label: name))
        }
        let kind = value(banner, "AXSubrole") as? String ?? ""
        let app = label.components(separatedBy: ", ").first ?? ""
        let bundle = Inbox.find(app)
        return Message(id: id, app: app, title: title, body: body, icon: bundle.map { NSWorkspace.shared.icon(forFile: $0.path) },
                       bundle: bundle, element: banner, actions: Array(actions.prefix(3)), close: close,
                       stays: kind.hasPrefix("AXNotificationCenterAlert"))
    }

    private static func find(_ name: String) -> URL? {
        guard !name.isEmpty else { return nil }
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name && $0.bundleURL != nil }) { return running.bundleURL }
        for folder in ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            let path = "\(folder)/\(name).app"
            if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }

    // MARK: Banniere d'Apple
    private func hide(_ window: AXUIElement) {
        guard let position = point(window) else { return }
        let edge = (NSScreen.screens.map { $0.frame.maxX }.max() ?? 5000) + 300
        guard position.x < edge - 1 else { return }
        origin = position
        moved = window
        var target = CGPoint(x: edge, y: position.y)
        if let raw = AXValueCreate(.cgPoint, &target) { AXUIElementSetAttributeValue(window, "AXPosition" as CFString, raw) }
    }

    func restore() {
        guard let window = moved else { return }
        moved = nil
        var target = origin
        if let raw = AXValueCreate(.cgPoint, &target) { AXUIElementSetAttributeValue(window, "AXPosition" as CFString, raw) }
    }

    // MARK: Cartes
    private func receive(_ found: [Message]) {
        let fresh = found.filter { item in !messages.contains { $0.id == item.id } && Date().timeIntervalSince(seen[item.id] ?? .distantPast) > 8 }
        guard !fresh.isEmpty else { return }
        for item in fresh { seen[item.id] = Date() }
        messages.insert(contentsOf: fresh, at: 0)
        if messages.count > 20 { messages.removeLast(messages.count - 20) }
        seen = seen.filter { Date().timeIntervalSince($0.value) < 60 }
        expand(6)
    }

    func expand(_ seconds: Double) {
        expanded = true
        shownUntil = Date().addingTimeInterval(seconds)
        onChange?()
        guard timer == nil else { return }
        let ticker = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.tick() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    private func tick() {
        if hovering && expanded { shownUntil = max(shownUntil, Date().addingTimeInterval(1.5)) }
        guard Date() > shownUntil else { return }
        // Une banniere disparue chez Apple est finie ; une alerte attend une reponse
        let left = messages.filter { $0.stays && value($0.element, "AXRole") != nil }
        let changed = left.count != messages.count || expanded
        if left.count != messages.count { messages = left }
        if expanded { expanded = false }
        if left.isEmpty {
            timer?.invalidate()
            timer = nil
        }
        if changed { onChange?() }
    }

    // Range la carte sans fermer la notification
    func fold() {
        expanded = false
        onChange?()
    }

    private func drop(_ message: Message) {
        messages.removeAll { $0.id == message.id }
        if messages.isEmpty { expanded = false }
        onChange?()
    }

    func open(_ message: Message) {
        if AXUIElementPerformAction(message.element, "AXPress" as CFString) != .success, let bundle = message.bundle {
            NSWorkspace.shared.openApplication(at: bundle, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        }
        drop(message)
    }

    func perform(_ action: Message.Action, _ message: Message) {
        AXUIElementPerformAction(message.element, action.id as CFString)
        drop(message)
    }

    func close(_ message: Message) {
        if let name = message.close { AXUIElementPerformAction(message.element, name as CFString) }
        drop(message)
    }
}

// MARK: - Regles de design
// Un arrondi interieur vaut l'arrondi exterieur moins la marge : 6 + 4 = 10.
enum Design {
    static let margin: CGFloat = 14        // encoche ouverte : cotes et bas
    static let top: CGFloat = 4
    static let closedMargin: CGFloat = 4   // encoche fermee
    // Mis a jour par RootView avant de dessiner le contenu
    static var ink = Color.white
    static var inner: CGFloat = 12
    // Un nuage blanc disparaitrait sur un fond clair
    static var symbols: SymbolRenderingMode { ink == Color.black ? .monochrome : .multicolor }
}

// Verre d'Apple (macOS 26 et plus), flou classique avant
struct GlassView: NSViewRepresentable {
    let radius: CGFloat
    let clear: Bool

    func makeNSView(context: Context) -> NSView {
        if let kind = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            return kind.init(frame: .zero)
        }
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if view.responds(to: NSSelectorFromString("setCornerRadius:")) { view.setValue(radius, forKey: "cornerRadius") }
        // Transparent : le style qui deforme le plus le fond
        if view.responds(to: NSSelectorFromString("setStyle:")) { view.setValue(clear ? 1 : 0, forKey: "style") }
    }
}

// Matiere de l'encoche : couleur, transparence et effet liquide
struct NotchFill: View {
    let shape: AnyShape
    let edge: AnyShape
    let look: Look
    let custom: Bool
    let radius: CGFloat
    var topExtra: CGFloat = 0
    var sideInset: CGFloat = 0
    var shadow: Double = 0
    static let hasGlass = NSClassFromString("NSGlassEffectView") != nil

    var body: some View {
        if custom && look.opacity < 1 {
            ZStack {
                if look.liquid > 0 && NotchFill.hasGlass {
                    // Pas de masque ni d'opacite ici : le verre ne verrait plus ce qu'il y a derriere
                    GlassView(radius: radius, clear: look.liquid > 0.5)
                        .padding(.top, -topExtra)
                        .padding(.horizontal, sideInset)
                }
                if look.liquid < 1 || !NotchFill.hasGlass {
                    BlurView(light: look.isLight).clipShape(shape).opacity(NotchFill.hasGlass ? 1 - look.liquid : 1)
                }
                shape.fill(look.fill.opacity(look.opacity))
                if look.liquid > 0 {
                    // Reflet du haut et tranche lumineuse
                    shape.fill(LinearGradient(colors: [.white.opacity(0.14 * look.liquid), .clear], startPoint: .top, endPoint: .center))
                    edge.stroke(LinearGradient(colors: [.white.opacity(0.1 * look.liquid), .white.opacity(0.5 * look.liquid)],
                                               startPoint: .top, endPoint: .bottom), lineWidth: 1)
                }
            }
        } else {
            shape.fill(custom ? look.fill : Color.black)
                .shadow(color: .black.opacity(shadow), radius: 14, y: 6)
        }
    }
}

// MARK: - Notification facon Dynamic Island
// Elle se detache de l'encoche comme une goutte, puis flotte dessous.
struct IslandMorph: ViewModifier {
    let progress: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(x: 0.35 + 0.65 * progress, y: 0.25 + 0.75 * progress, anchor: .top)
            .offset(y: -46 * (1 - progress))
            .blur(radius: 10 * (1 - progress))
            .opacity(Double(min(1, progress * 1.6)))
    }
}

struct IslandView: View {
    @ObservedObject var inbox: Inbox
    @ObservedObject var prefs: Prefs
    static let width: CGFloat = 372
    static let gap: CGFloat = 8
    static let radius: CGFloat = 26
    static let margin: CGFloat = 12

    private var shape: AnyShape { AnyShape(RoundedRectangle(cornerRadius: IslandView.radius, style: .continuous)) }

    var body: some View {
        ZStack(alignment: .top) {
            if inbox.expanded, let message = inbox.messages.first {
                card(message)
                    .id(message.id)
                    .transition(.modifier(active: IslandMorph(progress: 0), identity: IslandMorph(progress: 1)))
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.7), value: inbox.expanded)
        .animation(.spring(response: 0.5, dampingFraction: 0.7), value: inbox.messages.first?.id)
    }

    // Une notification passe devant n'importe quoi : son fond garde un minimum d'opacite
    private var look: Look {
        var value = prefs.look
        value.opacity = max(value.opacity, 0.5)
        return value
    }

    private func card(_ message: Message) -> some View {
        MessageCard(inbox: inbox, message: message, ink: look.isLight ? .black : .white)
            .padding(IslandView.margin)
            .frame(width: IslandView.width)
            .background(NotchFill(shape: shape, edge: shape, look: look, custom: true, radius: IslandView.radius, shadow: 0.35))
            .background(alignment: .bottom) {
                // Les autres notifications depassent un peu dessous
                if inbox.messages.count > 1 {
                    shape.fill(Color(white: 0.2)).frame(width: IslandView.width - 32, height: 50).offset(y: 7)
                }
            }
            .background(GeometryReader { space in
                Color.clear
                    .onAppear { inbox.cardHeight = space.size.height }
                    .onChange(of: space.size.height) { _, height in inbox.cardHeight = height }
            })
            .padding(.top, IslandView.gap)
    }
}

struct MessageCard: View {
    @ObservedObject var inbox: Inbox
    let message: Message
    let ink: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                icon
                VStack(alignment: .leading, spacing: 1) {
                    if !message.app.isEmpty {
                        Text(message.app).font(.system(size: 10, weight: .medium)).foregroundStyle(ink.opacity(0.55)).lineLimit(1)
                    }
                    Text(message.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if !message.body.isEmpty {
                        Text(message.body).font(.system(size: 12)).foregroundStyle(ink.opacity(0.75)).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(spacing: 6) {
                    Button { inbox.close(message) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(ink.opacity(0.7))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(ink.opacity(0.14)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Fermer la notification")
                    if inbox.messages.count > 1 {
                        Text("+\(inbox.messages.count - 1)").font(.system(size: 10, weight: .semibold)).foregroundStyle(ink.opacity(0.6))
                    }
                }
            }
            if !message.actions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(message.actions) { action in
                        Button(action.label) { inbox.perform(action, message) }.buttonStyle(PillStyle(tint: ink))
                    }
                }
            }
        }
        .foregroundStyle(ink)
        .contentShape(Rectangle())
        .onTapGesture { inbox.open(message) }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var icon: some View {
        if let image = message.icon {
            Image(nsImage: image).resizable().frame(width: 44, height: 44)
        } else {
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 18))
                .foregroundStyle(.orange)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: IslandView.radius - IslandView.margin, style: .continuous).fill(ink.opacity(0.12)))
        }
    }
}

// Fond flou visible quand l'encoche ouverte est transparente
struct BlurView: NSViewRepresentable {
    var light = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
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

// Contour sans le bord du haut, colle a l'ecran
struct NotchOutline: Shape {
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
        return path
    }
}

struct BorderView: View {
    @ObservedObject var music: MusicCenter
    let look: Look
    let top: CGFloat
    let bottom: CGFloat

    var body: some View {
        // Trait double : la moitie exterieure est coupee par la forme
        NotchOutline(top: top, bottom: bottom)
            .stroke(look.borderFromMusic && music.hasTrack ? music.tint : look.color, lineWidth: CGFloat(look.border) * 2)
            .opacity(look.borderOpacity)
            .allowsHitTesting(false)
    }
}

// MARK: - Interface
struct RootView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var prefs: Prefs
    let actions: NotchActions

    private var flare: CGFloat {
        if model.isOpen { return CGFloat(prefs.look.flare) }
        return model.live == .idle && !model.hovering ? 0 : 6
    }

    private var shape: NotchShape {
        NotchShape(top: flare, bottom: radius)
    }

    private var radius: CGFloat {
        let wanted = CGFloat(model.isOpen ? prefs.look.openRadius : prefs.look.closedRadius + (model.live == .track ? 6 : 0))
        return min(wanted, model.size.height / 2)
    }

    private var showsBorder: Bool {
        prefs.look.border > 0 && (model.isOpen || prefs.look.borderWhenClosed)
    }

    var body: some View {
        // Couleur des textes et arrondis interieurs, avant de dessiner le contenu
        Design.ink = light ? .black : .white
        Design.inner = model.innerRadius
        return VStack(spacing: 0) {
            notchBody
            // Derriere l'encoche : la notification semble en sortir
            IslandView(inbox: model.inbox, prefs: prefs).zIndex(-1)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .environment(\.colorScheme, light ? .light : .dark)
    }

    private var custom: Bool { model.isOpen || prefs.look.fillWhenClosed }
    private var light: Bool { custom && prefs.look.isLight }
    private var faint: Bool { custom && prefs.look.opacity < 0.5 }

    private var notchBody: some View {
        ZStack(alignment: .top) {
            NotchFill(shape: AnyShape(shape), edge: AnyShape(NotchOutline(top: flare, bottom: radius)), look: prefs.look,
                      custom: custom, radius: radius, topExtra: 60, sideInset: flare,
                      shadow: model.isOpen && prefs.look.shadow ? 0.45 : 0)
            // Fond tres transparent : une ombre fine garde les textes lisibles
            Group {
                if faint {
                    content.shadow(color: (light ? Color.white : Color.black).opacity(0.45), radius: 1.5)
                } else {
                    content
                }
            }
            .id(light)
            .frame(width: model.size.width + flare * 2, height: model.size.height, alignment: .top)
            .clipShape(shape)
        }
        .frame(width: model.size.width + flare * 2, height: model.size.height)
        .overlay {
            if showsBorder { BorderView(music: model.music, look: prefs.look, top: flare, bottom: radius).clipShape(shape) }
            // Repere bleu : sans lui, l'encoche fermee se confond avec la vraie
            if model.preview == .closed {
                NotchOutline(top: flare, bottom: radius).stroke(Color.blue, lineWidth: 3).allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !model.isOpen else { return }
            switch model.live {
            case .waiting: model.inbox.expand(8)
            default: actions.open(nil)
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            drop(providers)
            return true
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.8), value: model.size)
        .animation(.spring(response: 0.36, dampingFraction: 0.8), value: model.isOpen)
        .animation(.easeOut(duration: 0.15), value: prefs.look)
    }

    private func drop(_ providers: [NSItemProvider]) {
        let shelf = model.shelf
        Shelf.read(providers) { urls in urls.forEach { shelf.add($0) } }
    }

    @ViewBuilder private var content: some View {
        if model.isOpen {
            OpenView(model: model, power: model.power, prefs: model.prefs, actions: actions)
                // Taille finale des le depart : rien ne se deforme pendant l'animation
                .frame(width: model.openSize.width, height: model.openSize.height)
                .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .top)))
        } else {
            ClosedView(model: model, music: model.music, countdown: model.countdown, inbox: model.inbox)
                .transition(.opacity)
        }
    }
}

// Ce que les vues peuvent demander a la fenetre
struct NotchActions {
    var open: (NotchTab?) -> Void
    var close: () -> Void
    var settings: () -> Void
    var addApp: () -> Void
    var addSite: () -> Void
    var pick: () -> Void
    var capture: () -> Void
    var sleepScreen: () -> Void
}

struct ClosedView: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var music: MusicCenter
    @ObservedObject var countdown: Countdown
    @ObservedObject var inbox: Inbox

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                left.frame(width: model.sideWidth, height: model.barHeight)
                Color.clear.frame(width: model.notch.width + CGFloat(model.prefs.look.closedWidth), height: model.barHeight)
                right.frame(width: model.sideWidth, height: model.barHeight)
            }
            if case .notice(let notice) = model.live, !notice.detail.isEmpty {
                Text(notice.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Design.ink.opacity(0.85))
                    .lineLimit(1)
                    .padding(.horizontal, 18)
                    .frame(height: 22)
            }
            if model.live == .track {
                Text(music.artist.isEmpty ? music.title : "\(music.title) · \(music.artist)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Design.ink.opacity(0.9))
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
                if let image = notice.image {
                    Image(nsImage: image).resizable().frame(width: 18, height: 18)
                } else {
                    Image(systemName: notice.icon).foregroundStyle(notice.tint == .white ? Design.ink : notice.tint)
                }
                Text(notice.text).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Design.ink)
            .padding(.leading, max(10, (model.barHeight - 12) / 2))
        case .waiting:
            Image(systemName: "bell.badge.fill").font(.system(size: 12)).foregroundStyle(.orange)
        case .timer:
            Image(systemName: countdown.running ? "timer" : "pause.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.orange)
        case .music, .track:
            // Meme ecart a gauche, en bas et en haut ; arrondi concentrique
            Artwork(music: music, side: model.closedArt, radius: model.closedArtRadius)
                .padding(.leading, model.closedInset)
                .padding(.top, Design.closedMargin)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
                    LevelBar(level: level, tint: notice.tint == .white ? Design.ink : notice.tint).frame(width: 74, height: 5)
                } else {
                    Text(notice.value).lineLimit(1).monospacedDigit()
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(notice.tint == .white ? Design.ink : notice.tint)
            .padding(.trailing, max(10, (model.barHeight - 12) / 2))
        case .waiting:
            Text("\(inbox.messages.count)").font(.system(size: 12, weight: .semibold)).foregroundStyle(Design.ink)
        case .timer:
            Text(countdown.text)
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.orange)
        case .music, .track:
            Equalizer(playing: music.playing || model.preview == .closed, tint: music.artwork == nil ? Design.ink : music.tint)
                .frame(width: 16, height: 12)
                .padding(.trailing, max(6, (model.barHeight - 12) / 2))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

struct LevelBar: View {
    let level: Double
    let tint: Color

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().fill(Design.ink.opacity(0.2))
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
                Design.ink.opacity(0.1)
                Image(systemName: "music.note")
                    .font(.system(size: side * 0.4))
                    .foregroundStyle(Design.ink.opacity(0.5))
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
    @ObservedObject var prefs: Prefs
    let actions: NotchActions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                tabs
                Color.clear
                    .frame(minWidth: model.notch.width, maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { actions.close() }
                    .accessibilityLabel("Refermer l'encoche")
                status
            }
            .padding(.horizontal, model.margin)
            .frame(height: model.notch.height)
            page
                .padding([.horizontal, .bottom], model.margin)
                .padding(.top, Design.top)
                .frame(width: model.openWidth / model.scale, height: NotchModel.openContent)
                .scaleEffect(model.scale, anchor: .topLeading)
                .frame(width: model.openWidth, height: NotchModel.openContent * model.scale, alignment: .topLeading)
        }
        .foregroundStyle(Design.ink)
    }

    private func selected(_ tab: NotchTab) -> Bool {
        model.tab == tab || (tab == .tools && model.tab == .mirror)
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(NotchTab.visible(prefs)) { tab in
                Button { model.tab = tab } label: {
                    Image(systemName: tab.icon)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 28, height: 22)
                        .foregroundStyle(Design.ink.opacity(selected(tab) ? 1 : 0.5))
                        .background(Capsule().fill(Design.ink.opacity(selected(tab) ? 0.16 : 0)))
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
                .foregroundStyle(Design.ink.opacity(0.75))
            }
            if !prefs.openOnHover {
                Button(action: actions.close) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Design.ink.opacity(0.6))
                        .frame(width: 20, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Refermer")
                .accessibilityLabel("Refermer")
            }
            Button(action: actions.settings) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Design.ink.opacity(0.6))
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
        case .home: HomePage(model: model, prefs: model.prefs)
        case .files: FilesPage(shelf: model.shelf)
        case .timer: TimerPage(countdown: model.countdown)
        case .mirror: MirrorPage(camera: model.camera)
        case .clipboard: ClipboardPage(clipboard: model.clipboard)
        case .notes: NotesPage(notes: model.notes)
        case .apps: AppsPage(launcher: model.launcher, actions: actions)
        case .weather: WeatherPage(weather: model.weather, prefs: model.prefs)
        case .tools: ToolsPage(model: model, awake: model.awake, stats: model.stats, shortcuts: model.shortcuts, actions: actions)
        }
    }
}

struct HomePage: View {
    let model: NotchModel
    @ObservedObject var prefs: Prefs

    var body: some View {
        HStack(spacing: 16) {
            MusicPanel(music: model.music, routes: model.routes, side: NotchModel.openContent - Design.top - model.margin, radius: model.innerRadius).frame(maxWidth: .infinity)
            if prefs.sideWidget != .none {
                Rectangle().fill(Design.ink.opacity(0.12)).frame(width: 1)
                side.frame(width: 210)
            }
        }
    }

    @ViewBuilder private var side: some View {
        switch prefs.sideWidget {
        case .month: MonthPanel()
        case .reminders: TodoPanel(notes: model.notes)
        default: DayPanel(agenda: model.agenda, weather: model.weather, prefs: model.prefs)
        }
    }
}

struct MusicPanel: View {
    @ObservedObject var music: MusicCenter
    @ObservedObject var routes: AudioRoutes
    let side: CGFloat
    let radius: CGFloat

    var body: some View {
        HStack(spacing: 14) {
            Button { music.openSource() } label: { Artwork(music: music, side: side, radius: radius) }
                .buttonStyle(.plain)
                .accessibilityLabel("Ouvrir l'app de musique")
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(music.hasTrack ? music.title : "Rien en lecture")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(music.hasTrack ? music.artist : "Lance une musique ou une vidéo")
                        .font(.system(size: 11))
                        .foregroundStyle(Design.ink.opacity(0.6))
                        .lineLimit(1)
                }
                if music.duration > 0 { ProgressRow(music: music) }
                controls
                volumeRow
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
    }

    private var volumeRow: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(routes.outputs) { output in
                    Button { routes.select(output) } label: {
                        if output.selected { Label(output.name, systemImage: "checkmark") } else { Text(output.name) }
                    }
                }
            } label: {
                Image(systemName: "hifispeaker.fill").font(.system(size: 11))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Choisir la sortie audio")
            .accessibilityLabel("Sortie audio")
            if let volume = routes.volume {
                GeometryReader { space in
                    LevelBar(level: volume, tint: Design.ink.opacity(0.8))
                        .frame(height: 4)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                            routes.set(Double(min(1, max(0, value.location.x / max(space.size.width, 1)))))
                        })
                }
                .frame(height: 12)
                .accessibilityLabel("Volume")
            }
        }
        .foregroundStyle(Design.ink.opacity(0.7))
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
                LevelBar(level: position / max(music.duration, 1), tint: music.artwork == nil ? Design.ink : music.tint)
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
        .foregroundStyle(Design.ink.opacity(0.6))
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
                        Image(systemName: weather.icon).symbolRenderingMode(Design.symbols)
                        Text("\(Int(degrees.rounded()))° · \(prefs.city)").lineLimit(1)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Design.ink.opacity(0.7))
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
                    .foregroundStyle(Design.ink.opacity(0.5))
            } else {
                ForEach(agenda.events) { event in line(event) }
            }
        } else if agenda.status == .notDetermined {
            Button("Afficher mon calendrier") { agenda.ask() }
                .buttonStyle(PillStyle())
        } else {
            Text("Calendrier non autorisé dans Réglages Système > Confidentialité")
                .font(.system(size: 10))
                .foregroundStyle(Design.ink.opacity(0.5))
        }
    }

    private func line(_ event: AgendaEvent) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(event.color).frame(width: 3, height: 14)
            Text(event.title).lineLimit(1)
            Spacer(minLength: 4)
            if let link = event.link {
                Button { NSWorkspace.shared.open(link) } label: { Image(systemName: "video.fill").foregroundStyle(.green) }
                    .buttonStyle(.plain)
                    .help("Rejoindre la visio")
                    .accessibilityLabel("Rejoindre la visio")
            }
            Text(event.when).foregroundStyle(Design.ink.opacity(0.55)).fixedSize()
        }
        .font(.system(size: 11))
    }
}

struct PillStyle: ButtonStyle {
    var tint: Color = Design.ink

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
                    .foregroundStyle(Design.ink.opacity(0.6))
            }
            .foregroundStyle(Color(red: 0.4, green: 0.7, blue: 1))
            .frame(width: 104)
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: Design.inner, style: .continuous).fill(Color.blue.opacity(shelf.overAirDrop ? 0.4 : 0.18)))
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
        .foregroundStyle(Design.ink.opacity(0.5))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: Design.inner, style: .continuous)
            .strokeBorder(Design.ink.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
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
                    .foregroundStyle(Design.ink.opacity(0.5))
                Spacer()
                if let message = shelf.message { Text(message).font(.system(size: 10)).foregroundStyle(Design.ink.opacity(0.7)) }
                Button("Compresser") { shelf.zip(shelf.items) }.buttonStyle(PillStyle())
                Button("Partager") { Share.menu(shelf.items.map { $0.url }) }.buttonStyle(PillStyle())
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
            Button("Coup d'œil") { FileActions.preview(item.url) }
            Button("Envoyer par AirDrop") { Share.airDrop([item.url]) }
            Button("Partager…") { Share.menu([item.url]) }
            Button("Compresser en ZIP") { shelf.zip([item]) }
            if FileActions.isImage(item.url) {
                Menu("Convertir en") {
                    ForEach(FileActions.formats, id: \.0) { format in
                        Button(format.0) { shelf.convert(item, format.1, format.2) }
                    }
                }
            }
            Button("Copier le chemin") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.url.path, forType: .string)
            }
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
                Circle().stroke(Design.ink.opacity(0.12), lineWidth: 7)
                Circle()
                    .trim(from: 0, to: CGFloat(countdown.progress))
                    .stroke(Color.orange, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(countdown.text).font(.system(size: 24, weight: .semibold)).monospacedDigit()
            }
            .frame(width: 112, height: 112)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    ForEach(TimerPage.choices, id: \.self) { minutes in
                        Button("\(minutes) min") { countdown.choose(minutes) }
                            .buttonStyle(PillStyle(tint: countdown.total == Double(minutes * 60) ? .orange : Design.ink))
                    }
                }
                HStack(spacing: 8) {
                    Button("-1 min") { countdown.adjust(-1) }.buttonStyle(PillStyle()).accessibilityLabel("Une minute de moins")
                    Button("+1 min") { countdown.adjust(1) }.buttonStyle(PillStyle()).accessibilityLabel("Une minute de plus")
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
                    .foregroundStyle(Design.ink.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Pages ajoutees
struct ClipboardPage: View {
    @ObservedObject var clipboard: Clipboard

    var body: some View {
        if !clipboard.enabled {
            VStack(spacing: 10) {
                Text("Garde tes 20 dernières copies, effacées quand MyNotch se ferme.")
                    .font(.system(size: 11))
                    .foregroundStyle(Design.ink.opacity(0.6))
                Button("Activer l'historique") { clipboard.enabled = true }.buttonStyle(PillStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if clipboard.items.isEmpty {
            Text("Copie du texte ou une image, tu les retrouveras ici")
                .font(.system(size: 11))
                .foregroundStyle(Design.ink.opacity(0.5))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(clipboard.items) { item in card(item) }
                }
            }
        }
    }

    private func card(_ item: ClipItem) -> some View {
        Button { clipboard.copy(item) } label: {
            ZStack {
                RoundedRectangle(cornerRadius: Design.inner, style: .continuous).fill(Design.ink.opacity(0.09))
                if let image = item.image {
                    Image(nsImage: image).resizable().scaledToFit().padding(8)
                } else {
                    Text((item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
                        .font(.system(size: 11))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(10)
                }
                if clipboard.copied == item.id {
                    RoundedRectangle(cornerRadius: Design.inner, style: .continuous).fill(Color.black.opacity(0.75))
                    Label("Copié", systemImage: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(.green)
                }
            }
            .frame(width: 140)
            .frame(maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: Design.inner, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Copier") { clipboard.copy(item) }
            Button("Retirer") { clipboard.remove(item) }
        }
    }
}

struct NotesPage: View {
    @ObservedObject var notes: Notes

    var body: some View {
        HStack(spacing: 16) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: Design.inner, style: .continuous).fill(Design.ink.opacity(0.09))
                if notes.text.isEmpty {
                    Text("Clique ici et note une idée…")
                        .font(.system(size: 12))
                        .foregroundStyle(Design.ink.opacity(0.4))
                        .padding(.leading, 13)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $notes.text)
                    .font(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
                    .padding(8)
            }
            TodoPanel(notes: notes).frame(width: 230)
        }
    }

}

struct TodoPanel: View {
    @ObservedObject var notes: Notes

    @ViewBuilder var body: some View {
        if notes.status == .fullAccess {
            VStack(alignment: .leading, spacing: 6) {
                Text("Rappels").font(.system(size: 12, weight: .semibold))
                if notes.todos.isEmpty {
                    Text("Rien à faire").font(.system(size: 11)).foregroundStyle(Design.ink.opacity(0.5))
                }
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(notes.todos) { todo in line(todo) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if notes.status == .notDetermined {
            Button("Afficher mes rappels") { notes.ask() }.buttonStyle(PillStyle()).frame(maxHeight: .infinity)
        } else {
            Text("Rappels non autorisés dans Réglages Système > Confidentialité et sécurité")
                .font(.system(size: 10))
                .foregroundStyle(Design.ink.opacity(0.5))
        }
    }

    private func line(_ todo: Todo) -> some View {
        Button { notes.complete(todo) } label: {
            HStack(spacing: 7) {
                Image(systemName: "circle").foregroundStyle(.orange)
                Text(todo.title).lineLimit(1)
            }
            .font(.system(size: 11))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Marquer comme fait")
    }
}

struct WeatherPage: View {
    @ObservedObject var weather: Weather
    @ObservedObject var prefs: Prefs

    var body: some View {
        if let degrees = weather.degrees {
            HStack(spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(prefs.city).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 8) {
                        Image(systemName: weather.icon).symbolRenderingMode(Design.symbols).font(.system(size: 26))
                        Text("\(Int(degrees.rounded()))°").font(.system(size: 36, weight: .medium))
                    }
                    Text(weather.label).font(.system(size: 11)).foregroundStyle(Design.ink.opacity(0.65))
                }
                .frame(width: 130, alignment: .leading)
                VStack(spacing: 9) {
                    row(weather.hours)
                    Rectangle().fill(Design.ink.opacity(0.12)).frame(height: 1)
                    row(weather.days)
                }
            }
            .frame(maxHeight: .infinity)
        } else {
            Text("Météo indisponible pour le moment")
                .font(.system(size: 11))
                .foregroundStyle(Design.ink.opacity(0.5))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func row(_ slots: [WeatherSlot]) -> some View {
        HStack(spacing: 0) {
            ForEach(slots) { slot in
                VStack(spacing: 4) {
                    Text(slot.title).foregroundStyle(Design.ink.opacity(0.6))
                    Image(systemName: Weather.icon(slot.code)).symbolRenderingMode(Design.symbols).frame(height: 14)
                    Text(slot.value).fontWeight(.semibold).monospacedDigit()
                }
                .font(.system(size: 10))
                .frame(maxWidth: .infinity)
            }
        }
    }
}

struct AppsPage: View {
    @ObservedObject var launcher: Launcher
    let actions: NotchActions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Favoris").font(.system(size: 10, weight: .semibold)).foregroundStyle(Design.ink.opacity(0.55))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(launcher.favorites, id: \.self) { item in favorite(item) }
                    add
                }
            }
            Text("Apps ouvertes").font(.system(size: 10, weight: .semibold)).foregroundStyle(Design.ink.opacity(0.55))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(launcher.running) { app in open(app) }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .onAppear { launcher.refresh() }
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            let launcher = self.launcher
            Shelf.read(providers) { urls in urls.filter { $0.pathExtension == "app" }.forEach { launcher.add($0.path) } }
            return true
        }
    }

    private func favorite(_ item: String) -> some View {
        Button { launcher.open(item) } label: {
            Group {
                if Launcher.isSite(item) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.blue.opacity(0.35))
                        VStack(spacing: 1) {
                            Image(systemName: "globe").font(.system(size: 15))
                            Text(Launcher.title(item)).font(.system(size: 7, weight: .medium)).lineLimit(1).padding(.horizontal, 2)
                        }
                    }
                    .padding(3)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: item)).resizable()
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Launcher.title(item))
        .accessibilityLabel(Launcher.title(item))
        .contextMenu { Button("Retirer des favoris") { launcher.remove(item) } }
    }

    private var add: some View {
        HStack(spacing: 6) {
            Button("+ App") { actions.addApp() }.buttonStyle(PillStyle())
            Button("+ Site") { actions.addSite() }.buttonStyle(PillStyle())
        }
        .frame(height: 44)
    }

    private func open(_ app: RunningApp) -> some View {
        Button { launcher.activate(app) } label: {
            Image(nsImage: app.icon).resizable().frame(width: 34, height: 34).opacity(app.active ? 1 : 0.85).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(app.name)
        .accessibilityLabel(app.name)
        .contextMenu {
            Button("Ajouter aux favoris") {
                if let path = NSRunningApplication(processIdentifier: app.id)?.bundleURL?.path { launcher.add(path) }
            }
            Button("Quitter \(app.name)") { launcher.quit(app) }
        }
    }
}

// Mois en cours, pour la colonne de droite de l'accueil
struct MonthPanel: View {
    private struct Cell: Identifiable {
        let id: Int
        let day: Int
        let today: Bool
    }

    private var cells: [Cell] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        let now = Date()
        guard let days = calendar.range(of: .day, in: .month, for: now),
              let first = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) else { return [] }
        let offset = (calendar.component(.weekday, from: first) + 5) % 7
        let today = calendar.component(.day, from: now)
        let blanks = (0..<offset).map { Cell(id: -1 - $0, day: 0, today: false) }
        return blanks + days.map { Cell(id: $0, day: $0, today: $0 == today) }
    }

    private var title: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "LLLL yyyy"
        let text = formatter.string(from: Date())
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12, weight: .semibold))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 1) {
                ForEach(["L", "Ma", "Me", "J", "V", "S", "D"], id: \.self) { name in
                    Text(name).font(.system(size: 9)).foregroundStyle(Design.ink.opacity(0.45)).frame(height: 14)
                }
                ForEach(cells) { cell in
                    Text(cell.day == 0 ? "" : "\(cell.day)")
                        .font(.system(size: 10, weight: cell.today ? .bold : .regular))
                        .foregroundStyle(cell.today ? Color.black : Design.ink.opacity(0.85))
                        .frame(width: 18, height: 15)
                        .background(Capsule().fill(cell.today ? Color.orange : Color.clear))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ToolsPage: View {
    let model: NotchModel
    @ObservedObject var awake: Awake
    @ObservedObject var stats: SystemStats
    @ObservedObject var shortcuts: AppleShortcuts
    let actions: NotchActions

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                tool("cup.and.saucer.fill", awake.active ? "Éveillé" : "Veille auto", awake.active) { awake.toggle() }
                    .help("Empêche le Mac de se mettre en veille")
                tool("web.camera.fill", "Miroir", false) { model.tab = .mirror }
                tool("eyedropper", "Pipette", false) { actions.pick() }
                    .help("Copie le code d'une couleur à l'écran")
                tool("camera.viewfinder", "Capture", false) { actions.capture() }
                tool("moon.fill", "Écran éteint", false) { actions.sleepScreen() }
                Spacer(minLength: 6)
                gauges.frame(width: 190)
            }
            shortcutRow
        }
        .onAppear {
            stats.start()
            shortcuts.refresh()
        }
        .onDisappear { stats.stop() }
    }

    private func tool(_ icon: String, _ title: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 17)).frame(height: 22)
                Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(on ? Color.orange : Design.ink)
            .frame(width: 72, height: 72)
            .background(RoundedRectangle(cornerRadius: Design.inner, style: .continuous).fill((on ? Color.orange : Design.ink).opacity(on ? 0.22 : 0.09)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var gauges: some View {
        VStack(spacing: 8) {
            gauge("Processeur", stats.cpu, "\(Int(stats.cpu * 100)) %", .green)
            gauge("Mémoire", stats.memory, "\(Int(stats.memory * 100)) %", .blue)
            gauge("Disque", stats.disk, stats.diskFree, .orange)
        }
    }

    private func gauge(_ title: String, _ level: Double, _ value: String, _ tint: Color) -> some View {
        VStack(spacing: 3) {
            HStack {
                Text(title).foregroundStyle(Design.ink.opacity(0.65))
                Spacer()
                Text(value).monospacedDigit()
            }
            .font(.system(size: 9, weight: .medium))
            LevelBar(level: level, tint: tint).frame(height: 4)
        }
    }

    @ViewBuilder private var shortcutRow: some View {
        if shortcuts.names.isEmpty {
            Text("Tes raccourcis de l'app Raccourcis apparaîtront ici")
                .font(.system(size: 10))
                .foregroundStyle(Design.ink.opacity(0.45))
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 28)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(shortcuts.names, id: \.self) { name in
                        Button(name) { shortcuts.run(name) }
                            .buttonStyle(PillStyle(tint: shortcuts.running == name ? .orange : Design.ink))
                    }
                }
            }
            .frame(height: 28)
        }
    }
}

// MARK: - Fenetre de reglages
// Pas de @State dans ce fichier : il demande Xcode complet avec les outils Apple recents
final class SettingsState: ObservableObject {
    @Published var login = SMAppService.mainApp.status == .enabled
    @Published var city = ""
    @Published var cityMessage = ""
    @Published var previewOpen = true
    @Published var page = SettingsPage.look
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case look, opening, alerts, tabs, app
    var id: String { rawValue }
    var title: String {
        switch self {
        case .look: return "Apparence"
        case .opening: return "Ouverture"
        case .alerts: return "Annonces"
        case .tabs: return "Onglets"
        case .app: return "App"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var prefs: Prefs
    let weather: Weather
    @ObservedObject var state: SettingsState
    @ObservedObject var clipboard: Clipboard
    @ObservedObject var inbox: Inbox

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                Picker("Page", selection: $state.page) {
                    ForEach(SettingsPage.allCases) { page in Text(page.title).tag(page) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Picker("Encoche affichée pendant les réglages", selection: $state.previewOpen) {
                    Text("Ouverte").tag(true)
                    Text("Fermée").tag(false)
                }
                .pickerStyle(.segmented)
            }
            .padding([.horizontal, .top], 20)
            Form { page }.formStyle(.grouped)
        }
        .frame(width: 500, height: 520)
        .onChange(of: state.login) { _, wanted in setLogin(wanted) }
    }

    @ViewBuilder private var page: some View {
        switch state.page {
        case .look: lookPage
        case .opening: openingPage
        case .alerts: alertsPage
        case .tabs: tabsPage
        case .app: appPage
        }
    }

    @ViewBuilder private var lookPage: some View {
        Section {
            ColorPicker("Couleur de l'encoche", selection: fillColor, supportsOpacity: false)
            HStack(spacing: 10) {
                Text("Teintes")
                Spacer()
                ForEach(SettingsView.shades, id: \.0) { shade in
                    Button { setFill(shade.1, shade.2, shade.3) } label: {
                        Circle()
                            .fill(Color(.sRGB, red: shade.1, green: shade.2, blue: shade.3, opacity: 1))
                            .overlay(Circle().strokeBorder(Color.gray.opacity(0.5)))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help(shade.0)
                    .accessibilityLabel(shade.0)
                }
            }
            slider("Transparence", transparency, 0...1, 0.05, percent)
            slider("Effet liquide", liquid, 0...1, 0.05, percent)
            Toggle("Aussi quand l'encoche est fermée", isOn: $prefs.look.fillWhenClosed)
        } header: {
            Text("Couleur et matière")
        } footer: {
            Text("L'effet liquide se voit quand le fond est transparent. Fermée, l'encoche noire se confond mieux avec celle du Mac.")
        }
        Section("Encoche ouverte") {
            slider("Taille", $prefs.look.scale, 0.8...1.5, 0.05, percent)
            slider("Arrondis du bas", $prefs.look.openRadius, 0...60, 1, points)
            slider("Courbe du haut", $prefs.look.flare, 0...30, 1, points)
            Toggle("Ombre", isOn: $prefs.look.shadow)
        }
        Section("Encoche fermée") {
            slider("Largeur", $prefs.look.closedWidth, -20...80, 1, signed)
            slider("Hauteur", $prefs.look.closedHeight, -6...16, 1, signed)
            slider("Arrondis du bas", $prefs.look.closedRadius, 0...20, 1, points)
        }
        Section("Bordure") {
            slider("Épaisseur", $prefs.look.border, 0...6, 0.5) { $0 == 0 ? "Aucune" : String(format: "%.1f pt", $0) }
            if prefs.look.border > 0 {
                slider("Intensité", $prefs.look.borderOpacity, 0.1...1, 0.05, percent)
                Toggle("Couleur de la pochette", isOn: $prefs.look.borderFromMusic)
                ColorPicker(prefs.look.borderFromMusic ? "Couleur sans musique" : "Couleur", selection: borderColor, supportsOpacity: false)
                Toggle("Aussi quand l'encoche est fermée", isOn: $prefs.look.borderWhenClosed)
            }
            Button("Revenir à l'apparence d'origine") { prefs.look = Look() }
                .disabled(prefs.look == Look())
        }
    }

    @ViewBuilder private var openingPage: some View {
        Section {
            Picker("Ouvrir l'encoche", selection: $prefs.openOnHover) {
                Text("Au survol : elle se referme quand la souris part").tag(true)
                Text("Au clic : elle reste ouverte").tag(false)
            }
            .pickerStyle(.radioGroup)
            if prefs.openOnHover {
                slider("Délai avant ouverture", $prefs.openDelay, 0...1, 0.05) { $0 == 0 ? "Aucun" : String(format: "%.2f s", $0) }
            } else {
                Toggle("La refermer en cliquant ailleurs", isOn: $prefs.closeOutside)
            }
        } footer: {
            Text(prefs.openOnHover ? "Un clic l'ouvre aussi tout de suite." : "Pour la refermer : clic au centre de l'encoche, flèche en haut à droite ou ⌃⌥N.")
        }
        Section("Commandes") {
            Toggle("Raccourci clavier ⌃⌥N", isOn: $prefs.hotKey)
            Toggle("Gestes à deux doigts sur l'encoche", isOn: $prefs.gestures)
            Toggle("Petite vibration du trackpad à l'ouverture", isOn: $prefs.haptics)
            Toggle("Afficher aussi sur un écran sans encoche", isOn: $prefs.plainScreens)
        }
    }

    @ViewBuilder private var alertsPage: some View {
        Section {
            Toggle("Mails, messages et notifications des apps", isOn: $prefs.showNotifications)
            if prefs.showNotifications {
                Toggle("Cacher la bannière d'Apple en haut à droite", isOn: $prefs.hideBanner)
                if !inbox.trusted {
                    HStack {
                        Label("Il manque l'autorisation Accessibilité", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Spacer()
                        Button("Autoriser…") { inbox.sync(true, hide: prefs.hideBanner, prompt: true) }
                    }
                }
            }
        } header: {
            Text("Notifications dans l'encoche")
        } footer: {
            Text("Seules les apps réglées sur Bannières ou Alertes dans Réglages Système > Notifications apparaissent. Le mode Ne pas déranger est respecté.")
        }
        Section("Musique et son") {
            Toggle("Musique en cours", isOn: $prefs.liveMusic)
            Toggle("Titre à chaque nouveau morceau", isOn: $prefs.announceTrack)
            Toggle("Chercher la pochette en ligne (Spotify, Apple, Deezer)", isOn: $prefs.onlineArtwork)
            Toggle("Volume", isOn: $prefs.showVolume)
            Toggle("Changement de casque ou d'enceinte", isOn: $prefs.showAudioDevice)
        }
        Section("Mac") {
            Toggle("Batterie : branchement et niveau faible", isOn: $prefs.showBattery)
            Toggle("Événement du calendrier, 5 min avant", isOn: $prefs.showEvents)
            Toggle("Micro ou caméra utilisés", isOn: $prefs.showPrivacy)
            Toggle("Déverrouillage du Mac", isOn: $prefs.showUnlock)
        }
        Section {
            Toggle("Appareils Bluetooth connectés ou déconnectés", isOn: $prefs.showBluetooth)
            Toggle("Fin de téléchargement", isOn: $prefs.showDownloads)
            Toggle("Remplacer les affichages volume et luminosité d'Apple", isOn: $prefs.replaceHUD)
        } header: {
            Text("Avec une autorisation de macOS")
        } footer: {
            Text("La dernière demande l'accès Accessibilité.")
        }
    }

    @ViewBuilder private var tabsPage: some View {
        Section("Onglets affichés et ordre") {
            ForEach(NotchTab.ordered(prefs)) { tab in
                HStack {
                    Label(tab.title, systemImage: tab.icon)
                    Spacer()
                    Button { move(tab, -1) } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.borderless).accessibilityLabel("Monter \(tab.title)")
                    Button { move(tab, 1) } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.borderless).accessibilityLabel("Descendre \(tab.title)")
                    Toggle(tab.title, isOn: shown(tab)).labelsHidden().disabled(tab == .home)
                }
            }
        }
        Section("Contenu") {
            Picker("Accueil, colonne de droite", selection: $prefs.sideWidget) {
                ForEach(SideWidget.allCases) { widget in Text(widget.title).tag(widget) }
            }
            Toggle("Historique du presse-papiers", isOn: $clipboard.enabled)
            HStack {
                TextField("Ville de la météo", text: $state.city, prompt: Text(prefs.city)).onSubmit { search() }
                Button("Valider") { search() }
            }
            if !state.cityMessage.isEmpty { Text(state.cityMessage).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var appPage: some View {
        Section {
            Toggle("Ouvrir au démarrage du Mac", isOn: $state.login)
            Toggle("Mises à jour automatiques", isOn: $prefs.autoUpdate)
            HStack {
                Text("Version \(Updater.version)")
                Spacer()
                Button("Rechercher une mise à jour") { Updater.check(manual: true) }
            }
        }
    }

    private func shown(_ tab: NotchTab) -> Binding<Bool> {
        Binding(get: { tab == .home || !prefs.hiddenTabs.contains(tab.rawValue) },
                set: { if $0 { prefs.hiddenTabs.remove(tab.rawValue) } else { prefs.hiddenTabs.insert(tab.rawValue) } })
    }

    private func move(_ tab: NotchTab, _ step: Int) {
        var list = NotchTab.ordered(prefs)
        guard let index = list.firstIndex(of: tab), list.indices.contains(index + step) else { return }
        list.swapAt(index, index + step)
        prefs.tabOrder = list.map { $0.rawValue }
    }

    private func percent(_ value: Double) -> String { "\(Int((value * 100).rounded())) %" }
    private func points(_ value: Double) -> String { "\(Int(value)) pt" }
    private func signed(_ value: Double) -> String { value == 0 ? "D'origine" : String(format: "%+.0f pt", value) }

    private static let shades: [(String, Double, Double, Double)] = [
        ("Noir", 0, 0, 0), ("Graphite", 0.17, 0.17, 0.19), ("Bleu nuit", 0.06, 0.1, 0.24),
        ("Vert sapin", 0.05, 0.2, 0.16), ("Bordeaux", 0.27, 0.06, 0.11), ("Sable", 0.9, 0.86, 0.79), ("Blanc", 1, 1, 1)
    ]

    private func setFill(_ red: Double, _ green: Double, _ blue: Double) {
        var look = prefs.look
        look.fillRed = red
        look.fillGreen = green
        look.fillBlue = blue
        prefs.look = look
    }

    private var fillColor: Binding<Color> {
        Binding(get: { prefs.look.fill }, set: { value in
            guard let color = NSColor(value).usingColorSpace(.sRGB) else { return }
            setFill(Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
        })
    }

    private var transparency: Binding<Double> {
        Binding(get: { 1 - prefs.look.opacity }, set: { prefs.look.opacity = 1 - $0 })
    }

    // Sans transparence, l'effet serait invisible : on en met un peu
    private var liquid: Binding<Double> {
        Binding(get: { prefs.look.liquid }, set: { value in
            var look = prefs.look
            look.liquid = value
            if value > 0, look.opacity > 0.95 { look.opacity = 0.4 }
            prefs.look = look
        })
    }

    private var borderColor: Binding<Color> {
        Binding(get: { prefs.look.color }, set: { value in
            guard let color = NSColor(value).usingColorSpace(.sRGB) else { return }
            var look = prefs.look
            look.red = Double(color.redComponent)
            look.green = Double(color.greenComponent)
            look.blue = Double(color.blueComponent)
            prefs.look = look
        })
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ step: Double,
                        _ text: @escaping (Double) -> String) -> some View {
        // Arrondi au pas voulu, sans les graduations que Slider affiche avec step
        let stepped = Binding(get: { value.wrappedValue }, set: { value.wrappedValue = ($0 / step).rounded() * step })
        return LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(value: stepped, in: range).frame(width: 190).accessibilityLabel(title)
                Text(text(value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary).frame(width: 66, alignment: .trailing)
            }
        }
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

    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }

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
        let label = script.components(separatedBy: "\n").first { $0.hasPrefix("VERSION=") }.map { String($0.dropFirst(8)) } ?? "\(latest)"
        guard latest > build else {
            if manual { say("MyNotch est à jour (version \(version)).") }
            return
        }
        // Une version qui n'a pas pu s'installer n'est pas retentee en boucle
        let store = UserDefaults.standard
        if !manual && store.integer(forKey: "triedBuild") == latest { return }
        store.set(latest, forKey: "triedBuild")
        install(script, latest)
        if manual { say("La version \(label) s'installe. MyNotch va redémarrer tout seul.") }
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
    // Le clavier n'est pris que pour ecrire une note
    var wantsKeyboard = false
    override var canBecomeKey: Bool { wantsKeyboard }
    override var canBecomeMain: Bool { false }
    // La fenetre prend le clavier avant de traiter le clic : un seul clic suffit pour ecrire
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, wantsKeyboard, !isKeyWindow { makeKey() }
        super.sendEvent(event)
    }
    // Sinon macOS repousse la fenetre sous la barre des menus
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let prefs = Prefs()
    private lazy var model = NotchModel(prefs: prefs)
    private let keys = MediaKeys()
    private let hotKey = HotKey()
    private let downloads = Downloads()
    private let sampler = NSColorSampler()
    private var tabWatch: AnyCancellable?
    private var lookWatch: AnyCancellable?
    private let settingsState = SettingsState()
    private let bluetooth = BluetoothWatch()
    private let privacy = PrivacyWatch()
    private var ticks = 0
    private var previewWatch: AnyCancellable?
    private var swipe = CGSize.zero
    private var swipeDone = false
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
        model.inbox.stop()
        model.music.stop()
    }

    @objc private func hourly() {
        model.weather.refresh(prefs)
        if prefs.autoUpdate { Updater.check(manual: false) }
    }

    @objc private func syncKeys() {
        if prefs.plainScreens != placedPlain { place() }
        if prefs.hotKey { hotKey.start() } else { hotKey.stop() }
        if prefs.showDownloads != downloads.active {
            if prefs.showDownloads { downloads.start() } else { downloads.stop() }
        }
        if prefs.showBluetooth != bluetooth.active {
            if prefs.showBluetooth { bluetooth.start() } else { bluetooth.stop() }
        }
        if prefs.showPrivacy { privacy.check() }
        // L'autorisation n'est demandee toute seule qu'une fois ; ensuite, depuis les Reglages
        let asked = Prefs.store.bool(forKey: "askedAccess")
        model.inbox.sync(prefs.showNotifications, hide: prefs.hideBanner, prompt: !asked)
        if prefs.showNotifications && !asked { Prefs.store.set(true, forKey: "askedAccess") }
        ticks += 1
        if ticks % 10 == 1 {
            // Les evenements sont relus toutes les cinq minutes
            if ticks % 100 == 1 { model.agenda.refresh() }
            model.agenda.checkSoon()
        }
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
            if model.isOpen { model.routes.volume = Double(volume) }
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
        hotKey.onPress = { [weak self] in self?.toggleFromKeyboard() }
        downloads.onFinish = { url in
            model.show(Notice(icon: "arrow.down.circle.fill", text: "Téléchargé", value: url.lastPathComponent, tint: .green), seconds: 4)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(unlocked), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil,
                                                            suspensionBehavior: .deliverImmediately)
        tabWatch = model.$tab.sink { [weak self] tab in
            DispatchQueue.main.async { self?.tabChanged(tab) }
        }
        // Regler l'encoche fermee la montre fermee, le reste la montre ouverte
        lookWatch = prefs.$look.dropFirst().sink { [weak self] look in
            guard let self = self, self.prefs.look != look else { return }
            let onlyClosed = self.prefs.look.sameOpenLook(as: look)
            DispatchQueue.main.async { if self.settingsState.previewOpen == onlyClosed { self.settingsState.previewOpen = !onlyClosed } }
        }
        previewWatch = settingsState.$previewOpen.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updatePreview() }
        }
        bluetooth.onChange = { name, connected, level in
            let value = level.map { "\($0) %" } ?? (connected ? "Connecté" : "Déconnecté")
            model.show(Notice(icon: "dot.radiowaves.right", text: name, value: value, tint: connected ? .blue : .gray), seconds: 3)
        }
        privacy.onUse = { camera in
            guard !(model.isOpen && model.tab == .mirror) else { return }
            model.show(Notice(icon: camera ? "video.fill" : "mic.fill", text: camera ? "Caméra" : "Micro", value: "Utilisé", tint: camera ? .green : .orange), seconds: 2.5)
        }
        model.inbox.onChange = { [weak self] in
            model.objectWillChange.send()
            DispatchQueue.main.async { self?.mouse(.mouseMoved) }
        }
        model.agenda.onSoon = { title, minutes in
            guard prefs.showEvents else { return }
            model.show(Notice(icon: "calendar", text: "Bientôt", value: "dans \(minutes) min", tint: .red, detail: title), seconds: 8)
        }
        model.clipboard.start()
        model.music.start()
        model.power.start()
        model.sound.start()
    }

    @objc private func unlocked() {
        guard prefs.showUnlock else { return }
        model.show(Notice(icon: "lock.open.fill", text: "Déverrouillé"), seconds: 2)
    }

    // Pendant les reglages, l'encoche reste visible, ouverte ou fermee selon le choix
    private func updatePreview() {
        guard settingsWindow?.isVisible == true, NSApp.isActive else { return }
        if settingsState.previewOpen {
            model.preview = .open
            open(nil)
        } else {
            close()
            model.preview = .closed
        }
    }

    private func endPreview() {
        guard model.preview != nil else { return }
        model.preview = nil
        close()
    }

    func windowWillClose(_ notification: Notification) { endPreview() }
    func windowDidBecomeKey(_ notification: Notification) { updatePreview() }
    func applicationDidResignActive(_ notification: Notification) { endPreview() }

    // MARK: Favoris
    private func addApp() {
        let picker = NSOpenPanel()
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.allowedContentTypes = [.application]
        picker.allowsMultipleSelection = true
        picker.prompt = "Ajouter"
        NSApp.activate(ignoringOtherApps: true)
        if picker.runModal() == .OK { picker.urls.forEach { model.launcher.add($0.path) } }
    }

    private func addSite() {
        let alert = NSAlert()
        alert.messageText = "Ajouter un site"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "exemple.fr"
        alert.accessoryView = field
        alert.addButton(withTitle: "Ajouter")
        alert.addButton(withTitle: "Annuler")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var text = field.stringValue.trimmingCharacters(in: .whitespaces)
        if !text.lowercased().hasPrefix("http") { text = "https://" + text }
        if let host = URL(string: text)?.host, host.contains(".") { model.launcher.add(text) }
    }

    // MARK: Outils
    private func pickColor() {
        close()
        sampler.show { [weak self] color in
            guard let color = color?.usingColorSpace(.sRGB) else { return }
            let code = String(format: "#%02X%02X%02X", Int((color.redComponent * 255).rounded()),
                              Int((color.greenComponent * 255).rounded()), Int((color.blueComponent * 255).rounded()))
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            DispatchQueue.main.async {
                self?.model.show(Notice(icon: "circle.fill", text: "Copié", value: code, tint: Color(nsColor: color)), seconds: 4)
            }
        }
    }

    // L'app Capture d'ecran d'Apple : aucune autorisation a donner
    private func capture() {
        close()
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app")
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    private func sleepScreen() {
        close()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        try? process.run()
    }

    private func toggleFromKeyboard() {
        if model.isOpen { close() } else { openFromMenu() }
    }

    private func tabChanged(_ tab: NotchTab) {
        if model.isOpen && tab == .notes {
            model.notes.refresh()
            panel?.wantsKeyboard = true
        } else {
            releaseKeyboard()
        }
    }

    // Rend le clavier a l'app qui l'avait
    private func releaseKeyboard() {
        guard let panel = panel, panel.wantsKeyboard else { return }
        panel.wantsKeyboard = false
        if panel.isKeyWindow {
            panel.makeFirstResponder(nil)
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    // Deux doigts : cote pour changer de morceau, haut pour fermer
    private func scroll(_ event: NSEvent) {
        guard prefs.gestures, event.hasPreciseScrollingDeltas, event.momentumPhase == [] else { return }
        if event.phase == .began {
            swipe = .zero
            swipeDone = false
        }
        guard !swipeDone else { return }
        let direction: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        swipe.width += event.scrollingDeltaX * direction
        swipe.height += event.scrollingDeltaY * direction
        if swipe.height < -30, model.inbox.hovering {
            swipeDone = true
            model.inbox.fold()
        } else if abs(swipe.width) > 70, abs(swipe.width) > abs(swipe.height) * 1.5 {
            guard !model.isOpen || model.tab == .home, model.music.hasTrack else { return }
            swipeDone = true
            if swipe.width < 0 { model.music.next() } else { model.music.previous() }
            if prefs.haptics { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        } else if swipe.height < -60, abs(swipe.height) > abs(swipe.width) * 1.5, model.isOpen, model.tab == .home {
            swipeDone = true
            close()
        } else if swipe.height > 40, !model.isOpen {
            swipeDone = true
            open(nil)
        }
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
        window.becomesKeyOnlyIfNeeded = false
        let actions = NotchActions(open: { [weak self] tab in self?.open(tab) },
                                   close: { [weak self] in self?.close() },
                                   settings: { [weak self] in self?.showSettings() },
                                   addApp: { [weak self] in self?.addApp() },
                                   addSite: { [weak self] in self?.addSite() },
                                   pick: { [weak self] in self?.pickColor() },
                                   capture: { [weak self] in self?.capture() },
                                   sleepScreen: { [weak self] in self?.sleepScreen() })
        let view = NotchHostingView(rootView: RootView(model: model, prefs: prefs, actions: actions))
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
        let width = NotchModel.baseWidth * NotchModel.maxScale + 120
        let height = model.notch.height + NotchModel.openContent * NotchModel.maxScale + 190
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
        if let wheel = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            if let self = self, event.window === self.panel { self.scroll(event) }
            return event
        }) { monitors.append(wheel) }
    }

    // Zone visible de l'encoche, a l'ecran
    private func area(margin: CGFloat) -> NSRect {
        let size = model.size
        return NSRect(x: screenFrame.midX - size.width / 2 - margin, y: screenFrame.maxY - size.height - margin,
                      width: size.width + margin * 2, height: size.height + margin + 4)
    }

    // Carte de notification, sous l'encoche, avec l'espace qui les separe
    private var islandArea: NSRect {
        guard model.inbox.expanded, !model.inbox.messages.isEmpty else { return .zero }
        let height = model.inbox.cardHeight + IslandView.gap
        return NSRect(x: screenFrame.midX - IslandView.width / 2, y: screenFrame.maxY - model.size.height - height,
                      width: IslandView.width, height: height)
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
        let onCard = islandArea.contains(point)
        if panel.ignoresMouseEvents == (inside || onCard) { panel.ignoresMouseEvents = !(inside || onCard) }
        model.inbox.hovering = onCard
        if onCard && !inside {
            openWork?.cancel()
            openWork = nil
            closeWork?.cancel()
            closeWork = nil
            if model.hovering { model.hovering = false }
        } else if inside {
            waitingForMouse = false
            closeWork?.cancel()
            closeWork = nil
            if !model.isOpen {
                if !model.hovering { model.hovering = true }
                if prefs.openOnHover, model.preview == nil, NSEvent.pressedMouseButtons == 0 { scheduleOpen() }
            }
        } else {
            openWork?.cancel()
            openWork = nil
            if model.hovering { model.hovering = false }
            if model.preview != nil { return }
            // Mode clic : l'encoche reste ouverte jusqu'a ce qu'on la referme
            if !prefs.openOnHover && !(prefs.closeOutside && type == .leftMouseDown) { return }
            if waitingForMouse && type != .leftMouseDown { return }
            if panel.isKeyWindow && type != .leftMouseDown { return }
            if model.isOpen, closeWork == nil, draggingFile || waitingForMouse || panel.isKeyWindow || !prefs.openOnHover || NSEvent.pressedMouseButtons == 0 { scheduleClose() }
        }
    }

    private func scheduleOpen() {
        guard openWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.openWork = nil
            self?.open(nil)
        }
        openWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + prefs.openDelay, execute: work)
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
        if model.tab != .home, prefs.hiddenTabs.contains(model.tab.rawValue) { model.tab = .home }
        guard !model.isOpen else { return }
        model.shelf.refresh()
        model.agenda.refresh()
        model.notes.refresh()
        model.routes.refresh()
        model.launcher.refresh()
        if !model.inbox.messages.isEmpty { model.inbox.expand(6) }
        model.weather.refresh(prefs)
        model.hovering = false
        model.isOpen = true
        panel?.ignoresMouseEvents = false
        tabChanged(model.tab)
        if prefs.haptics { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
    }

    private func close() {
        waitingForMouse = false
        releaseKeyboard()
        model.isOpen = false
        // La camera ne se rallume jamais toute seule a l'ouverture suivante
        if model.tab == .mirror { model.tab = .home }
        panel?.ignoresMouseEvents = true
    }

    // MARK: Barre des menus
    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // Meme famille que MyDock : une encoche accrochee a sa barre, avec trois widgets
        let symbol = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            NSBezierPath(roundedRect: NSRect(x: 0.5, y: 14, width: 17, height: 1.8), xRadius: 0.9, yRadius: 0.9).fill()
            let body = NSBezierPath()
            body.move(to: NSPoint(x: 1.8, y: 14.6))
            body.line(to: NSPoint(x: 1.8, y: 6.6))
            body.appendArc(withCenter: NSPoint(x: 5.2, y: 6.6), radius: 3.4, startAngle: 180, endAngle: 270)
            body.line(to: NSPoint(x: 12.8, y: 3.2))
            body.appendArc(withCenter: NSPoint(x: 12.8, y: 6.6), radius: 3.4, startAngle: 270, endAngle: 360)
            body.line(to: NSPoint(x: 16.2, y: 14.6))
            body.close()
            for (x, width, height) in [(CGFloat(3.7), CGFloat(2.2), CGFloat(2.2)), (6.9, 4.2, 4.6), (12.1, 2.2, 2.2)] {
                body.append(NSBezierPath(roundedRect: NSRect(x: x, y: 5.5, width: width, height: height), xRadius: 0.8, yRadius: 0.8))
            }
            body.windingRule = .evenOdd
            body.fill()
            return true
        }
        symbol.isTemplate = true
        symbol.accessibilityDescription = "MyNotch"
        item.button?.image = symbol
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
        if settingsWindow == nil {
            let controller = NSHostingController(rootView: SettingsView(prefs: prefs, weather: model.weather, state: settingsState, clipboard: model.clipboard, inbox: model.inbox))
            let window = NSWindow(contentViewController: controller)
            window.title = "Réglages de MyNotch"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            settingsWindow = window
        }
        // Sous l'encoche ouverte, pour voir l'apercu pendant les reglages
        if let window = settingsWindow, !window.isVisible {
            window.setContentSize(NSSize(width: 500, height: 520))
            let screen = panel?.screen ?? NSScreen.main
            let area = screen?.visibleFrame ?? .zero
            let top = (screen?.frame.maxY ?? 0) - model.notch.height - NotchModel.openContent * NotchModel.maxScale - 20
            let y = max(area.minY, top - window.frame.height)
            window.setFrameOrigin(NSPoint(x: area.midX - window.frame.width / 2, y: y))
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in self?.updatePreview() }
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
  <key>NSAppSleepDisabled</key><true/>
  <key>NSCameraUsageDescription</key><string>Pour le miroir dans l'encoche. Rien n'est enregistré.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Pour afficher tes prochains événements dans l'encoche.</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>Pour afficher et cocher tes rappels dans l'encoche.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Pour annoncer les appareils connectés.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Pour annoncer la fin d'un téléchargement.</string>
</dict>
</plist>
PLIST

/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$NEW/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$NEW/Contents/Info.plist"

mkdir -p "$NEW/Contents/Resources"
base64 -D > "$NEW/Contents/Resources/MyNotch.icns" <<'ICONE'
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
bJRAucQAmEvwDef9pk2bPrR8+bK/BsAsMznC0xFECZASlpmEomh89WWXfmXr1lealyxZdr/9KXc1
zlg59FbloACYS+jTZffrr3/+3Llzb5NSwMri60vpKS5dnMVVI4hRk9Hfe9ufR5RNMwlFVdnChYs/
tev11yPnzZ9/t0v4nb8uuRIotQvAXJH+dNm06Q8fPnfu3NukyC78BFEJWKYJKQTmzJ374S1bNn/U
086NcggMlloBaF7h/81vfvOe5cvf8lkpBSzrbIWfUaFShDJyLMuElAJLliy74+mnn77e295tGSgZ
pXQBNG+A5Cc/efjSK6644iuQko2m5ycXgCgnLNOEqmrssssu/YeHHnrgxAc+8MEXXB87CUlKYuqW
ygJQXCaQAcC49tprJr7//evuAqRijijgRxDlj92mlRtuuPFb1157zUTX9HYn/lWSGYOlUADMJfgB
AAFN04IPPPDwfymcB1PR/uGG+WgYkCgFo2uXlpmEwpXAAw88/H1N04JZ1rj4bruWQgFo3kDIrl2v
fzESqZlpWskCZeEpta9IpTrL6JBSwrSSiERqZuzatfMLntEvoxTxAL8VgOKJgBrf//79F50z85zr
hJWKmBaC0k8ZpVKNpRBIISAsEzNnnvP++++/d4XHGjb8dgX8VADMs5bfCIVCwZtuvOVfJCQzTTPr
2Gq+hTwAoui42tho2qq9hoV94JYPftXlCuilGBr0UwF4E3oYGze+9IlAMDgu26Ke0VFqU5FKdZbC
YZomAsFg85YtW/4yS6Ib31wBvxQAd0f8Aejveec7x8+fv+AWYVkFM/0dSm0qUqnOUkhSroCFBfPn
f/C9733vRK98+CWbfimAQem8vveDH/yLwrlqnvVkH4KobEzLBOdcvffee/+xVFaAHwrAnbNfB6Cv
W7du0rhx45ZbljV4EnVBKLWpSKU6S4GREpZlYUJz84Vr166dnCW9fdHl0y8FkHFjd911198xxnhq
qu9ox/wp8keUgsK0W8sywRjjd9/975/z7HGh+zFTt9gX4B7h19esuaxh0qRJFw0If+EptL9GEMVD
whImJk1queTKt7+98amnn3b2GnCUgFnMxKLFtgCcDTtURxHcd9/3PsU5UyxBWX0IAgAsywLnTPmP
+/7jE25ZcclO0SjmyZnH99cA8ClTplwqiub7uy9NEBWClBCWhalTp10O4GtZ9rksWkLRYloAg3bq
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
5EP8EKcSUbBnAkDkDbUkAE7XExERERERERERERERERERERERERERERERERERERERERERERERERER
ERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERER
ERERERERERERERERERERERERERERERERERERERERERERERERAf8P8u6IIYY9IgwAAAAASUVORK5C
YIJpYzA5AABvW4lQTkcNChoKAAAADUlIRFIAAAIAAAACAAgGAAAA9HjU+gAAAAZiS0dEAP8A/wD/
oL2nkwAAIABJREFUeJzsvXmcG0eZ//+p6pZGc3vuwzOe8X07cewcjhPHcU7ngEAOdmHD9eNcsgd7
8132AJZlWQjs97vLtcsuu7BAIISEOJcTQkISQiAXJMGJ8X3f9tgz45mR1F2/P1ottVotjTSjGbVa
n/e8aiS1pFb1UfV86qmnqgBCCCGEEEIIIYQQQgghhBBCCCGEEEIIIYQQQgghhBBCCCGEEEIIIYQQ
QgghhBBCCCGEEEIIIYQQQgghhBBCCCGEEEIIIYQQQgghhBBCCCGEEEIIIYQQQgghhBBCCCGEEEII
IYQQQgghhBBCCCGEEEIIIYQQQgghhBBCCCGEEEIIIYQQQgghhBBCCCGEEEIIIYQQQgghhBBCCCGE
EEIIIYQQQgghhBBCCCGEEEIIIYQQQgghhBBCCCGEEEIIIYQQQgghhBBCCCGEEEIIIYQQQgghhBBC
CCElRpQ6A8QXiHGe8z4hpPxQrsdcz0kFwoq9snAadGdyb/P6PCGkvMgmAJTrPa9tpAJgxR5cnMZb
ehh9CgBCgs1EBIAzmRQFwYYVe3Cwr6X0MPoUAIRUHsUSAM7npsc+SZnCir28cRt4mcXwUwAQUnkU
SwC4hYDXdlKGsGIvP4TL2EsPQ1+oFwAUAIQEjskIgGytf/ej6RIFFANlBCv28iCb0Xcb/1wCIJcI
AAUAIYFjogLAzPLabfi9RADFQBnBit3f2EZbK9D452r5u1/jmmuun1tfX3tFb0/PnNa2tp7R0bFZ
tbU1oUikOhyJhEO6HtaqqsLCNE1RVVUFKQUUizYhvkEIAdM0MTY2Bk1KNRaNqlgsZoyOjkXHxkZi
w0NnY6Fw1d6TJ47tP3DwwPaBgTOPP/row7sSX8/H+I/X8ndvMxLbDQoB/0IB4D9sw+xl9LUcngD3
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
NQGwdxUwASDytmNJACr18bvN7a+lK8Bk4G8s/BBvbKKqgFPQd1oxsNKMAdieg8tX+2sjosYgCqz2
wC9q5UMQ7CtN97MHd9E5azLAoN+g+CHuDZIg2FezZHA10wXBBIDI8+YiARAlAW4JgFsXAFv7HsAP
ce9xSgbsSUC13QBgAkDkeXOVAFQK/JUqAQz6HsIPcW+zB3en8n+ltQIg+B5MAIg8o5oEAFUGf6fA
L2r9M+h7GD/E/aP0XtbS+mcCQOQPxzMBYMD3CX6I+5c1eDMBIPK3+UwAnP588jh+iDcXUbBnAkDk
fXOVADj9WeRD/BCnElGwZwJA5A21JABO1xMRERERERERERERERERERERERERERERERERERERERER
ERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERERER
EREREREREREREREREREREREREREREREREREREREREREREREREREREREREQH/D/LuiCGGPSIMAAAA
AElFTkSuQmCCaWMxMAAA9FSJUE5HDQoaCgAAAA1JSERSAAAEAAAABAAIBgAAAH8dK4MAAAAGYktH
RAD/AP8A/6C9p5MAACAASURBVHic7N13nBvVufDx54zK7mp78zZ7bdx7AQw2NmDTDNhgMGBwQicO
ARJS3nQSEhJaCCkkQC7JJaEFyA09EHIplzRKgFCCqQab4m6vvbbX9hZp5v1DW6TRjDSSRrsqv+/n
M15pNBrJ2hntPM95zjkiAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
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
AAAAAIAI/w/eE6RRtBCFIgAAAABJRU5ErkJggg==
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
