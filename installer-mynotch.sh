#!/bin/bash
# MyNotch : compile et installe une encoche interactive pour Mac.
# Installe uniquement dans ~/Applications/MyNotch.app
# Desinstaller : quitter MyNotch puis mettre ce fichier .app a la corbeille.
set -euo pipefail
BUILD=10
VERSION=1.6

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
    case music, alerts, day, month, reminders, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .music: return "Musique"
        case .alerts: return "Dernières notifications"
        case .day: return "Journée et événements"
        case .month: return "Calendrier du mois"
        case .reminders: return "Rappels"
        case .none: return "Rien"
        }
    }
}

// Raccourci clavier qui ouvre l'encoche
enum Shortcut: String, CaseIterable, Identifiable {
    case controlOptionN, controlOptionSpace, controlOptionM, optionSpace, commandShiftN
    var id: String { rawValue }
    var title: String {
        switch self {
        case .controlOptionN: return "⌃⌥N"
        case .controlOptionSpace: return "⌃⌥Espace"
        case .controlOptionM: return "⌃⌥M"
        case .optionSpace: return "⌥Espace"
        case .commandShiftN: return "⌃⌘N"
        }
    }
    var code: Int {
        switch self {
        case .controlOptionN, .commandShiftN: return kVK_ANSI_N
        case .controlOptionM: return kVK_ANSI_M
        default: return kVK_Space
        }
    }
    var keys: Int {
        switch self {
        case .optionSpace: return optionKey
        case .commandShiftN: return controlKey | cmdKey
        default: return controlKey | optionKey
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
    @Published var appleCenter = Prefs.flag("appleCenter", true) { didSet { Prefs.store.set(appleCenter, forKey: "appleCenter") } }
    @Published var alertContent = Prefs.flag("alertContent", true) { didSet { Prefs.store.set(alertContent, forKey: "alertContent") } }
    @Published var alertBell = Prefs.flag("alertBell", true) { didSet { Prefs.store.set(alertBell, forKey: "alertBell") } }
    @Published var alertSeconds: Double = Prefs.store.object(forKey: "alertSeconds") as? Double ?? 7 { didSet { Prefs.store.set(alertSeconds, forKey: "alertSeconds") } }
    @Published var alertWidth: Double = Prefs.store.object(forKey: "alertWidth") as? Double ?? 372 { didSet { Prefs.store.set(alertWidth, forKey: "alertWidth") } }
    @Published var alertLines: Double = Prefs.store.object(forKey: "alertLines") as? Double ?? 2 { didSet { Prefs.store.set(alertLines, forKey: "alertLines") } }
    @Published var liveEvent = Prefs.flag("liveEvent", true) { didSet { Prefs.store.set(liveEvent, forKey: "liveEvent") } }
    @Published var eventMinutes: Double = Prefs.store.object(forKey: "eventMinutes") as? Double ?? 15 { didSet { Prefs.store.set(eventMinutes, forKey: "eventMinutes") } }
    @Published var keepScreenshots = Prefs.flag("keepScreenshots", false) { didSet { Prefs.store.set(keepScreenshots, forKey: "keepScreenshots") } }
    @Published var hideFullscreen = Prefs.flag("hideFullscreen", false) { didSet { Prefs.store.set(hideFullscreen, forKey: "hideFullscreen") } }
    @Published var alertModes: [String: String] = Prefs.store.dictionary(forKey: "alertModes") as? [String: String] ?? [:] { didSet { Prefs.store.set(alertModes, forKey: "alertModes") } }
    @Published var alertApps: [String] = Prefs.store.stringArray(forKey: "alertApps") ?? [] { didSet { Prefs.store.set(alertApps, forKey: "alertApps") } }
    // Vide : l'ecran a encoche ; « main » : l'ecran principal ; sinon le nom de l'ecran
    @Published var screenName: String = Prefs.store.string(forKey: "screenName") ?? "" { didSet { Prefs.store.set(screenName, forKey: "screenName") } }
    @Published var shortcut = Shortcut(rawValue: Prefs.store.string(forKey: "shortcut") ?? "") ?? .controlOptionN { didSet { Prefs.store.set(shortcut.rawValue, forKey: "shortcut") } }
    @Published var mainWidget = SideWidget(rawValue: Prefs.store.string(forKey: "mainWidget") ?? "") ?? .music { didSet { Prefs.store.set(mainWidget.rawValue, forKey: "mainWidget") } }
    @Published var themes: [String: Look] = (try? JSONDecoder().decode([String: Look].self, from: Prefs.store.data(forKey: "themes") ?? Data())) ?? [:] {
        didSet { if let data = try? JSONEncoder().encode(themes) { Prefs.store.set(data, forKey: "themes") } }
    }
    func alertMode(_ app: String) -> AlertMode { AlertMode(rawValue: alertModes[app] ?? "") ?? .notch }
    // Le centre d'Apple ne peut etre remplace que si MyNotch gere ses bannieres
    var usesAppleCenter: Bool { appleCenter || !hideBanner || !showNotifications }
    @Published var sideWidget = SideWidget(rawValue: Prefs.store.string(forKey: "sideWidget") ?? "") ?? .day { didSet { Prefs.store.set(sideWidget.rawValue, forKey: "sideWidget") } }
    @Published var tabOrder: [String] = Prefs.store.stringArray(forKey: "tabOrder") ?? [] { didSet { Prefs.store.set(tabOrder, forKey: "tabOrder") } }
    @Published var autoUpdate = Prefs.flag("autoUpdate", true) { didSet { Prefs.store.set(autoUpdate, forKey: "autoUpdate") } }
    @Published var city: String = Prefs.store.string(forKey: "city") ?? "Lyon" { didSet { Prefs.store.set(city, forKey: "city") } }
    @Published var latitude: Double = Prefs.store.object(forKey: "latitude") as? Double ?? 45.76 { didSet { Prefs.store.set(latitude, forKey: "latitude") } }
    @Published var longitude: Double = Prefs.store.object(forKey: "longitude") as? Double ?? 4.84 { didSet { Prefs.store.set(longitude, forKey: "longitude") } }
}

// MARK: - Etats de l'encoche
enum NotchTab: String, CaseIterable, Identifiable {
    case home, alerts, files, clipboard, notes, apps, timer, weather, tools, mirror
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
    static let bar: [NotchTab] = [.home, .alerts, .files, .clipboard, .notes, .apps, .timer, .weather, .tools]

    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .alerts: return "bell.fill"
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
        case .alerts: return "Notifications"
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
    case event      // rendez-vous qui approche
    case download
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
    let downloads = Downloads()
    let screenshots = Screenshots()
    lazy var routes = AudioRoutes(sound: sound)

    @Published var preview: PreviewMode?
    @Published var isOpen = false
    // Un fichier est en train d'etre glisse pres de l'encoche
    @Published var fileDrag = false
    // Une app est en plein ecran : l'encoche fermee s'efface
    @Published var fullscreen = false
    var concealed: Bool { fullscreen && !isOpen && notice == nil && preview == nil }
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
        let tabs = CGFloat(NotchTab.visible(prefs).count) * 27 + 20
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
        if prefs.alertBell && !inbox.messages.isEmpty && !inbox.expanded { return .waiting }
        if countdown.isActive { return .timer }
        if prefs.liveEvent && agenda.next != nil { return .event }
        if prefs.showDownloads && downloads.current != nil { return .download }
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
        case .timer, .event, .download: return 60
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
    @Published var overKeep = false
    @Published var overSend = false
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

    // Prochain rendez-vous assez proche pour s'afficher dans l'encoche fermee
    private(set) var next: (title: String, start: Date)?
    var onChange: (() -> Void)?
    var nextText: String { next.map { "\(max(1, Int(($0.start.timeIntervalSinceNow / 60).rounded(.up)))) min" } ?? "" }

    func updateNext(_ minutes: Double) {
        let had = next != nil
        next = soon.first { $0.2.timeIntervalSinceNow > 0 && $0.2.timeIntervalSinceNow <= minutes * 60 }.map { ($0.1, $0.2) }
        if had || next != nil { onChange?() }
    }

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

    // Fichier en train d'arriver : part connue (Safari) ou taille deja recue
    private(set) var current: (name: String, part: Double?, bytes: Int64)?
    var onChange: (() -> Void)?
    private var ticker: Timer?
    private static let endings = [".crdownload", ".download", ".part", ".opdownload"]

    var text: String {
        guard let current = current else { return "" }
        if let part = current.part { return "\(Int(part * 100)) %" }
        return current.bytes < 1_000_000_000 ? "\(current.bytes / 1_000_000) Mo" : String(format: "%.1f Go", Double(current.bytes) / 1_000_000_000)
    }

    private func follow() {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { name in Downloads.endings.contains { name.hasSuffix($0) } }
        var latest: (name: String, part: Double?, bytes: Int64)?
        for name in names {
            var path = folder + "/" + name
            var part: Double?
            // Safari range le fichier et son avancement dans un dossier
            if let info = NSDictionary(contentsOfFile: path + "/Info.plist") {
                let done = (info["DownloadEntryProgressBytesSoFar"] as? NSNumber)?.doubleValue ?? 0
                let total = (info["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.doubleValue ?? 0
                if total > 0 { part = min(1, done / total) }
                path += "/" + (name as NSString).deletingPathExtension
            }
            guard let facts = try? FileManager.default.attributesOfItem(atPath: path),
                  let date = facts[.modificationDate] as? Date, Date().timeIntervalSince(date) < 15 else { continue }
            latest = (name, part, (facts[.size] as? NSNumber)?.int64Value ?? 0)
        }
        let changed = current != nil || latest != nil
        current = latest
        if latest == nil {
            ticker?.invalidate()
            ticker = nil
        } else if ticker == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in DispatchQueue.main.async { self?.follow() } }
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        }
        if changed { onChange?() }
    }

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
        ticker?.invalidate()
        ticker = nil
        current = nil
    }

    // Les fichiers en cours portent une extension provisoire selon le navigateur
    private func list() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.filter { name in
            !name.hasPrefix(".") && !Downloads.endings.contains { name.hasSuffix($0) }
        }
    }

    private func changed() {
        follow()
        let now = Set(list())
        let fresh = now.subtracting(known)
        known = now
        guard let name = fresh.sorted().first else { return }
        onFinish?(URL(fileURLWithPath: folder + "/" + name))
    }
}

// MARK: - Captures d'ecran
final class Screenshots {
    private var source: DispatchSourceFileSystemObject?
    private var known = Set<String>()
    var onNew: ((URL) -> Void)?
    var active: Bool { source != nil }

    // Dossier choisi dans l'app Capture d'ecran, sinon le Bureau
    private let folder: String = {
        let chosen = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") ?? ""
        return chosen.isEmpty ? NSHomeDirectory() + "/Desktop" : (chosen as NSString).expandingTildeInPath
    }()

    private func list() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") })
    }

    func start() {
        guard source == nil else { return }
        let descriptor = open(folder, O_EVTONLY)
        guard descriptor >= 0 else { return }
        known = list()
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

    private func changed() {
        let now = list()
        let fresh = now.subtracting(known)
        known = now
        for name in fresh {
            let path = folder + "/" + name
            // macOS marque ses captures juste apres les avoir ecrites
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                if getxattr(path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0 { self?.onNew?(URL(fileURLWithPath: path)) }
            }
        }
    }
}

// MARK: - Raccourci clavier global
final class HotKey {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var onPress: (() -> Void)?

    private var current: Shortcut?

    func start(_ shortcut: Shortcut) {
        if current != shortcut { stop() }
        guard key == nil else { return }
        current = shortcut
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
        RegisterEventHotKey(UInt32(shortcut.code), UInt32(shortcut.keys), id, GetApplicationEventTarget(), 0, &key)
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
enum AlertMode: String, CaseIterable, Identifiable {
    case notch, apple, silent
    var id: String { rawValue }
    var title: String {
        switch self {
        case .notch: return "Dans l'encoche"
        case .apple: return "Bannière d'Apple"
        case .silent: return "Historique seul"
        }
    }
}

struct Message: Identifiable {
    // Le meme contenu, meme si Apple change son identifiant
    var key: String { [app, title, subtitle, body].joined(separator: "|") }
    struct Action: Identifiable {
        let id: String
        let label: String
    }

    let id: String
    let app: String
    let title: String
    let subtitle: String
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
    // Souris dessus : la carte s'agrandit pour tout lire
    @Published var reading = false
    // Deplacement en cours, au doigt ou a la souris
    @Published var shift = CGSize.zero
    var dragging = false
    var hovering = false
    private var peeking = false
    // Centre de notifications d'Apple ouvert, et depuis quand
    private var centerShown = false
    private var centerSince = Date.distantPast
    private var holdUntil = Date.distantPast
    // Faux : le geste et l'horloge ouvrent le centre dans l'encoche
    var appleCenter = true
    var onCenter: ((Bool) -> Void)?
    var mode: (String) -> AlertMode = { _ in .notch }
    var onApp: ((String) -> Void)?
    var seconds = 7.0
    // Tout ce qui est arrive depuis l'ouverture de MyNotch, en memoire seulement
    @Published var history: [Message] = []
    @Published var filter: String?
    private var cleared = Set<String>()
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

    // La fenetre d'Apple reste garee hors de l'ecran, meme vide : la prochaine banniere y nait sans etre vue.
    // Elle ne revient que pour le centre de notifications d'Apple ou une app reglee sur « Apple ».
    private func scan() {
        guard let application = application else { return }
        let now = Date()
        var open = peeking
        var found: [Message] = []
        var dialogs: [AXUIElement] = []
        for window in value(application, "AXWindows") as? [AXUIElement] ?? [] {
            // Les widgets du bureau sont aussi des fenetres de cette app : on n'y touche pas
            guard value(window, "AXSubrole") as? String == "AXSystemDialog" else { continue }
            watch(window)
            dialogs.append(window)
            var banners: [AXUIElement] = []
            var panelOpen = false
            explore(window, 0, &banners, &panelOpen)
            if panelOpen { open = true }
            found += banners.compactMap { read($0) }
        }
        if open != centerShown {
            centerShown = open
            if open { centerSince = now }
            if !appleCenter { onCenter?(open) }
        }
        let native = found.contains { mode($0.app) == .apple }
        if !hidesBanner || (open && appleCenter) || (native && !open) {
            restore()
            holdUntil = now.addingTimeInterval(0.8)
        } else if now > holdUntil || found.contains(where: { mode($0.app) == .notch }) {
            dialogs.forEach { hide($0) }
        } else {
            // Laisse finir l'animation de fermeture d'Apple avant de ranger sa fenetre
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { [weak self] in self?.scan() }
        }
        receive(found, listed: open)
    }

    // Clics de Tom : l'horloge ouvre ou ferme le centre, un clic ailleurs le ferme
    func clicked(_ point: NSPoint, _ screen: NSRect) {
        guard application != nil else { return }
        let before = peeking
        if point.y > screen.maxY - 40 && point.x > screen.maxX - 170 {
            peeking.toggle()
        } else if !appleCenter || point.x < screen.maxX - 400 || point.y > screen.maxY - 24 {
            peeking = false
        }
        guard before != peeking else { return }
        // A la fermeture, laisse finir l'animation d'Apple
        for delay in peeking ? [0.02, 0.2] : [0.4] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.scan() } }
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
        guard depth < 8 else { return [] }
        let role = value(element, "AXRole") as? String ?? ""
        if ["AXStaticText", "AXTextArea", "AXHeading"].contains(role) {
            for name in ["AXValue", "AXTitle", "AXDescription"] {
                if let text = value(element, name) as? String, !text.isEmpty { return [(value(element, "AXIdentifier") as? String ?? "", text)] }
            }
        }
        return children(element).flatMap { texts($0, depth + 1) }
    }

    private func actionNames(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        AXUIElementCopyActionNames(element, &names)
        return names as? [String] ?? []
    }

    private static let closeWords = ["close", "clear", "clear all", "dismiss", "fermer", "effacer", "tout effacer", "ignorer"]

    private func read(_ banner: AXUIElement) -> Message? {
        let lines = texts(banner)
        // La description resume tout : « Mail, Expediteur, Objet, Debut du message »
        let label = value(banner, "AXDescription") as? String ?? ""
        let app = label.components(separatedBy: ", ").first ?? ""
        guard let title = lines.first(where: { $0.0 == "title" })?.1 ?? lines.first(where: { $0.1 != app })?.1 ?? (label.isEmpty ? nil : label) else { return nil }
        let subtitle = lines.first { $0.0 == "subtitle" }?.1 ?? ""
        // Tout le reste compte : chaque app nomme ses textes a sa facon
        var body = lines.filter { $0.0 != "title" && $0.0 != "subtitle" && $0.0 != "date" && $0.1 != title && $0.1 != app }.map { $0.1 }.joined(separator: "\n")
        if body.isEmpty, label.count > app.count + 2 {
            var rest = String(label.dropFirst(app.count + 2))
            for part in [title, subtitle] where !part.isEmpty && rest.hasPrefix(part) {
                rest = String(rest.dropFirst(part.count))
                if rest.hasPrefix(", ") { rest = String(rest.dropFirst(2)) }
            }
            if rest != title { body = rest }
        }
        let mark = value(banner, "AXIdentifier") as? String ?? ""
        let id = UUID(uuidString: mark) == nil ? mark + title : mark
        // Le texte arrive parfois en deux temps : on ne garde l'ancienne lecture que si rien n'a change
        if let known = (messages + history).first(where: { $0.id == id }), known.title == title, known.subtitle == subtitle, known.body == body { return known }
        var close: String?
        var actions: [Message.Action] = []
        // Format : « Name:Fermer », puis des lignes techniques
        for raw in actionNames(banner) where raw.hasPrefix("Name:") {
            let name = String(raw.dropFirst(5).split(separator: "\n").first ?? "")
            let small = name.lowercased().precomposedStringWithCanonicalMapping
            if Inbox.closeWords.contains(small) { close = close ?? raw; continue }
            if small.contains("detail") || small.contains("détail") { continue }
            actions.append(Message.Action(id: raw, label: name))
        }
        let kind = value(banner, "AXSubrole") as? String ?? ""
        let bundle = Inbox.find(app)
        let report = "genre \(kind), textes \(lines.map { "\($0.0.isEmpty ? "sans nom" : $0.0):\($0.1.count)" }.joined(separator: " ")), description \(label.count), actions \(actions.count), fermer \(close != nil)"
        // Structure seulement, jamais le contenu
        UserDefaults.standard.set("\(app) : \(report)", forKey: "notificationReport")
        return Message(id: id, app: app, title: title, subtitle: subtitle, body: body, icon: bundle.map { NSWorkspace.shared.icon(forFile: $0.path) },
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
    // listed : liste du centre d'Apple, pas une banniere
    private func receive(_ found: [Message], listed: Bool) {
        let now = Date()
        let fresh = found.filter { now.timeIntervalSince(seen[$0.id] ?? .distantPast) > 8 }
        for item in found { seen[item.id] = now }
        seen = seen.filter { now.timeIntervalSince($0.value) < 60 }
        // Mise a jour sur place quand le texte se complete
        for item in found {
            if let index = messages.firstIndex(where: { $0.id == item.id }), messages[index].date != item.date { messages[index] = item }
            if let index = history.firstIndex(where: { $0.id == item.id }), history[index].date != item.date { history[index] = item }
        }
        for item in fresh.reversed() where !(listed && cleared.contains(item.key)) && !history.contains(where: { $0.key == item.key && (listed || $0.id == item.id) }) {
            history.insert(item, at: 0)
            onApp?(item.app)
        }
        if history.count > 80 { history.removeLast(history.count - 80) }
        // Ce qui etait deja dans la liste d'Apple n'est pas nouveau
        if listed && (appleCenter || now.timeIntervalSince(centerSince) < 1.5) { return }
        let cards = fresh.filter { item in mode(item.app) == .notch && !messages.contains { $0.id == item.id } }
        guard !cards.isEmpty else { return }
        messages.insert(contentsOf: cards, at: 0)
        if messages.count > 20 { messages.removeLast(messages.count - 20) }
        expand(seconds)
    }

    // MARK: Centre dans l'encoche
    var shownHistory: [Message] { filter == nil ? history : history.filter { $0.app == filter } }
    var apps: [String] {
        var list: [String] = []
        for item in history where !list.contains(item.app) { list.append(item.app) }
        return list
    }

    func forget(_ message: Message) {
        cleared.insert(message.key)
        history.removeAll { $0.id == message.id }
        if let filter = filter, !history.contains(where: { $0.app == filter }) { self.filter = nil }
        if value(message.element, "AXRole") != nil { close(message) } else { drop(message) }
    }

    func forgetShown() { shownHistory.forEach { forget($0) } }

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
        if (hovering || dragging) && expanded { shownUntil = max(shownUntil, Date().addingTimeInterval(1.5)) }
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

    private func drop(_ message: Message) {
        guard messages.contains(where: { $0.id == message.id }) else { return }
        seen[message.id] = Date()
        messages.removeAll { $0.id == message.id }
        if messages.isEmpty { expanded = false }
        dragging = false
        reading = false
        onChange?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            if self?.dragging == false { self?.shift = .zero }
        }
    }

    // Range la carte : la notification reste dans le centre de notifications d'Apple
    func stow(_ message: Message) { drop(message) }
    func stowAll() { messages.forEach { drop($0) } }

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
        history.removeAll { $0.id == message.id }
        cleared.insert(message.key)
        if let name = message.close { AXUIElementPerformAction(message.element, name as CFString) }
        drop(message)
        // Toujours la chez Apple : on essaie son bouton Fermer
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self = self, self.value(message.element, "AXRole") != nil else { return }
            if let button = self.closeButton(message.element) { AXUIElementPerformAction(button, "AXPress" as CFString) }
        }
    }

    private func closeButton(_ element: AXUIElement, _ depth: Int = 0) -> AXUIElement? {
        guard depth < 8 else { return nil }
        if value(element, "AXRole") as? String == "AXButton" {
            let names = ["AXTitle", "AXDescription"].compactMap { value(element, $0) as? String }.map { $0.lowercased() }
            if names.contains(where: { Inbox.closeWords.contains($0) }) { return element }
        }
        for child in children(element) {
            if let found = closeButton(child, depth + 1) { return found }
        }
        return nil
    }

    // MARK: Geste pour ranger, vers le haut ou vers la droite
    func drag(_ value: CGSize) {
        dragging = true
        // Dans les autres sens, la carte resiste
        shift = CGSize(width: value.width > 0 ? value.width : value.width / 6, height: value.height < 0 ? value.height : value.height / 6)
    }

    func endDrag() {
        guard dragging else { return }
        dragging = false
        if let message = messages.first, shift.width > 70 || shift.height < -22 {
            shift = shift.width > 70 ? CGSize(width: 420, height: 0) : CGSize(width: 0, height: -60)
            stow(message)
        } else {
            shift = .zero
        }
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

// MARK: - Zone de depot
// Sous l'encoche : depuis macOS 27, glisser un fichier contre le haut de l'ecran ouvre Mission Control.
struct DropZone: View {
    @ObservedObject var shelf: Shelf
    let look: Look
    let kept: ([URL]) -> Void
    static let size = CGSize(width: 340, height: 104)

    private var ink: Color { look.isLight ? .black : .white }
    private var shape: AnyShape { AnyShape(RoundedRectangle(cornerRadius: IslandView.radius, style: .continuous)) }

    var body: some View {
        HStack(spacing: 8) {
            zone("tray.and.arrow.down.fill", "Garder ici", ink, shelf.overKeep)
                .onDrop(of: [UTType.fileURL], isTargeted: $shelf.overKeep) { providers in
                    Shelf.read(providers) { kept($0) }
                    return true
                }
            zone("dot.radiowaves.left.and.right", "AirDrop", Color(red: 0.35, green: 0.65, blue: 1), shelf.overSend)
                .onDrop(of: [UTType.fileURL], isTargeted: $shelf.overSend) { providers in
                    Shelf.read(providers) { urls in DispatchQueue.main.async { Share.airDrop(urls) } }
                    return true
                }
        }
        .padding(10)
        .frame(width: DropZone.size.width, height: DropZone.size.height)
        .background(NotchFill(shape: shape, edge: shape, look: look, custom: true, radius: IslandView.radius, shadow: 0.35))
        .padding(.top, IslandView.gap)
    }

    private func zone(_ icon: String, _ title: String, _ tint: Color, _ over: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 20, weight: .medium))
            Text(title).font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: IslandView.radius - 10, style: .continuous).fill(tint.opacity(over ? 0.35 : 0.1)))
        .overlay(RoundedRectangle(cornerRadius: IslandView.radius - 10, style: .continuous)
            .strokeBorder(tint.opacity(over ? 0.9 : 0.35), style: StrokeStyle(lineWidth: 1.5, dash: over ? [] : [5, 4])))
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.12), value: over)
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
    static let gap: CGFloat = 8
    static let radius: CGFloat = 26
    static let margin: CGFloat = 12

    private var shape: AnyShape { AnyShape(RoundedRectangle(cornerRadius: IslandView.radius, style: .continuous)) }

    var body: some View {
        ZStack(alignment: .top) {
            if inbox.expanded, let message = inbox.messages.first {
                card(message)
                    .offset(inbox.shift)
                    .opacity(1 - Double(min(1, max(inbox.shift.width / 260, -inbox.shift.height / 90, 0))))
                    .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
                        .onChanged { inbox.drag($0.translation) }
                        .onEnded { _ in inbox.endDrag() })
                    .id(message.id)
                    .transition(.modifier(active: IslandMorph(progress: 0), identity: IslandMorph(progress: 1)))
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.7), value: inbox.expanded)
        .animation(.spring(response: 0.5, dampingFraction: 0.7), value: inbox.messages.first?.id)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: inbox.reading)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: inbox.shift)
    }

    // Une notification passe devant n'importe quoi : son fond garde un minimum d'opacite
    private var look: Look {
        var value = prefs.look
        value.opacity = max(value.opacity, 0.5)
        return value
    }

    private func card(_ message: Message) -> some View {
        MessageCard(inbox: inbox, prefs: prefs, message: message, ink: look.isLight ? .black : .white)
            .padding(IslandView.margin)
            .frame(width: CGFloat(prefs.alertWidth))
            .background(NotchFill(shape: shape, edge: shape, look: look, custom: true, radius: IslandView.radius, shadow: 0.35))
            .background(alignment: .bottom) {
                // Les autres notifications depassent un peu dessous
                if inbox.messages.count > 1 {
                    shape.fill(Color(white: 0.2)).frame(width: CGFloat(prefs.alertWidth) - 32, height: 50).offset(y: 7)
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
    @ObservedObject var prefs: Prefs
    let message: Message
    let ink: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: inbox.reading ? .top : .center, spacing: 12) {
                icon
                VStack(alignment: .leading, spacing: 1) {
                    if !message.app.isEmpty {
                        Text(message.app).font(.system(size: 10, weight: .medium)).foregroundStyle(ink.opacity(0.55)).lineLimit(1)
                    }
                    if prefs.alertContent || inbox.reading {
                        Text(message.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        if !message.subtitle.isEmpty {
                            Text(message.subtitle).font(.system(size: 12, weight: .medium)).foregroundStyle(ink.opacity(0.9)).lineLimit(inbox.reading ? 3 : 1)
                        }
                        if !message.body.isEmpty {
                            Text(message.body)
                                .font(.system(size: 12))
                                .foregroundStyle(ink.opacity(0.75))
                                .lineLimit(inbox.reading ? 10 : Int(prefs.alertLines))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text("Nouvelle notification").font(.system(size: 13, weight: .semibold))
                        Text("Passe la souris pour la lire").font(.system(size: 12)).foregroundStyle(ink.opacity(0.75))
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
            // Une alerte attend une reponse : ses boutons sont toujours visibles
            if inbox.reading || message.stays || !message.actions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(message.actions) { action in
                        Button(action.label) { inbox.perform(action, message) }.buttonStyle(PillStyle(tint: ink))
                    }
                    Spacer(minLength: 0)
                    if inbox.messages.count > 1 {
                        Button("Tout ranger") { inbox.stowAll() }.buttonStyle(PillStyle(tint: ink))
                    }
                    Button("Ranger") { inbox.stow(message) }
                        .buttonStyle(PillStyle(tint: ink))
                        .help("La laisse dans le centre de notifications")
                }
                .lineLimit(1)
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
            notchBody.opacity(model.concealed ? 0 : 1)
            // Derriere l'encoche : la notification semble en sortir
            ZStack(alignment: .top) {
                if model.fileDrag && !model.isOpen {
                    DropZone(shelf: model.shelf, look: islandLook) { actions.keep($0) }
                        .transition(.modifier(active: IslandMorph(progress: 0), identity: IslandMorph(progress: 1)))
                } else {
                    IslandView(inbox: model.inbox, prefs: prefs)
                }
            }
            .animation(.spring(response: 0.42, dampingFraction: 0.74), value: model.fileDrag)
            .zIndex(-1)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .environment(\.colorScheme, light ? .light : .dark)
    }

    private var islandLook: Look {
        var value = prefs.look
        value.opacity = max(value.opacity, 0.5)
        return value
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
    var keep: ([URL]) -> Void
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
        case .event:
            Image(systemName: "calendar").font(.system(size: 12, weight: .semibold)).foregroundStyle(.red)
        case .download:
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 13)).foregroundStyle(.green)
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
        case .event:
            Text(model.agenda.nextText).font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(Design.ink)
        case .download:
            Text(model.downloads.text).font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(Design.ink)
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
        HStack(spacing: 1) {
            ForEach(NotchTab.visible(prefs)) { tab in
                Button { model.tab = tab } label: {
                    Image(systemName: tab.icon)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 26, height: 22)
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
        case .alerts: AlertsPage(inbox: model.inbox, prefs: model.prefs)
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

// Centre de notifications dans l'encoche
struct AlertsPage: View {
    @ObservedObject var inbox: Inbox
    @ObservedObject var prefs: Prefs

    var body: some View {
        if !prefs.showNotifications || !inbox.trusted {
            empty("bell.slash", "Active les notifications dans les réglages de MyNotch")
        } else if inbox.history.isEmpty {
            empty("bell", "Rien de nouveau")
        } else {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 2) {
                            choice(nil, "Toutes", inbox.history.count)
                            ForEach(inbox.apps, id: \.self) { app in
                                choice(app, app.isEmpty ? "Autres" : app, inbox.history.filter { $0.app == app }.count)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                    Button(inbox.filter == nil ? "Tout effacer" : "Effacer") { inbox.forgetShown() }.buttonStyle(PillStyle())
                }
                .frame(width: 132)
                Rectangle().fill(Design.ink.opacity(0.12)).frame(width: 1)
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 6) {
                        ForEach(inbox.shownHistory) { AlertRow(inbox: inbox, message: $0, lines: 2) }
                    }
                }
            }
        }
    }

    private func choice(_ app: String?, _ title: String, _ count: Int) -> some View {
        Button { inbox.filter = app } label: {
            HStack(spacing: 6) {
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                Text("\(count)").monospacedDigit().foregroundStyle(Design.ink.opacity(0.5))
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Design.ink.opacity(inbox.filter == app ? 0.16 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func empty(_ icon: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 22))
            Text(text).font(.system(size: 12))
        }
        .foregroundStyle(Design.ink.opacity(0.5))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AlertRow: View {
    let inbox: Inbox
    let message: Message
    let lines: Int

    private static let hour: DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "HH:mm"
        return format
    }()

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            if let image = message.icon {
                Image(nsImage: image).resizable().frame(width: 26, height: 26)
            } else {
                Image(systemName: "bell.fill").font(.system(size: 12)).foregroundStyle(.orange).frame(width: 26, height: 26)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(message.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(AlertRow.hour.string(from: message.date)).font(.system(size: 10)).monospacedDigit().foregroundStyle(Design.ink.opacity(0.5))
                }
                let rest = [message.subtitle, message.body].filter { !$0.isEmpty }.joined(separator: "\n")
                if !rest.isEmpty {
                    Text(rest).font(.system(size: 11)).foregroundStyle(Design.ink.opacity(0.7)).lineLimit(lines)
                }
            }
            Button { inbox.forget(message) } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Design.ink.opacity(0.6))
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Effacer la notification")
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: Design.inner, style: .continuous).fill(Design.ink.opacity(0.08)))
        .contentShape(Rectangle())
        .onTapGesture { inbox.open(message) }
    }
}

// Version courte pour l'accueil
struct AlertsPanel: View {
    @ObservedObject var inbox: Inbox

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Notifications").font(.system(size: 12, weight: .semibold))
            if inbox.history.isEmpty {
                Text("Rien de nouveau").font(.system(size: 11)).foregroundStyle(Design.ink.opacity(0.5))
            }
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 5) {
                    ForEach(inbox.history.prefix(10)) { AlertRow(inbox: inbox, message: $0, lines: 1) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct HomePage: View {
    let model: NotchModel
    @ObservedObject var prefs: Prefs

    var body: some View {
        HStack(spacing: 16) {
            widget(prefs.mainWidget).frame(maxWidth: .infinity)
            if prefs.sideWidget != .none {
                Rectangle().fill(Design.ink.opacity(0.12)).frame(width: 1)
                // La musique a besoin de place pour ses commandes
                widget(prefs.sideWidget).frame(width: prefs.sideWidget == .music ? 330 : 210)
            }
        }
    }

    @ViewBuilder private func widget(_ kind: SideWidget) -> some View {
        switch kind {
        case .music: MusicPanel(music: model.music, routes: model.routes, side: NotchModel.openContent - Design.top - model.margin, radius: model.innerRadius)
        case .alerts: AlertsPanel(inbox: model.inbox)
        case .month: MonthPanel()
        case .reminders: TodoPanel(notes: model.notes)
        case .day: DayPanel(agenda: model.agenda, weather: model.weather, prefs: model.prefs)
        case .none: EmptyView()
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
    @Published var themeName = ""
    @Published var previewOpen = true
    @Published var page = SettingsPage.look
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case look, opening, notifications, alerts, tabs, app
    var id: String { rawValue }
    var title: String {
        switch self {
        case .look: return "Apparence"
        case .opening: return "Ouverture"
        case .notifications: return "Notifications"
        case .alerts: return "En direct"
        case .tabs: return "Contenu"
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
        .frame(width: 580, height: 540)
        .onChange(of: state.login) { _, wanted in setLogin(wanted) }
    }

    @ViewBuilder private var page: some View {
        switch state.page {
        case .look: lookPage
        case .opening: openingPage
        case .notifications: notificationsPage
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
        Section {
            ForEach(prefs.themes.keys.sorted(), id: \.self) { name in
                HStack {
                    Text(name)
                    Spacer()
                    Button("Appliquer") { if let look = prefs.themes[name] { prefs.look = look } }.disabled(prefs.themes[name] == prefs.look)
                    Button { prefs.themes[name] = nil } label: { Image(systemName: "trash") }.buttonStyle(.borderless).accessibilityLabel("Supprimer \(name)")
                }
            }
            HStack {
                TextField("Nouveau thème", text: $state.themeName, prompt: Text("Nom")).onSubmit { saveTheme() }
                Button("Enregistrer") { saveTheme() }.disabled(state.themeName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("Mes thèmes")
        } footer: {
            Text("Garde toute l'apparence actuelle : couleur, matière, tailles, arrondis et bordure.")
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
            Text(prefs.openOnHover ? "Un clic l'ouvre aussi tout de suite." : "Pour la refermer : clic au centre de l'encoche, flèche en haut à droite ou raccourci clavier.")
        }
        Section("Commandes") {
            Toggle("Raccourci clavier", isOn: $prefs.hotKey)
            if prefs.hotKey {
                Picker("Touches", selection: $prefs.shortcut) {
                    ForEach(Shortcut.allCases) { item in Text(item.title).tag(item) }
                }
            }
            Toggle("Gestes à deux doigts sur l'encoche", isOn: $prefs.gestures)
            Toggle("Petite vibration du trackpad à l'ouverture", isOn: $prefs.haptics)
        }
        Section {
            Picker("Écran", selection: $prefs.screenName) {
                Text("Celui avec l'encoche").tag("")
                Text("Écran principal").tag("main")
                ForEach(screens, id: \.self) { name in Text(name).tag(name) }
            }
            Toggle("Afficher aussi sur un écran sans encoche", isOn: $prefs.plainScreens)
            Toggle("La masquer quand une app est en plein écran", isOn: $prefs.hideFullscreen)
        } header: {
            Text("Écran")
        } footer: {
            Text("En plein écran, les notifications et les annonces s'affichent quand même.")
        }
    }

    private var screens: [String] {
        var names = NSScreen.screens.map { $0.localizedName }
        // Un ecran debranche reste choisi
        if !["", "main"].contains(prefs.screenName), !names.contains(prefs.screenName) { names.append(prefs.screenName) }
        return names
    }

    @ViewBuilder private var notificationsPage: some View {
        Section {
            Toggle("Mails, messages et notifications des apps", isOn: $prefs.showNotifications)
            if prefs.showNotifications {
                Toggle("Cacher la bannière d'Apple en haut à droite", isOn: $prefs.hideBanner)
                Toggle("Garder le centre de notifications d'Apple", isOn: $prefs.appleCenter).disabled(!prefs.hideBanner)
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
            Text(prefs.appleCenter ? "Le geste à deux doigts depuis le bord droit et l'horloge ouvrent le centre d'Apple." : "Le geste à deux doigts depuis le bord droit et l'horloge ouvrent le centre dans l'encoche.")
        }
        if prefs.showNotifications {
            Section("Carte") {
                slider("Durée d'affichage", $prefs.alertSeconds, 2...20, 1) { "\(Int($0)) s" }
                slider("Largeur", $prefs.alertWidth, 300...480, 4, points)
                slider("Lignes de texte", $prefs.alertLines, 1...5, 1) { "\(Int($0))" }
                Toggle("Montrer le contenu sans passer la souris", isOn: $prefs.alertContent)
                Toggle("Cloche quand une alerte attend", isOn: $prefs.alertBell)
            }
            Section {
                if prefs.alertApps.isEmpty { Text("Les apps apparaîtront ici à leur première notification.").foregroundStyle(.secondary) }
                ForEach(prefs.alertApps, id: \.self) { app in
                    Picker(app, selection: mode(app)) {
                        ForEach(AlertMode.allCases) { item in Text(item.title).tag(item) }
                    }
                }
            } header: {
                Text("App par app")
            } footer: {
                Text("Seules les apps réglées sur Bannières ou Alertes dans Réglages Système > Notifications apparaissent. Le mode Ne pas déranger est respecté.")
            }
        }
    }

    @ViewBuilder private var alertsPage: some View {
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
            Toggle("Temps restant avant le prochain rendez-vous", isOn: $prefs.liveEvent)
            if prefs.liveEvent { slider("À partir de", $prefs.eventMinutes, 5...60, 5) { "\(Int($0)) min" } }
            Toggle("Micro ou caméra utilisés", isOn: $prefs.showPrivacy)
            Toggle("Déverrouillage du Mac", isOn: $prefs.showUnlock)
        }
        Section {
            Toggle("Appareils Bluetooth connectés ou déconnectés", isOn: $prefs.showBluetooth)
            Toggle("Téléchargements : avancement et fin", isOn: $prefs.showDownloads)
            Toggle("Captures d'écran gardées dans Fichiers", isOn: $prefs.keepScreenshots)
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
            Picker("Accueil, à gauche", selection: $prefs.mainWidget) {
                ForEach(SideWidget.allCases.filter { $0 != .none }) { widget in Text(widget.title).tag(widget) }
            }
            Picker("Accueil, à droite", selection: $prefs.sideWidget) {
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

    private func saveTheme() {
        let name = state.themeName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        prefs.themes[name] = prefs.look
        state.themeName = ""
    }

    private func mode(_ app: String) -> Binding<AlertMode> {
        Binding(get: { prefs.alertMode(app) }, set: { prefs.alertModes[app] = $0.rawValue })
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
    private var downloads: Downloads { model.downloads }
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
    private var swipeOnCard = false
    private var panel: NotchPanel?
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var monitors: [Any] = []
    private var openWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?
    private var dragCount = 0
    private var draggingFile = false
    private var dragWatch: Timer?
    private var screenFrame = NSRect.zero
    private var keysPrompted = false
    private var waitingForMouse = false
    private var placed = ""
    private var placement: String { "\(prefs.plainScreens)|\(prefs.screenName)" }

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
        if placement != placed { place() }
        checkFullscreen()
        if prefs.hotKey { hotKey.start(prefs.shortcut) } else { hotKey.stop() }
        if prefs.showDownloads != downloads.active {
            if prefs.showDownloads { downloads.start() } else { downloads.stop() }
        }
        if prefs.showBluetooth != bluetooth.active {
            if prefs.showBluetooth { bluetooth.start() } else { bluetooth.stop() }
        }
        if prefs.showPrivacy { privacy.check() }
        // L'autorisation n'est demandee toute seule qu'une fois ; ensuite, depuis les Reglages
        let asked = Prefs.store.bool(forKey: "askedAccess")
        model.inbox.appleCenter = prefs.usesAppleCenter
        model.inbox.seconds = prefs.alertSeconds
        if prefs.keepScreenshots != model.screenshots.active {
            if prefs.keepScreenshots { model.screenshots.start() } else { model.screenshots.stop() }
        }
        model.inbox.sync(prefs.showNotifications, hide: prefs.hideBanner, prompt: !asked)
        if prefs.showNotifications && !asked { Prefs.store.set(true, forKey: "askedAccess") }
        ticks += 1
        if ticks % 10 == 1 {
            // Les evenements sont relus toutes les cinq minutes
            if ticks % 100 == 1 { model.agenda.refresh() }
            model.agenda.checkSoon()
            model.agenda.updateNext(prefs.eventMinutes)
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
        model.inbox.mode = { prefs.alertMode($0) }
        model.inbox.onApp = { app in
            if !app.isEmpty && !prefs.alertApps.contains(app) { prefs.alertApps.append(app) }
        }
        model.inbox.onCenter = { [weak self] open in self?.centerChanged(open) }
        model.agenda.onChange = { model.objectWillChange.send() }
        model.downloads.onChange = { model.objectWillChange.send() }
        model.screenshots.onNew = { url in
            model.shelf.add(url)
            model.show(Notice(icon: "camera.viewfinder", text: "Capture", value: "Gardée", tint: .green), seconds: 2.5)
        }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(checkFullscreen), name: name, object: nil)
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

    // Geste d'Apple ou horloge : le centre s'ouvre dans l'encoche
    private func centerChanged(_ shown: Bool) {
        if shown {
            guard model.preview == nil else { return }
            if !model.isOpen { waitingForMouse = true }
            open(.alerts)
        } else if model.isOpen, model.tab == .alerts, model.preview == nil, !area(margin: 10).contains(NSEvent.mouseLocation) {
            close()
        }
    }

    @objc private func checkFullscreen() {
        var full = false
        if prefs.hideFullscreen, AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() {
            let target = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(target, 0.2)
            var window: CFTypeRef?
            var state: CFTypeRef?
            if AXUIElementCopyAttributeValue(target, "AXFocusedWindow" as CFString, &window) == .success, let window = window,
               CFGetTypeID(window) == AXUIElementGetTypeID(),
               AXUIElementCopyAttributeValue(window as! AXUIElement, "AXFullScreen" as CFString, &state) == .success { full = state as? Bool ?? false }
        }
        if model.fullscreen != full { model.fullscreen = full }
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
    private func keep(_ urls: [URL]) {
        urls.forEach { model.shelf.add($0) }
        guard !urls.isEmpty else { return }
        model.show(Notice(icon: "tray.fill", text: "Gardé", value: urls.count == 1 ? "1 fichier" : "\(urls.count) fichiers", tint: .green), seconds: 2.5)
    }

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
            swipeOnCard = model.inbox.hovering && !model.inbox.messages.isEmpty
        }
        if swipeOnCard && (event.phase == .ended || event.phase == .cancelled) {
            swipeOnCard = false
            swipeDone = true
            model.inbox.endDrag()
            return
        }
        guard !swipeDone else { return }
        let direction: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        swipe.width += event.scrollingDeltaX * direction
        swipe.height += event.scrollingDeltaY * direction
        if swipeOnCard {
            // La carte suit les doigts
            model.inbox.drag(swipe)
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
                                   keep: { [weak self] in self?.keep($0) },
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
        placed = placement
        let chosen = prefs.screenName == "main" ? NSScreen.screens.first : NSScreen.screens.first { $0.localizedName == prefs.screenName }
        let notched = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
        guard let screen = chosen ?? notched ?? (prefs.plainScreens ? NSScreen.screens.first : nil) else {
            screenFrame = .zero
            panel.orderOut(nil)
            return
        }
        screenFrame = screen.frame
        let real = screen.safeAreaInsets.top > 0 ? screen : nil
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

    // Zone centree en haut de l'ecran
    private func dragArea(_ width: CGFloat, _ height: CGFloat) -> NSRect {
        NSRect(x: screenFrame.midX - width / 2, y: screenFrame.maxY - height, width: width, height: height + 4)
    }

    private func startFileDrag() {
        model.fileDrag = true
        dragWatch?.invalidate()
        // Le relachement n'est pas toujours annonce : on surveille le bouton
        let ticker = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.followFileDrag() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        dragWatch = ticker
    }

    private func followFileDrag() {
        let held = NSEvent.pressedMouseButtons & 1 != 0
        if held && dragArea(620, 480).contains(NSEvent.mouseLocation) { return }
        dragWatch?.invalidate()
        dragWatch = nil
        // Laisse au depot le temps d'arriver
        DispatchQueue.main.asyncAfter(deadline: .now() + (held ? 0 : 0.5)) { [weak self] in
            guard let self = self, self.dragWatch == nil else { return }
            self.model.fileDrag = false
            self.mouse(.mouseMoved)
        }
    }

    // Carte de notification, sous l'encoche, avec l'espace qui les separe
    private var islandArea: NSRect {
        guard model.inbox.expanded, !model.inbox.messages.isEmpty else { return .zero }
        let height = model.inbox.cardHeight + IslandView.gap
        return NSRect(x: screenFrame.midX - CGFloat(prefs.alertWidth) / 2, y: screenFrame.maxY - model.size.height - height,
                      width: CGFloat(prefs.alertWidth), height: height)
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
            if draggingFile, !model.isOpen, !model.fileDrag, dragArea(420, 380).contains(point) { startFileDrag() }
        case .leftMouseUp:
            draggingFile = false
            model.inbox.clicked(point, screenFrame)
        default:
            break
        }
        let inside = !model.concealed && area(margin: model.isOpen ? 10 : 0).contains(point)
        let onCard = model.fileDrag && !model.isOpen
            ? dragArea(DropZone.size.width, model.size.height + IslandView.gap + DropZone.size.height).contains(point)
            : islandArea.contains(point)
        // Carte suivie par la souris : ne rien changer avant la fin du geste
        if model.inbox.dragging && NSEvent.pressedMouseButtons != 0 { return }
        if model.inbox.reading != (onCard && !model.fileDrag) { model.inbox.reading = onCard && !model.fileDrag }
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
        if tab == nil, model.tab != .home, prefs.hiddenTabs.contains(model.tab.rawValue) { model.tab = .home }
        guard !model.isOpen else { return }
        model.shelf.refresh()
        model.agenda.refresh()
        model.notes.refresh()
        model.routes.refresh()
        model.launcher.refresh()
        if !model.inbox.messages.isEmpty, model.tab != .alerts { model.inbox.expand(6) }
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
            NSBezierPath(roundedRect: NSRect(x: 0.5, y: 12.4, width: 17, height: 1.8), xRadius: 0.9, yRadius: 0.9).fill()
            let body = NSBezierPath()
            body.move(to: NSPoint(x: 1.8, y: 13))
            body.line(to: NSPoint(x: 1.8, y: 7.4))
            body.appendArc(withCenter: NSPoint(x: 4.4, y: 7.4), radius: 2.6, startAngle: 180, endAngle: 270)
            body.line(to: NSPoint(x: 13.6, y: 4.8))
            body.appendArc(withCenter: NSPoint(x: 13.6, y: 7.4), radius: 2.6, startAngle: 270, endAngle: 360)
            body.line(to: NSPoint(x: 16.2, y: 13))
            body.close()
            for (x, width, height) in [(CGFloat(3.7), CGFloat(2.2), CGFloat(2.2)), (6.9, 4.2, 3.8), (12.1, 2.2, 2.2)] {
                body.append(NSBezierPath(roundedRect: NSRect(x: x, y: 6.5, width: width, height: height), xRadius: 0.8, yRadius: 0.8))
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
            window.setContentSize(NSSize(width: 580, height: 540))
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
aWNucwACWwNpY3A0AAACKolQTkcNChoKAAAADUlIRFIAAAAQAAAAEAgGAAAAH/P/YQAAAAZiS0dE
AP8A/wD/oL2nkwAAAddJREFUOI2lk79rU2EUhp/ce3ObW5vEi5Skg2K6pE4mirooBnHpkHbRoRR0
KQU3pdB2Epz80f9AhIog4qiCIihJ0MElxnQUbdySaoaWBlNzv+9cB+n1DgkYPNP3Hd7z8HJeDvxn
RcKf5eXVe1rrvFI61k9sWeaeYRgf19burgS9/Uejsfl8aWmlWKvVAZg+muTcxBgA75odXn3bASCf
P36x0dicymQmZwNAqVSaT6dSRcs0OTCRAs9jMXuQY6fOQGyUqcobah2PqGVgmSbpVGqmXC7PFQqF
JwZAIhHP+b5gxWJYNxeIXp9D72k8iaK0if6peHRjhNe3osRiNr4vxONjJwIHkYjYIho3kWS3UoXd
Ls8+f+f013UihsGH3iiT1R7jCSGZdBHRRCJiBwAREBEuXyrSefiU7e0d6uNZ6qEFbnwB101w9coM
IoJIaIl/GkIul+PO7SzdbrdvZI7j4DhOoA8BNFprAGzbxrbtgbnv60T0X4CvBa3UwKF+5euQAyUa
pYcDqLADpZQ3rAOllBcA2lvtjcyRw0MBms3WJ0K3YL6vvH2RTqen/2W41dp6efb8hVlAhY9pZP3B
/Xn3kHvStKJ9Y9DK67V/tKsLi9ceA7+GsjyofgNpS8OyPp2pjgAAAABJRU5ErkJggmljcDUAAAR8
iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAAABmJLR0QA/wD/AP+gvaeTAAAEKUlE
QVRYhe2XS2wbVRRAz5sZZ2yP7dSJU6VuFJoEVTQOEYWIkjaUJBQqPgtQWSBF4rdiCYsuYMECumYf
QBCxIUJqJJBoSklLCwSEVFFKUNU2aQq0BFRIaPFn7HjmPRaOjSd2rDSqV3BHs/Cd+znvvvvGd+C/
LmIdNsY67aqJApybBhgcHPQfOPDUe2fO/LB/cXExnM1mNwTg9/tVNNqUvGdn76dHjh55bnJyMrfa
xlitGB8f3z40NDjx1ug7iePHT1QN3Nlksa3R79H9dCPL/FK6mnm0q/O2p8fGxhJTU1MHRkZGZtcE
6O3ttR4cemAiHAknFApdr+DjkY4ob/ZtQlfKo3eF4OXT1zl6+a8KH4WiMRK6c9++4Yl4PL5rYWEh
U3ymlRu+PTr6ajgSSSilEEKg63rFPdBkINMZ3NYunPBm3LYdyJ69yHSG+5uMqj5CCJRSNEYiPROH
D7+yVgXM+Nb4w0oplFIICgDBbXEa2regXEl6ZhaRz0P3MLRvR/M1FFaYs1GddyGufkss6qc/YWEY
gvM/57j4SwZBAQAgvjW+HzgE5FYD+K2Q1VoEQIAvEMB/8BnyPh0A67uLyM8+QkViKKGj5Mo2KIHU
TWTe4bURi4d2SgDSywGGDuZBUAIIWcEtgL8agCGEZhYBNE3DtIIkbRsnXQhoagIch/SHo5gDj6Ls
FCLUiBbehH3qCDgGjUYWN1Vodr8waLRMNE0rAQhNN8vzlgMIkBQBgoEgQkF6KcmyKgBwI8lcBgZd
m/yxwwUnwwe+BpSdZm65idaMjZNOFRoTE0cFCAaCJQCQlB9/b5sXyw90dLRjCkHk42nsWBikInzl
T465m0jZOm1i2eN6VbXwtQpz7qTD+S6FocG53wMo0UBn17aV8ApWnR4PgJL/AvT0JBge3svnJ6cJ
X7te5uHjG5qoJgL4Nenjg+8DJd3w8ACJ7h2luKW+qQYgyyoQi8V48onHiW9p5cdzF0glU1WTriXh
SIju7jvo39VHLBYrxZU1K1AGANDR0UFLSwv9/feSy1W8RWuKaZo0NzcTCoU8MVVtgEoDy7KwLOum
kntjqlW/vc+rVEBuONlGgLwASKTc6D/vOgHwLtB7DKVEifoCIGsASOki6gwgpVsDQIGocw/Imk3o
SlSdd0C5NbbARSLqWwDcGk2opOPmZOUQdGsB8m5uZVitAMilUunfIpFQWz0BUunkQnEWYNVIZl+a
n/9SSUk970tzl78A7GJST8tFo9H2r06d+MTvN3vqsfqsvTzTd1//Y7ZtXynqdI9BNvv3tT8WL+zZ
vftu3dA3K27VBZlsdub1Q2+8dPbszEx5D1Q7dLppml3vj737YtftnXuCwcBWHbGh1nRRjp2xr87O
zk8/+/wLo7lcbq44EtUCKEoAaAasah8w6xQHSAFL5fv+v5TLP7sGMeqa9T9PAAAAAElFTkSuQmCC
aWMxMQAABHyJUE5HDQoaCgAAAA1JSERSAAAAIAAAACAIBgAAAHN6evQAAAAGYktHRAD/AP8A/6C9
p5MAAAQpSURBVFiF7ZdLbBtVFEDPmxlnbI/t1IlTpW4UmgRVNA4RhYiSNpQkFCo+C1BZIEXit2IJ
iy5gwQK6Zh9AELEhQmokkGhKSUsLBIRUUUpQ1TZpCrQEVEho8WfseOY9Fo6NJ3asNKpXcEez8J37
Oe+++8Z34L8uYh02xjrtqokCnJsGGBwc9B848NR7Z878sH9xcTGczWY3BOD3+1U02pS8Z2fvp0eO
HnlucnIyt9rGWK0YHx/fPjQ0OPHW6DuJ48dPVA3c2WSxrdHv0f10I8v8UrqaebSr87anx8bGElNT
UwdGRkZm1wTo7e21Hhx6YCIcCScUCl2v4OORjihv9m1CV8qjd4Xg5dPXOXr5rwofhaIxErpz377h
iXg8vmthYSFTfKaVG749OvpqOBJJKKUQQqDresU90GQg0xnc1i6c8Gbcth3Inr3IdIb7m4yqPkII
lFI0RiI9E4cPv7JWBcz41vjDSimUUggKAMFtcRrat6BcSXpmFpHPQ/cwtG9H8zUUVpizUZ13Ia5+
Syzqpz9hYRiC8z/nuPhLBkEBACC+Nb4fOATkVgP4rZDVWgRAgC8QwH/wGfI+HQDru4vIzz5CRWIo
oaPkyjYogdRNZN7htRGLh3ZKANLLAYYO5kFQAghZwS2AvxqAIYRmFgE0TcO0giRtGyddCGhqAhyH
9IejmAOPouwUItSIFt6EfeoIOAaNRhY3VWh2vzBotEw0TSsBCE03y/OWAwiQFAGCgSBCQXopybIq
AHAjyVwGBl2b/LHDBSfDB74GlJ1mbrmJ1oyNk04VGhMTRwUIBoIlAJCUH39vmxfLD3R0tGMKQeTj
aexYGKQifOVPjrmbSNk6bWLZ43pVtfC1CnPupMP5LoWhwbnfAyjRQGfXtpXwCladHg+Akv8C9PQk
GB7ey+cnpwlfu17m4eMbmqgmAvg16eOD7wMl3fDwAInuHaW4pb6pBiDLKhCLxXjyiceJb2nlx3MX
SCVTVZOuJeFIiO7uO+jf1UcsFivFlTUrUAYA0NHRQUtLC/3995LLVbxFa4ppmjQ3NxMKhTwxVW2A
SgPLsrAs66aSe2OqVb+9z6tUQG442UaAvABIpNzoP+86AfAu0HsMpUSJ+gIgawBI6SLqDCClWwNA
gahzD8iaTehKVJ13QLk1tsBFIupbANwaTaik4+Zk5RB0awHybm5lWK0AyKVS6d8ikVBbPQFS6eRC
cRZg1UhmX5qf/1JJST3vS3OXvwDsYlJPy0Wj0favTp34xO83e+qx+qy9PNN3X/9jtm1fKep0j0E2
+/e1PxYv7Nm9+27d0DcrbtUFmWx25vVDb7x09uzMTHkPVDt0ummaXe+Pvfti1+2de4LBwFYdsaHW
dFGOnbGvzs7OTz/7/AujuVxurjgS1QIoSgBoBqxqHzDrFAdIAUvl+/6/lMs/uwYx6pr1P08AAAAA
SUVORK5CYIJpYzEyAAAJ2olQTkcNChoKAAAADUlIRFIAAABAAAAAQAgGAAAAqmlx3gAAAAZiS0dE
AP8A/wD/oL2nkwAACYdJREFUeJztW2tsFMcd/+3Mzu099vw8+0wc24WQQIwBYzu8MSlqRagrlYgI
tUIlH6oobQShiqp+oA1q+UAbPpQ2IlXU5kUjhcglkPZDcNMkCMwjpDjgtERJWgjgGAzY+HG277G7
M/2wd7bPt3u3dxBiE/+kkeW9efznN//X7MwCU5jCFKbwNYZ0k+1lAAQAvQV9ZQsBwADAAei5dpKL
0CwYDBZu2rR5R2Fh0fKurq4Sw+CuOBG3E5xSEisrK7ve19d35JlnfrM1FAr1A9Cy6SQbAuRVq1YF
X3zxhR3P7X5+w9FjJ2hnZ2f2Yn8JKC8vx8qVy/XHH//Raxs2/HDriRMnuuLakRFOV03Zv3//IwcO
7P+wv79/4+kz7fTy5SuQJDIhyuXLV3Dq1IdyaCC0seXgwbZ9+/atA+B2MjHZQR3vsdbWzXUNDdu4
oXsNXQelFIRkZz3Ti/xYNb0QKk1fb9AA3jl/Axd7B7Pqn1IKXdchyzTY1NT0cmtr6/YVK1Y8CyCc
rl0mAlzNzc1r6xsatkkSvDz+UJIkSJJzk19zbwA7HyiFx4g6qv/TWd/Az/91DS3/63Y8hiSNLgiR
4H2goWFbc3Nzx/r16/cBiNm1SzcLUltbW/WdNat3SZLwmk7XLJIkgRBnxeOS8esFpVAiQ+Ca7qi4
o0PYXl8Kj0t2PI5JwFgZhXfNQ6t/N2fOnMp0vi4dAb69e1/bLsusVAhgbElogJNSXawiLzqYNEHh
zQcnbOR/1H8b5OHNSXXyIoOoLlaz8AUSxsvJGAs2N7/+KwCq3STtTID4/f5plRUVa0xGE0iwS0CI
MxPIV2QY0UjSM+XHvwX/7DS0N54DANDpcyDduwCGNjaCachXZMfjmCYpxhQTVVVVTYqilEWj0aF4
zpA8UZv+lL179z5CKc0fz+qoBjgrAEZWlcxvhFCLICkewOUGe/QXYBu3QnBuCl1cDrKkaVQzkN1Y
VrLKVC5obm5eC0CxmqidBvhmz57VKMR4wkx2TbszuVOK81HU1AjuG406xOCItJ1Fb9snkCCNTEZ5
bDuib/7JFI4LELXAJKj7ikls+UzQucsQe/cNc/JQQAjByvp8fHOBFzIZXdn+YQl/OXgDV3tMx2pG
pVQNEEKgurp6FYCXrCKCHQEeRVGKhBBJD4UQSDxLOJ3Sn23EQLAgpQNl8Rz4d+4B+npGCAAhpj8S
AoLzkb4E54AQ4Eb8b6I+XGiY7cWzP3GDWkSzJfeXYt0vO0Z8XEK+8XK73UoRAI/VRO0IkN2Ky2/z
GwghIISCFakYKsxDLJwaZWIA3PfNAE52j0zIuPRf6B3nwACAC4DHNYybAvPhIfBIeJQAIVA3S4EU
C6UaL4CZgWHcFXCh6wZP6yvciisPMId1QgAxn0vMTgMIIaCUgLhkRCNRxAzrvYhLMhc9MaG+Ld8D
AHh+sAWCc4T/vsest+hbgBCInnwX2tlTI/UJARjhEDGb/IFKUFwwZSHEVgMAiY3ZuCVxaacBadO8
hA8QQoIetieAGwYEB7humB4pjvDbf4V+/hPEPngPAMBqV0DEYuCRKHjkWlwCCYIDEjfA0xAAQUdy
gQywrGCbCZpe1FoDKJVBKIUQEqLRKKK6PQHnhnTwfBkiPDzyPPTqH5LqDbz6e9CC4qQwKHm8ODeo
oY5T8JhNIkcpAFMWSmVbDUhRCCcEWMHMAAn8qgpCCLSBQZDhGGI8dQdKJAnoGUCvQXBcV7FIG7Dt
l3d1Qu9K3lm+z3zo5RSdPQRCiyE5HzER1jy4PhCXKc8PQkhSSuwE9hoAK1sCGGOorKrA2Y8/BSUU
0j/eR96SuRC+MU5W1+G9cBni4wtQXAp2XYvh0cJpWEzDKCRW7mwUvZzghOHBnmsMiovh7Y801FWW
oHHmENxjpL0eIth9yA1CzfBeVVkBxlg8HxinARbkZSTACoQQqKqKmppqvHeoFZqmwdPRBfl8Z8qg
siyDuEzHa1A3XghxPK+7HI1jtiUgAAhVsLOFYYeenMdIkgTGKAglYIyhpqYaqqreOg2AjQaoqopA
cREaly/BocPHAFAoimWESQIhFLKcuV4ubRsbl6K4qBCqqlrKbGU+CWSlAQDg8/lQUhLAsuWL0Tcw
gPb2s9l2cUtRO78Gy5YuQklJAD6fL+v2GQiwZq6sLIhIJIzvNq3G3XdNw9HjH2BwcCjrwW8Gfr8P
y5YuRG3tPJQEihAMlqZdaTvYE2ARBhOglKKiogKEENTVzcfcuffjYscX6L5+A8PD4fjm5tZDIgRe
rwclgWJUVpaDMRdKSopRXl4OWZZt5U3HS9YmkIDL5UJlZSUKCgrQ09MDr9cLbYYGzrNfhWxAiATG
GPx+FYFAAH6/H5RmeM+WBmkSIWsnmCwMQUFBAfLy8qBpGjRNg2E4ehmbMyilYIyBMTaS/2eSM93v
OWvAWBBCoCgKFMVyyz2hkSYR4hmZnSwQlntJE2nzgFy86sREjiZwp2hAOuQUBicdcgmDgmeOApMF
Ik1otiWAOwiDkwU8lzAo7iAfkG4WWe8GJydyiQIiw7ukyYSc9gJ3kA9It5BTPsC2keAQ4nbfe/py
kHrEN4opJ2jb5A7KBHM+F7hTCEgHOwKE4FxDFveAJjIE55qdHVgRIAAYMU0boNTZe/yJjkg01h+/
N5hCgh0Beng40ut28L5/MiAcifTFb5CmEGCn45EzH7UfH3/gOBkLpTLa2tpaAVgeMdsFeh9jrObz
85+1aLFo6vWPSQTGlL7p99z3kKZp/wGQcnhhqwGapvVdutTxTuKwcTIWSZLw+YWLBzVN6wMQsZpo
ulSvKBAIzGs7dfJ1XYsGc16CrxAyU7rqGxZ9v7u7+98AbljVSXeiEBseHpbz1LyOhQsbHjR0h0e7
EwQuxT300iuvPP3WWy3tALrswmA6AgSA6OEjR0J19fVDM+6ZUWfo2qQgweX2DB053LrryS1PtQC4
ZOcAkYEAxENH9MCBN68WFhR9uqC+rl5wQ52oGSIhBDJzd728Z8/TT2556p8ALgIIpWvjdLvnB1BV
XFwc/NuBfY/dXXH3amEYBZpmewn7toIxFyRK+y5d/KLl4XVr/9zT038VQAcA+3s5cWSz3/UAKAEQ
lGXZ98fduxtr6+YtVRR3ocKYnxByS47ZnEJwrkc0LRSLRm+cPtN+7IknNh3VdX04bu/XM30nkEC2
G34pfvM6H0BeXDMS9+++io+mEh9MheKr3ReP9Y5t9GaEluMXkOkYEm4nEpM34k4u5y/HpjCFKXx9
8X8wjDdYFf1ubQAAAABJRU5ErkJggmljMDcAABY6iVBORw0KGgoAAAANSUhEUgAAAIAAAACACAYA
AADDPmHLAAAABmJLR0QA/wD/AP+gvaeTAAAV50lEQVR4nO2de5RUxZ3Hv1W36j76MT0zApHHADMD
CAJq1DUqY9ggmxgJi0aSBTwnJ48j5h0MBhPNOW5I3DV73JVskMQNnphEjCbZjRpXo9nHMYnKMe4u
CQKGtwwDIjDMo5l+3Hur9o9b3XTPDDN973Q3zcz9zKnDHPpO3ar6/er3+9Wv6vYFQkJCQkJCQkJC
QkJCQkJCQkJCQkY/5Fw3oIBaaks1kOe6AThHg04AaKowVaj6/7GiBFIVVxWn4PeqKka1BpwoQesA
TAC6aZrm7bd/dsGECeM/PGHC+ImGoccY03XGGK1Sm84JjuMIx8lmM5ls8tixY0ePHz/5bw8/vOnl
dDqdBpAFkPvXqYYyVFoBiBJ6BIC1dOnNLUuX3nh/LBa/LJ1ORTs7u3Do0CEcOXIU6XQafX19FW5O
bRCJRGCaJiZNmoipU6eisbEepmmd7unu2fb0M8/e9fzzzxwAkFIlU0lFqKQC6ABiACJPPvnkdYTQ
TT09vfUvv/wqtm7dimTydAVvff4Ri0Vx9dVXY8GCa1BXF+8Swv3MihUrfg/gtCrZSty3EgpAAUQB
xO+///75t9666ntCiOl/d98/kOee/3UFbjf6WLLkg7j7a+skIeTAlp/85LNfveee7QB6lSKIct6L
lbMyNevjABIHDuy7b+LESbccPXKEHzlyFIAEIWMlxhsZUgi0t7eTSZMntaxZ++Vf/c2qFT9vbm79
OgADQDcAu1z3KmfAZQBoWLVqVWtPT/eLTVOmrshmMty2vbbqhg5CSFhKKLqhAwDsbBbZTIY3TZm6
qqen+8VbbrllOoBGFUiXhXIpgAWg8c4718x9ZPPm5yzTbBXCKVjteDFMtQeyXJybdp8ZOyEcWKY5
4/HHHnvh7nXr5iklsMrRt3K4ABNA/Ve+8pX53/rWt35BIONCeG5KSlXyl1beBdQZFJ9vm4P3NtVj
alyHybQR1Zd2XLzVm8Fv27ux8Xe70Jstqws+K7Jw/CQgpQChpPHeb67/Zda2P/zAgw/uUJelR3Kf
kSqADqB++fLlzevXr/8pgYxLOfiKhRCvVJKrp9bjOx+8BBecPgFk3gEyI18/GQBmAZg1ieOmT7Rh
za+3Y+uhU2Vq8eCcbZyklCCExL95331P7tm//8ann35aAugcyQphJC5AA1AHoH7z5s0/0ihtPJvw
PSprNueMj+L7N8xD46kOyGwGUojylmwGF3R14Ps3zMVF4yIVdgFnnylSSmia1vjjH/94C4CEkkFg
MxdUAYha4yf27vnzN6JRa4aUbj+fX1w8C1CZAXNdF+uvn4dI5xFIV1S0RDqPYP318+C6bgWVAEOO
pZQuIhGz9c+7dt2rFCAW1L8GVQADQHzdunVzp05rvtl13H7+qrh47SYF6f7yFSmBee+K41LTgXTd
8s/8/sV18W7LxcUT4l7fKtAnSAIMMZ5SAq7jomVG6/K77rprvlp669VSAKo0Ln733V97QAqXl/qH
lZgtUkq0TZ8A0ds14tlNF62E9vF7gXFThrxO9HajrXl8zidXwAWUhnBdftdd676dk0cQeQZRABNA
9KGH/rktGo3OkFIMaa7OLAErU6QUuCBiDO/3dRO0bRlIy/xBP8fEFmhLPgE6fwG0JZ8cJh5IY3zE
9CLzCvXLY+hxlVIgHo/P2rhx47Uq++o7P+BXAaja2ImsXHHrl4Xr+PA7lQuaKCSko1zAWQq76TNg
y78A/vkHgMS4AZ/DKFhWW7Eh65KOA4rKzH4yTBDYH+E6ZOXKFXfm5OJXpn4VgAOwFi5ceGEsHpsx
dNQ/GJWKA+SwvpuMm6R6rAGNF3qzvmEC0DDBu6awLyXU511fmf74QUqJunjdzIULF16okkMlu2QE
UAALgLVx43c/JaVkQwUpAwLBikXMKmAazscX6qoQoDMuhbn+CZjrnwBpuQQQZxI8UtWHWAPo/DYg
1jCgPsjKrWpASMnjKiUgpGAbNmz4eE4+lVIATUX/ZlNT07XCHXrZN/hSsFIKMHDG8ptuR+S7/wG+
bLU32wtSQlJIkBmXetaAaqCzLoMUhRri1ceXfgqs7UPgSwfGBKhQAOi5AH/jKlwX06dNW6BiAMOP
XP1kAhkAnXNuRixrous6Pv50uEygBOEa4jObocdjZ70m9c5JJA+0gxT0Lzde0i1O0fL3rwQYB//A
SmR+sakoJegpRGFjiPq//K28+hIXeKY+MW5A/Z4F6N8nFxe3JDBxnHlWS36qJ4vte7phOzirufef
MZWIRCKTOeeGbdu6klVJ2UE/CsAB6GvWrGkmhATYjRrcvwnhYMrN78e7blmMpKFBDBFXjCcUZmcv
Djz8c5z6vx0gRMvnAooECABMuUKmD2oBMMDnD7QAhdf0r78wByCliwWXNuBvV7dicmMaEEPs1hKK
3kwr/uWp49j81FugdDAR+M/pUErM2267bdqmTZs6lazKrgAMAF+8aNEVQkoMIac8/TeDSD/VFsLB
5GV/BfOji3HQzngHoIbDomha+zGk792EzIF2ZQHkQAUobIfoFwPI4qBPehpU3G4hBrEaxZ3zLIDE
Ja0xPLR2GnTnrZL6EAewdnk9XHcKHn22Y1Al6L8ZNBxCSixdsuTyTZs2veEnECzVV+QOdWqTmyZP
L23tP7T/BwBoDBf89ftwoq8Pru2WXA6l+zB95RKVjlWBkCuKStHguMWzWYjiGS+FhBDFFkG4ArLg
p3/9UrkAx3GwZsU08Ez70EvH/iV9ErcvHYfcZuVI4wApBaY0TW4tOHFdkhkp1QLkjnIz07TiJank
YJUUWAApXUSap6KLCjhZf/EEAGDqhXBdqRTAG4AiHNtzA3Z2oPnuZ94HsyDDWQBJZH52zpsGSNf/
IZ243oO5LTFs39cHQka4MSsB3bDi/RRgWEH5UQACgHCNRYK0r2jmK7SIhaztwHVc3/WJyJmmk0GC
wNQzj8K88Vakn3tMLQMLxkJIL/mjkK4LFFoEKb2Ub+c7oA3jIU4dH1A/Kdh/s5iAzPrvA5wM4pbX
j8Kx6T9OpSFh6npUWXVabguAvBJQQr0ZN7wVyF8nc1FzceQNAMJx4Dr+LYDrOmfSwRg4g/u2bEDf
lg2Dt0sI2Dv+AEspgf3GawNCbykE+p7YCDZzPpw92wdaAE3m/ySfTfQLdVUd/SaHGq/c+JU61qDE
9wM2vi1AqRUPqIAQEFIYclAQSLiuG8wCOOKMz8RACzAAWezz7TdeQ+en3+/VdfwI+Lyriq6VroB7
4hjcE8cG7w+H6o+3PStFADeWPzZHi8YmmAU48+d+ZFXuU8FnhxAQWmDm1O+uLeDa/hXAdVwQ6imA
HCxK73/90UOekF0X7tuHIIWAe+xw/vOiGGKwZWU/ZK4PMrgFIJoAgfT6UTA2FT86VUDVFIAM4ufk
CFyAKDiQ4bpiYGDXj96Hvwl73044B3bBOdo+sL6erjO/J7uHFqi6Z74/rgCCuADXLdoky1fvv6bA
BFIAvzGAlBIgAC3oJFWmO6gLcB1X1UfQmc4CGoPMZs7eltO96Hv60bN+bu/dgeSPHgCfOR/JR/9x
SAtAdBOdqSwIiBeDCAfSZ2ZUdQIUHJSQorEBKR67kmOAAFTNAui6PjDSlRJuUAvgOF5MSjX84XgS
t7fUQ6SOjqiNyS0bS7qOxhJ4bW8SlGoQwvXyDIEtAB9gAQzD8F9XQCqqAIWJjbp4Xb9Ah8LuToJJ
EiwITKYAUGgaw76kgx20DhfJI6WlzUYCIXiD1GH/6RNgjEEIia6kRCKIAoDjnS4HhBQHgYm6+MCk
WYWouAXIdSCRiBd1RtM0pI+cwPjeDDqEv8HjVAN56zA0Tctblg37urGhdTr0jn1l70Mh2Skz8E+7
u8A5B+ccQgi8to9i8VQA0p8l6+iJYXdHJwzDLBqburo6YOSrgZIIcCSs9DQwpSRfpkyZ6D0epiJe
xhk4Z0j++0uYZkbzweBwRRMSLWA4+fxvwXUOqlFwneNgWuLrB7PonTwLYLzsh0HBOLqnzMLd+9No
zyJ/b8YZvvOrbhwXrZCSlpgKFsjq03H/v/aCcQ7GWX5cdEPH5MkXglICTaOg1E9a2P9DK/4tgI8N
CkIoGOOgmgau62hpmYbdu8/MUM457IMdsLc8i9nXX4PMuHo42uA6SQgBS2fB24/h5G9eAbcdcDX7
NU2DYRjYmbLx8Z1JrJrSjCsbBSZRB0aQ9XkBGcrQIRheT2n46Y5eZIgGw9BBqddOXdfR1ZfFJx7q
xpeWtOAvpmdRb4mizaVCUg7HzmM6HtqSxO5jFJzzopne2toMruugmgZNYyCElrzxFuQpmIq6AEq9
DjLGoGkMcy+egz17Dpy5OaOgVINzshc9P30eYpi1d1bVaTIGZhhFftObLRSO4+KHHWk80v+YV2Bs
EOKAUgqNGTCY1i+W8YK2pM3wjV+kh+0DYINSF5qmwzBYXpFyzJ17ETSNgTEGXdcHfF5uRqAAww+u
Nzg6DJ2DMQ3z5s3Ba6+9jrffPp6/hmoamEYh+m/ZngVKoc4BDHZDDZquARDejl+Z4kFCoEzxWYSh
7qtzDcPKP1/fwHT9hAnjMffiOeCcwdA5dJ0XPCRSGSoeBOq6DsuycLovhWzWxsKFbfjZz57qd5Xn
78qHBm1kz4QGghCGkUzYRYva8sGlZVlVWQ76VoDCgwol3YBxWFYEptGHbCaLmTNacNVVV+APr/9v
gOaOXt5z1RVobWmGzjlMw4RpWtA0VvI4Fz+FXTpVSQRZloVoNIJMJgPbcfC+v1yAzs5O7D/wVjVu
X/O0tkzHwvdeC67rME0T0WgE0Wi0KvcOqAD+Qk5d54jFoshk0nBdB1IK3HzTjXjxNy/hjR1vBmvC
KGHO7Jm44QOLYBg6LNNAJGIiFouCc+bT99d4KjgajcK2bbiu6wV8QuCDNyzC+HGNePnV15H7Kpmx
AuccbQuuwhWXXwLOeX7mJxKJqs1+BFIA4S8GyEEIRTxeB9cVcF2pdsHSuPLKd+Oi2bOwdevreGPH
myUso85vKKWYN282rnnPlYjFotB1HYZhIBKJoq4ugVgsXvLavxAZLA9UxfMAABhjSCQSgBqI3CER
SikWX/9eXHfd1Th4sB379x/Eqa4eJJNJ9PWlyrSerz6EEEQiFmKxGBrq69DaMh3TpjfB0HVomgbO
dViWiUjEQiKRQCKRAGNVFUl1YoBCOGeor09A0ygYo9B1jnQ6jWzWBmMaZl/UiotmtQRrVo2Ty1oy
5q3xvZnvCT8WiynhB1X2Go8Bim6qLIGu62qW9yGVSiObzcJxvBgh9+TR+Tr7c+TSvJrmZf0Y01Ru
xEQkEkE8HodlWVXZ+BmMc6IAUC4gGo2qWRBBKpVCOp1GJpOF4zgQQqjs4PmvAJRSJXwG0zRgGAYs
y4JlWVU3+f3xfff84xJlEoymaYjFYohEIrBtG9lsFtlsNr9aON+Dwpzwc1vXuq6Dc57P8ZdrHCUk
RAA3cG7VrwBKKQzDmx1+j0PVMoM+EVVD1IwCFFKrgzUaGdUvZwgZnmAWYBSY5lFHQHmEFmCMEyrA
GCeACxgd0floQwY8FBhagDFOoFPB+WNBIbVDNU8FB98KCqkUQeUReBkYWoAao1oPh8rQAtQkQWVS
9fMAIZWiWucBfDwaFlI9qvhomAgtQE1SrYdDC+8Xct4TMAj0fkJqh6ASCbgMDC1AzRFQHoFXAaEF
qDWqeSo4tAC1RzUtQC4OCKkdqpcKDleBtUn1Hg0Lk8G1STCZBPym0DATWGsElUe4FzBqqNIqQIQW
oCaRMlAIEMYAo4dqxgCh+GuO6p4IQugDao/wwZCQAAQ8EBI+F1BryIBfFBhagDFO+HDoaKFaD4dK
IUR1X2sUUhpEycYfpVqA/OI/nUmnEoiHFqDWIEA6nTntN1Hj2wKk0+leUuHvsA/xDyUU6Uwq6TdN
48cCCACi/XDHwdbWljAPUGNomoZDb7Xvr6QFEADECy+8+CfGuM+Xm4el0kVjHM8+96s/5uRUqlBL
jeYIgAYA72KMjT/xztsvdHd1mj6UJ6TCJOob0+MmXPgBx3GOA3gbQFcpVsCPC3AAuI7jOKlM5iih
tPl8/w6/0QKlFKlU6rDjOE5OTqW6AD95AFu9t8nZv3ff1hkzWppTfaeDtzqkbJimhTff3L1VCT8n
p5LwEwM4qmL7c1/44hbDtJxz7ffC4hXdsJwvrrnjicJJWqpQ/VgAB0AGQHrbtm3dyWRyL2NstuOM
rRc91BqMcfT09uzZtm1bN4C0klHJr2L1YwFkwQ3sjQ997zvRWJ085+o/xkssVid/8IMfbFSzP6Nk
JEsVqt+cLgMwHsAEAInDhw9tlq4907ZLdjkhZYRzHYD256Zp01cD6AbwDoDjflyA37frCWU1dADG
yZPH/7Rs2c1LU32nz8Fb+kIaGsbZd669844/bt9+AkAPgFMAUn7qCLKrw5UVGA+g7tVXfr+mtbXl
w709XQGqCglKvK4ee/fs+9m1bddtVLP/OIATyhWUTNBtvToA41SxOtoPbZbCmZHJpANWF+IHw7QA
QvdNaZr2KTXjTygF6PVbV9BdndMAkuqG9tJlN91hRmOnGOf57w4IfyrzwziHaVmdH1q67Etqtvcq
WfQFEWRQ3y3VUkMDwI8ePYq9e/f9dvnyj9zg2rYu3JJXISE+4FxHLFHf+8lP3rb6pZdeOqmE36VK
oPX4SIK3XKRJAbBdu3Zl3tyx8z8/8tGPLpLSjeRe+hRSHgzTQiQW61y9evWnn3rqmaNq1ueEH2j2
YwQxQA6q4oFGtVkUvfzyy+ueefqXGzhjrT3dp0ZYfQgA1CUaYDvOng8tXXbHtm3bepULPgWgU0X/
gTdlynG2iwJIKAWoBxAFQF955XefmzN7zk3dXSe5nQ3zBEHQdQPxRIO9c9fOX7a1LdykBH1azfpT
Kvof0Y5cOdbvUuWfc98cQACwRx754f8cPdzxX9cvXjy/LtHQ6Ng2ccPYoCQ415FouEDajrt77R1r
v3TH2jv/W7ncQp8/YuGjTBYgBwUQUy4hoX43AJB77vnq3NW3rf58PB6fmeo7zVJ9yfP+dXDlhlIN
kWgUphlxepLJPQ9/7+Hv/v23v71TTaqM8vk9SvDJcggfZVaAHKZSgLgqlkoe4bLLLottePDBFa2t
LddYpjEZgGnbNhw7CyHlmFGKMy+S5OC6DkiZTqUzHXv37Hn1c1/44uM7d+7MBXW2WufnhN/jN9c/
HJU6382UBYipmCCiFIMX3vNjt97adOPSJfObJk9ptiJW3ND1CONsVJ80cmwnnclm+/r6+noOt7cf
fPbZ5/702OOPHy64RCrBp5W/7yvIu5R967WSB/yJ2jOIKCWwVDGUgjB1zVh/yCC3t+cUbLmnVMkp
QLacs76Qagw+UTPfVApgKsXgBYqgFbRltCuELPjXLRB8VpWcAqTVjK+I4HNUe7A1JXBdlZzwtQJr
MBYUQBYogNtPARw/BzpGyrkc7JywqSpj0QKI8Iv3QkJCQkJCQkJCQkJCQkJCqsX/A3IwHPmrjxOa
AAAAAElFTkSuQmCCaWMxMwAAMWeJUE5HDQoaCgAAAA1JSERSAAABAAAAAQAIBgAAAFxyqGYAAAAG
YktHRAD/AP8A/6C9p5MAACAASURBVHic7Z13nBzFte9/VR1mZnNW1korgSSEAgqAQESLYLCMwUIi
GSeurxPGAdtcf5797v34GrAvYDC+cG1j+2GycSD4YhsRjDGgYCFASAIJlFYBraTNu5O6q94f0z3b
0zuzO7s705POV5/z2dHMbk/1TJ1T55w6VQUQBEEQBEEQBEEQBEEQBEEQBEEQBEEQBEEQBEEQBEEQ
BEEQBEEQBEEQBEEQBEEQBEEQBEEQBEEQBEEQBEEQBOEpLNcNyBOSfQ702RQXMs3nSopS7OQMAHf8
dD6G4zMpxc+mmJGun8J6LFyPS8oolEInt5VbcQh3CRmA4mc4A2CL6ZCiNwjF2smZpeiqJU7FdxsB
pycAMgBFSzIDkMwImC4xLDGL0RgUUye3FVlNIs7RX6mtrQ2sXn3lmRMmTLh43LimqZyxKTW1NQFN
0xVFUVgg4OeapkNVlVzfE5EBDMNENBpBMBgSpmnKaDRidnZ0BoWUrW1th/ceOHDw6ccff+yVjo6O
kEPpkxmAqPW4aDyDYjAA9mivWWIrveZ4Xvna17527pw5cz9VXl524sSJk8onT54Ezjl6enqwb18r
9u/fj+7ubgSDIQSDQfT29kHKoviOSx7GGCoqyhEIBBAI+FFVVYXJkyejuXkqKioqIIRAa2srWltb
Q729ve9t3vzGC48++vDPent7w5bS24Yg6vppFLohKGQD4FR83WEA4or/+c9/8foTTjjhqtmzZ9dO
nz6NhcNhvPXWFmze/Aa2bt2Gffta0dnZmev7IHJITU0Npk6dgrlzT8CiRSdh/vx50HUdu3btlu++
+27Htm3bHvyf/7nnHpfy2xIpdENQqAZAsZTeFnvE11euXNly8cUrb2tsbJw7b95cfuxYO9aufR6v
vvoatm9/B6Zp5rrtRB6jqgrmzJmD008/DStWnIu6ulq8/fZWcfhw29ann37yG88888xuh+LbRsCW
gutchWYAuKXoPofya7HR/rrJ11zzqVvr6uqWSgn+0ksv49lnn8XmzW9CCJHrdhMFCOccJ520EOef
fx7OOusMQErZ29ez5bGHHv76HT/5yV7LCERcEi0kQ1AoBoA5XP0E+exnPznxxhtvunPSpEkLAPAN
6zfghq/eiO7u7ly3mSgiqqurcdedt2HpyUsBSHHgwME3brnllht+85vffJDECNiGIO/DgkIwAMwa
8Z2jvk/Xdd/Gjeu/PnPm8Z9kgHa4rQ0HDxzA3r378O2bvpvrNhNFyH/96D8xZcoUTJo0CU3jmiCF
NA4eOvTISSed9MPe3t6QpfhhS+zHee1+8jR+J5coAAIAyiwpB1Dx61//+syOjo6/zZ077zojGtX2
7t2DI21tME0TlZUVYAwkJBmXiooKmKaJtrY27Nm9G5FIRJ0+ffon2tra/vbAAw+c6einAYfk9Vxy
vhoAZo30AccHWqbrevnOHTu+d+211/7K7/M19fZ0o6OjPSGx5/f7c9pwonjx+Xzxx0IIdHV1oqe7
G7quN1x99dW/3LNr1w90XS+3BirnwKXnq7edjwbAjvcD1gdZBiBw2WWXjT927OgfZ8yceZWUgkUi
YRiGMfiPGSMhyZq4MU0D0UgYQphs6rRpHz929OhTq1evnuQcuKyfeWkE8s0A2PG+04UKPPbYYyse
e+yx58rLy48zDQOCpvKIPEOYJkzDQHlFecvDDz30lwcffPBsVz/2W307r4xAPhkAZn1IfucH99xf
/3rZqlUf/ynnzG8YUUhpl2QPJawEJN/I9efhhQzd76Q0YRhRMM4CV15xxf+8+Pzzq9yDmdW/8+YL
VHPdAAvmUHyf/XjdunWfXrp0yTcAMNOIpn+xvPl4M0esLNkt+USisiRzl0sCKWEaUSiKxs865+zv
v/76P5sWLVryM+tV7lD+UD58iflgAJhD6eOyfevWbx4/e/anpBQwk8T6UrokT9VirEg5sGBt7vga
fHTedCybPhENlQHUV5bDl+MFS2HDxLGePhztCeK13Qfx1Jbd2PpBJ6TkliHIJydzbCSYX3f/c3U8
w4hCUVW2YMFJX9m2dWvFCXPn3u5Qfvu3c24Ecm0AmJUcSVD+dete+8zxs2d/SgoB0xys/OldtrCJ
jfixFaqnNjfgOxcsxbwJtUBvZ0w6DgNHIpA5rnLUOccEVccEzYd58yfic6fNxTttnbjlLxvx991t
lmLwkvQITMOAoqiYNXv2ZzZuXN+1dOkp91kvybhVj9UL5MwI5NoAaG7l//Of/3zJ0qUnf13K0Sp/
4YcAsdJlAY0L3HHp6fjI3Gbg2EHg/X2Dh5pcY5qAGQTCwZhhYnsxu7oB939iBZ7augc3/vEVRIWE
lBycF483kC6maUBhKhYtWvLV5557rnPFihW/SxLLRXLVvlx+I5o7QfLwww+eff75538fUrJkbn/6
5DpZNHoRIjYwNJRr+OO/XISLWxogd22B7GiDFAJSyvwWIWJt3fUWVs5oxB+uuwj1ZRoAYd1b7j/j
0cvoMA0DkJKdc87Z33vggfvPSJIUzNlAnCsDoDhKe30AfJdeunL85ZevuQ2QijGChF8ycl0xNlqJ
xfsmNC7w66vOxQl+AezfCRgGIGRhiWEArTswNyDwm2s+BF2RAExIKXL+OY9WxoLVp5Urrrjyzksv
XTneUd5u579ykszJhQFgDsX3A/Brmha4//4Hf6FwHohl+4eb5htOCo/YCBpz/W+/5DTMrVIhD+8t
jFF/KG/g8F7MqVTxo5XLAAhIKQp4o5Wx9UvTiELhiv/++x+8T9O0QJI1Lp4Hr7kwAM643wdA37Zt
63cqKipbDDOaoc6Ra1dx9K7/suZGXHzCVMgD7wNCJE83F5IIAXngPaycOxWnTGko8FBgbEgpYZhR
VFRUTt+27e2bXLNfPks3PMVrA6A4FR+A7777fnbajJYZHxemkbGMdq5dxdG5/jG5acViyLb9kKaR
+xE8U2IakG37cdN5i+L3WYihQCaQQkCYBlpaZlz+s5/dc4rLG/Z5HQp4aQCYay2/r6ysLHDVldf8
p4RkhmGMaaBJjAByPVKMTGJOj8SJ42owt7HKSvjJ4pKONswbV4s5jdVW1VzhfU/OPjaWvmqtYWGf
uOaTP3CEArrjZ4bMzfB4aQDcG3r4Xn31lS/5A4GGZIt6SgVn7P+ROVOB7vbicP2ThALoPoaVc6cW
QS5g7BiGAX8g0LRx48YvJNnoxrNQwCsDwJ0ZfwD6JRdf3Dh37onXCNPMeDFLrl3FkbmVA8PKKdPG
QfS0595lt4Qdvxj8zMvAjl+cmWt2d+CU5vEJ95zrz9/rEMAmFgqYOHHu3E9+7GMfG+/WD69006v5
x0Hbef38l7/8T4VzNRLNRg2EZx7UmHEOgo0VZUDbwcQnc4T6ie+AL/5Q/P9i0/MwHrh5TNeUkRCa
GsoG/h8PA0oTwzSga7p6zz33/N8nnnjiS66zB6LWjkJZxQsr49yzXwegr1mzZkJDQ8NS0zSz0tlz
PVKMzgMAqv0+yEgk5/E6O35xgvIDAF/8IbDjF43t2uEwagL2phql7QHEPgIJ0zQxrqnp1NWrV09M
sr191vXTKwOQcGO33XbbvzHGeKzUd6xz/snm/vMgYZRm8s9p//yaCpjGmONtNnUWtK/dDd9tz0D7
2t1gU2eN7O+nHJ/0i2RTRnadQWIasXu0GLj/3H8X6YmTzPRb0zTAGOO33/5fN7rOuNC98NCzbQC4
S/n18847p3bChAmnDSg/YZOJOBtVddC++CPw6XMB3Q8+fS60L/4IqKpL/xpKin6nqJlpI+FAwhQG
JkyYdOYFK1bUufUl2zqabQNgH9ih2jd2770//wrnTDFF9nb1ybWrOGrXMtU60xEIP/E0sLLKxM+j
rBL8xGXpX2coxjwjUATfU4YxTROcM+W/7/3vLzl1xaE7WSObF2cuS6YB4JMnTz5bZCn2T3zrQkC6
3Muxj5Csqi7F8/XpXzvV72VkBLf/3nnfhfJ9ZQkpIUwTU6Y0nwvg5iTnXGbtjIFsegCDTuq99957
T9V1vco0zaxOORcsmViEk+r+ZeL1WWUd1NNXQj19JVhl3aiuMWopULLZZ03ThKZrVXffdddi1wG3
WU0GZtMDsA/pjBuAj33skmulRNaP6iqczSfsrbOspGAGPACZQnud1+bTToDvhjvAyioAAOqln0f4
rq9D7Nme9jXG1j4Wv/dUu+2WGkIISAlctmrVtdffcMNGlwegZuu4sWwZAOaK/9VAIKA2NjQuoB19
h0AO4X6P5BrDXFtffX1c+WHlCPTLr0foR19I+xrgCtRTLwCftQgAIN7ZBGP9s8BwuZ3CdQCyjjBN
NDY2LNY0TY1Go4rLE8jKzkHZMgCKY/TXAGi33nrrQq5wPRoJZ+g+Uk+tFNKA4mxrWllyVYN+yb9A
XfZhQEoY6/6CyJO/AOJ7KKTW3rgH0Dx70Kt82hzHew9/DfWU86EsOjv+irL4HEgAxqvPDNl85/15
kWDLLCOZih45QhjQdJ9+yw9+MO/Gb31rk8MA2PqU8Zr5bMUWiqvh/IILzv+wF+5/jFzPF49S5PDF
NNpHr4N24TVg1fVgNQ3QLrwG2kevG/id1Pm7+O9ATVJqrmojuoYya/GgOFaZvXjY9scungef9Zjr
ADKPEAKQwEUfuejDLh1Ss7VKMBseAHMoftwATJgwYWGuN7AcnsS56jFn5BNi3DQ6UBohgHbah5M8
dxEij/+3dY2htDeNKb50r1FeOXjUK6tM4z2Gftn5i5mqHbBzDCP6LnKEkAKTJk5aZA3Obj1imQ4D
smEABjW8trZWKysrnySkN/H/yJNKsU4mRGyzCn9THZqWzkegoQYsVVHMMER6+9Gzex+Ovb4dwjTB
GIeicFfnGzAQUrK0OjurbkjyXHpTfMP9jhfXkJYHkOrILXt1pBACCuc4Y3EDZjVXoapidAvkooZA
W3sYL248jENHQuCcgXN7u/L8MwRCmCivqJhcWVmp9vT0FIUB4F/84udbFIUr0cjY9vrLDrF6bCEk
auYeh3nXrUbtrOnoFlGEhUiZER8OhXEcp6jQ+iPY+acXsPPhP8GIRsA5B+epvLkxzGOOZPTOxDVS
pgmGa3/q14UwIYSA36fgS2tm4aqLZ6IyYABG3xiS4AzgOv79Cwvwxo4O/PC+t7Bpexc4l5ZBzq+d
iqUQ4Kqmfu5zn51+++13bnfrUqaPG/fEAJx11jkLkQGXOtPEth6PKf+M1RdhzrWXYn+0H+91H8mY
mQ1wFc2XnYfJy5fg1e/dieDBNgBIagSkiMXYo8H+u+Hi98xdI8VU4bDvkfx5IUyYpsDkJj9+8R+n
Y8Z4Ewhuh+wKDXm99GFYOLUJD916Bn7xu3dw2292QkoJRUFeHV5i68h55104//bb73w3SRiQ0URg
tgwAdxgC3jxlyqxYAjBzBiBZhakt6YUAEqYZc/lnXvNRzLziI3irrx3hDJco94kItvW2Y1JtOZb/
8Ft48cv/AbO7x+H+Ih4CZMQDGGoOL10PIJ1rjMkDcN97zOWvr9bwyI/OxLiyI0DvoWGuMwpCh8Aj
7fjXVbMRjkrc/ch7YExAVVlankBCzj9LBWixEAiYNq15tlOHHJJRMn1B5mosB8Bq6+uaB4648kKG
Y8Dtrz5hJmatvhhbe44hZERjO9lmQfYHe9BZpuKkGz8L04x5HtI1HMZ2yRlaUt6R/fqQZbzeXSPd
e7C9MNMU+PGNi9BU1g4ZPJC170EaQcjubfjSmllYNKsaQsQGgnT7jRcipUBtbe00x/RDgj6l0dC0
yaYBiM+fBAKBJi9nANI5491O+s399GXYG+pB0IhaScDsyZ6+btTPn4W6BbOtUUPG2xubBkwxtKQz
zKQb42fsGilk2LpXxD0A+3uQEli+sA6nnlgD9Ldmt+ZWSsAMgYf24dufPiEh8ZpOv/ECKSTKysrG
OfSJuR5njEyHAM5Gxq2WyhV/vkT/zmy/r6EGtTNbsKPrsCcFaiYkDvb3YfKHTkf7m+8Mjj2tOoDR
MBC/p4jN07j2SK6R0kkYrv2uPxQi9n2sWjEFIngIEB7tDxk8jAWzpmBCvY4P2mPGP5YUzD0SEpqi
+JJ504VgAAZ5AYqqqhkLktJpxBDW2mnxGxbPQ0c0BNND7+RYOIjj5syw2gLEKhcHCoHGPguQ6vU0
4vNMXmPI1+2pTxnvzyfNrgciO1NnCTOOADc6ccZJ9Xj8+Q/i/SIvzi+UEuCK7kUIkC0DkCCMMS1/
ZgAG5vwDDbUIWnG/VwRlBP6qBgghLMUfqLxzhgWpEB1HwGsbE59rbxtRGW8qRnaN1F7C0O8x+PeE
EKir9AF9ocxl09JAGkFMavBDCAHOMz7FPiYUzlUvShKzbQBiT3KmCCM/PABnEQr36TCEyOjsxHAI
SHBdi2fB7Y/JNgbDKUDk70/Df8lnBj3ntQcge7rAKqoTX+7tTGsWwDkDAuvefTqH7PG2ToQJA2UB
JaFCMB9WJsrYZ+TWzayUMHqyKzBDHk20ukpMYzXqHpcox8/7Q6IHIIaP0/sfuRuQEvqZKwFL+fsf
/Wl8nX1aOQAjOng9gBEdUQ4gumU99GXnJ7we3bJhFHkGOxSQHrr/8cYk9Ie88QAkwBMTRCzF4zHj
SQgg0xyARsKg5LhD0vUABhKC3nY8IWVKD2DYUCkaQd8Dd6DvgTtG/L72tY33t0KdtTDhNeO9t0dU
Chz6+9OQUkKbd0qsWVvWI/zyn0btAaRj/DKOtfApbQ9gmMmOTOEwRQUXAgxBpi2sTH3Nob5E1xrU
dLLjGUfIwetgGcuMlRxiDt9+re+XN6Pqe/eBVVTFXurtRt+vbkFCMmKYa8AwEH7xCYRffGKE7XN+
B9Zz8fAnFx6Aq0+MKARwT4NmrGEZvNbQeOIBZPg90mrEUK/FGyVj7n9OPIAkfl0mVr4NHb5b7vvO
Lei4/mLoS88BAEQ2vgjReXRE1xh1+xz3Htd/WGGR16GYlGCu9uQ+A5BAMXkA3jGUG+d0P6UcmIf2
EukIAWTcGbAblEUPwHFt0X4Eob/+dkzXGG37Et1/+94zHCOm2RZnG0pxe7KiNABp+wASsfJUrw2A
EEmNeTrTgMNhHmtL/vzRwyPYFTj182P3AJB8IJMidoCol1gbcOTYYc0pRWkARpACgDAlhOntyCOF
TJoCyEQ2KbLhechPfiNhik72diGy8YURXHtICzCm9sU8ALg8ADv8yc0sgFf7/+cjRWkA0vcAZHyR
iJc4p8Acz6Y3CzAM5rE2dH7vM6i47jtQW+bA2LUdvb+4OaVnkAwRSX5gq4hEMnwugOO5TIQXIyW+
Bog8gKJiOA/A/imtEdfzHEAKDyAUNcA4B8a4c3L03TfR8c01o/57Y+eW1M+PxQAoCoJRI388AGtv
DXdbSgmPDMBwJaajvWayaRiZdgwgYc0FezzySDl4GpBxjs7+CGoVHTLa72l73IQ3vYzQi0/Cf84l
8edCLz6J8KaXx3Rd5tPR2ReOGbm41tkaKHI0DchHMA3o7Mep+l/GGpfh6yXHOw8g08USQ6z2ZEO4
cczxDzkrBBJgYOCMx79mIQWO9odQp/sgg32eticZXT/8GoJrfw912vEw9uxA5PV/jPmaTPfjaDAc
v3dYui8gLf3PQT2GlAl9Yqi+M9wq44zh4cdQlCGAoiowU7nRzlAvXg7sdfZZxkPN+I61nGHT4U7M
aqyH7DzmbXtSEN708phHfSesph4bD3WCcdd0G4O9H1rG3ist7BLSNFIAqpqVXblzTlEaAJ/uQzAY
TPqa09ILEZt68tIDYABMU1gjDY8rAgfwbGsXrjl+FrBnh/dz4tmGMfCaBjz3z3fAGY/vhSCtEViY
dhLQw/uWsRmgdDwAn+7zrl0eUrAGIPmuLbHX/H4doVAKA+AI9aLdPQgwxVPXU1dURHr74m2ILUMF
hGDY1RfB9s4gjqsfD7PtoGdt8gJl3ERsa+/H7v4oOFcc9x1LiHb3hVHBVEAkn4HIBoxpONIVTCsF
4PPp1t8k73uFSsEagKGorqpCZ1d30tcY57EklOAIHmxDo6p56gFU+jT0HT4abwdXYstRYZqQAH7y
5gH8dHkL5NHDgOnR7jjZRlHBJ07DT1/ZBcYVcEWBoiix8AsAkxz72/oxp7oCMnQ0jQtmCLUCO/Z3
AIwP9IsUylxTU530+UInj5bpjoyh9m5raKwf5NbZ/zjjcQnu3As9YiCgqFnfD9CWRn8ZOt5+Fwyx
NihciQtnHG93h/H8gU5oM06I3ehY9r7LBwGgzTgBa/d3YEtXOOF+7Xtm4HjpjXbA35jWpqKZEChl
6A7r2LgjlNAnUvWbhob6vNgvMNMUrAEYiobG+pTLKBhncYEEPnh5A2ZU1kKaMutSpeioFRztr2xK
aAdXeFwY57j5rUPYYfqgNh8XX4BTkAJAbT4O75k6bn37A8vjcd7rwGfwyN870WPWgSkVsVxAloVV
tuDxFz+AAEvsEyn6TaNlAIoNDw1AqrnT0Yt9zBN3TeVOnTxpSA/AOQIde+E1lHX1Y2pFdVZHfpUx
nFjXhH1PrgXCRsIIaLdJVVSoigrJFHxrw168p1RDP24+wBRPlCKjwhTox83HTqUKN27YB4HY/SW7
b4Ur6A8x3P3HVqD2REimZnX0Z+VTsKfdj1+t7UjijST/N3XqpISyYc4R73/Z6Nte4ZkByLxnOWCe
GRuwAIxzTJg4Hj6/L6U1d45CMCV2/eq3mAIFx1XXgTnKgzMlVZqOk5sm4shL69C96e2E9+cKH9Qm
rnB0C+ALr+3Gc10m9IWngjdNLAxvAAAfNwnawlOxtsvEF1/bg24x+P6S3fMfXuvFgy8cA29YAqZW
DEwNZkoA8KqZOGJOwQ337kXYwKA2JRO/34fxE8YP5AhYrM8NnC/IshE5eUJBJwFj5+zFptLcj1ta
mvHOOzuT/h1jDIoyMK9rdvZgx133Y9Kai3BaSzNaezpxNNiPoBGFMYoEIbOy/dU+P8aXV6AeCvb/
4Vn0vr4VqqpCsZJgip0AtFBVNR5TCiFgmgw/2HoEf9zXhc/PmYx5k1sg2ttgdhyFDAUhI+HcJwoV
FUz3gfkDUGobwesa8U53GPeu34e3uiPgigpVUcA5j99zwp9b/7fv+ydPd2JfWwTXX7IQlawdsv8D
yGg3YEZGNzIyFUwNgPnrgfIp2LAzhP/zwC509cuE72Ko3YBnzJw+sI+k1c+cfa2QKXgD4FSk2JcS
+2LmnTgH777zXsq/VRUlsSYgFMGBX/8BvmmTULNkHiY3T4JeXwFFH/mptFIIRPtDCB5rR/emTdjx
2huAYcRcYFsZLJczVbsEE/Gf7/aZuGFDK6aXKVgxvhILG2agPqChxq/Bp+S2QCVsmugMR3G0P4o3
j/XiuXf2YHe/CcYYNFVLUJjBpyNbhVDcrseJ/XtqQwjPvbkLa5ZXYPnc6ZjcFEBVmQY+ihA8HDVx
rDuKLe/24Il1+7Hp/Sg451AdRjhZu5zMO3GOZQASFX84w1EIFLwBcH4RMYl9OTNnzkCgzI9gMNXh
kgyKOuD2McHABEO09RDa9h3E4QydSx8fOVRlUFtTt0uJtYezeA6BCYa9YYn79nRB7u4EMrA7T6aI
VzNa96qoSoLiD32/iLvfTLD4z2BU4Ncv9OJXz/dk9Htwti0d5S8rK0NLy/SEvuUceMgA5BDnF6Ek
jDQKVFXBksUL8Y9/rB/iCgyqEksM2oomHasDM2oAHAYqndNoYx4Cg2Ackst425yST7inxQZGypHd
r/u7yMS9xqstXeFiLIE3tFuxZPFCqKqSYLid3gMZgBzCGIvHcaqqgkejCWHA0qWLsH7DZkSjQ+03
z8CV2PQglxxCSHCrw2XSANjKMJL15owpUDggpQCXPL5jUP4bAMRd5pFdI3a/TJjgUsm4ARgwSOm1
TdM0LFmyIMH9Txh0XDmcQqSAdwWOoapKXGxDYBgGFEVBIODH0iUL8dprG4e9TmwmAVD4QIfLlAEY
6yYTdtsGzhDIXwOQiQ01FG7nNTJvAEbSvlNOXoRAIBAPFQYGmwHJzpSdd99tQXsAsNw6VVVjoiiI
Oiy0aZo4/fRTsH37jpSlwYNhCUvV84t8bls2YAm7h3tJVVUlli1bMijeV61BRlXVgnf/UQwGgDEG
TdOsL2XAA7DdNU1TsWLFWfj9H57OdVOJAuLCC86FpmmuvJIKTVOtn1rBu//wzADI7O76zLkCTdOh
qhEoPDbdZlg/hSlw3MwWnLRwPt54I/lWVwThZPHiBZjRMg2c8Xj1YryKUVGhaTo4V7LWnyW8iwIK
3gOAVUyiaRp0XUc0GoVpmlBV1TrzXYEQAh869wwcOnQYh9uO5Lq5RB4zYXwTzjl7OWD1K8Xh8mua
Cl3XoWnaoIKmQqXwgxgLVR34cuI5AVWFYsVqqqpi1cdXoqaqMuVxKySlLTXVVbjs0pUDxVqOfmT3
L13XoapFMW4CxeIBwLLWuq7D5/PBNE2YpjkwnywEotEoKirKsWr1x/DoI79HX3/yDUOI0qS8LIDL
V30UFRVlVu5Ig6YOxPu6rsUNQLGM/iiGaUAnMRdNg2FoMIwoTFOBEAqEiK0ui0YF6murcfXVH8fj
v3sanZ1dWW0PURhUV1Vi1aqPoq62Bowhnky2p/p0XbUMgAZNUz0I0ItwNaAXMMbg8/ninsBASKBA
UbX4Ypua6mpcecWlGNfUlAeOJ0kuZfz4cbjqylWW8luFZWqsz9h5JVt8Pl9RZP6dFE0IYKOqKvx+
v7WazoyXlMaIFZUYhoGK8nJcfdVleOnvr+H1zTQ7UIrMn38CPnTO8nhFn6IoUDUNuiPZp+safD4f
/H5/UcX+NsV3RwB0XU+oJ3fDGItXC557znI0N0/B8y+8jO7unpy0l/CW6uoqfOic5WhpaQYwsDxc
03XojlHf59MRCATg9/uh63qum50VitIAMMbiRsAuJU1mDAzDgJQSM1qa0Tx1Etavfx2bNm8ZZu0A
UajouoZFc0P0uAAAEQhJREFUi+bjlKWL4vv8225/bOTX4rNIuq7B7/fHQ8lic/1tPDEAdmGDl+Xr
nCvw+fwQQsbFjvti50HEHhuGYdULqDjttJOxaNF8bN68BW9u2TrEUmKikCgLBDB/wVyctGAe/P7Y
/v5SOsvIYxn/WDGZao3+/rhks+gnKdK7NGBRegA2sQVBgfj/7eWgcC0NNQwDpmlCSgm/349ly5bi
lFMWY/eeVrzzzg7s3bcf4bB3+9UTY8fv92HqlMmYM/s4NE+bAsVRtx+P91UVihIb7Qfm+WMjfyAQ
iC8EKmaK2gDAZQSSGYBolIFzBYYRjYcEUkpwzjGjpRkzWpohpURb21EcPPgB2js60d7Rid7ePoTD
YUQiUc/PFiRicM7jSbrKynLU1tSgtq4GkyaOR1NjwyC33V6xaI/6imLN91tuv9/vi7v9paD8KOzT
gdNHUTgCAb+1Fjz2/1AoBM4ZFIUjGo2C89j8r+0NOHMGjAHjxjVg3LiGnLSfGC3298cSFvTYhT7O
Kj+fT4ff748bgNhOQblccl1spwPnGNsTsDtCrFOEE1Z72asI7SlEpyHIt/X3xNA4dyZyLud11vbb
yT6fz5dQP1IMy3zTpWQMADBQKGR3BE3TLDc+gmh0YCnxgPJLCGEm7O+fqc1CiMySuOuPcy9CxfL0
FEfcr0DTYiW+TuUvliW+I6GkDAAcU4TObZ1UVUU0GkU0GoVhqPGZgcQ1BbYXkL/78pUqiUd0DWy/
NmgzD1WFonBHkY9elPX9I6HkDICNoijw+/3xJFA0GkUkEoFhGNaSYhE3BO5NKt2bhpIhyA2JW30N
JHbdXoCt+ANz/AMGoBj29RsLnhkAr088SQ8GRVHh98c2FNE03fICjAQxyQDkJcMZANW1nt9e2Wc/
tv8u374+OhnIY5y7C+u6nqj8Vhhg1wm4vQGQAcgZ7vMInCf2uEM85z5+pTziuymq5cBjxZ4iVJRY
QYgzD+CcESADkB8kMwDuzL8d/ycqfb5/X7QrcM5xjiKwlNx2/ckA5AfJDABcBV/E0JABSBPngaKl
mjEmio/SqXggCGIQZAAIooQhA0AQJQwZAIIoYTwsBKLSWYJIBy/1hDwAgihhyAAQRAlDBoAgShgy
AARRwpABIIgSxptZAGubY5oFIIjhkfBuPRB5AARRwpABIIgShgwAQZQw3p0LkJ97ghFE/iG92zzH
u7MBC2AfFoLIF7zSFQoBCKKEIQNAECUMbQpKEHlHMW4KSvpPEOlRjOcCkP4TRHp4qSeUAyCIEsbj
bcHJByCIfMJbA0D6TxB5BeUACCLPoBwAQRCeQHUABJF3FFsdgCT9J4i08VBXKAQgiBLG01kAcgAI
Ir/wbj8AigEIIk280xUKAQiihKHFQASRb3ioJ+QBEEQJ49mWYDEhF4AghsNLZ5k8AIIoYWgxEEGU
MOQBEEQJ4+FqQEk5AIJIAy/1hDwAgihhqA6AIPINqgMgCMILaD8Agsg7im0/AAtSf4LIL2hDEILI
N2hDEIIgvMDD/QBALgBBpA3tB0AQRJahcwEIIs/wUk9oMRBBlDBUB0AQeQetBSAIwgM83hGIIIjh
8FJXaDEQQeQbHuoJ5QAIIu+gHABBEB5ABoAgShhPcwCSIgCCGJ7izAGAcgAEkWdQCEAQJQwZAIIo
Yeh4cILIO7zTFc92BJKgJCBBpIOEd2MlhQAEUcKQASCIEsabxUBSCgZwygEQxPAwBggphBfv5YkB
EEKYjHFO+k8Qw8PAIYU0vHivTBsAmUyENKOMMY30nyCGh3EGwzCMVPqUyffyJAdgRE2DcUo3EEQ6
MMYhpYx48V6eeACmaQR1XauiHABBDA/nHJFIJOSFB+BJDqC/r+9IINA4jvSfIIZHUVT09ra3OZ6S
KR6PmWx7AACAY8fa944bP/FE0n+CGB5V1XCs/dhe19NZKQ/MdGCe1GXZvXfPDs45OFcy/HYEUVxw
RQHnHLt27X63EJOAdgOFJRKAfOGF57dISKiaOsQ9kZCQqKoKCYm1f3n2bccLwqVTGYNl8mKWQSkH
UOH46a+oqAgcPnxobSjYr/T2dGX4LQmieKiorIY/UGaMGzfh/N7e3iCAEIBeS/osyViRUDZyAAmj
PwDZ29tr9nR3Hygvr5gKSQaAIFLh0/3o7ure39vbazr0SboeZ4xsGoAEl6W19cAb8xfMnwrGIGlZ
IEEMgjEGzedD67Ztr1tPZT0EyEZ1jrOxpv34f595ei1jDJqm5TzOIiHJR9F1HYwxPPnEk2uT6VAm
XX+bTOcAAEBz5QHKAfj9fr/v6JG2v0QiIb27qyMLb0sQhU1VdR00XQ/X1tZfaBhGxIr/7bjfzgNk
dI1ANgqBbKtlOq1XKBQSHxw8+ObkqVOXdneSASAIN2Vl5di7Z/dmwzCkywMwHLqUUbIVAphJjID8
7eO/e5hzBT5/IAtvSxCFi88fAOcKHnns0YesmEC49MdOCmaUbIQAAOBzTQWWAfADUDrajz3FGKo6
2o9k6a0JovCoq2+EaYquuvrGSyxlDwHod0z/9QIIZ/p9s7VEz+m2GJYFMwDg/V3v/T1QVk5VgQRh
wbkCf6Ac7+96/yXrKTOJDpnZeO9saaG08gu2KPbjN9546+1rr71mDWech0OhLL09QRQOldU1UBTV
vOKKq769f//+EIAogIg14jsl42TLA5DWTUQt62V7AeaGDRt69uzZ/WpFZRU47RFAlDicc5RXVGHX
+++9vG7dum7X6G849Cjj8T+y6AHYaMk8gXe3bX/jiquuXA2AhcPkBRClS2VVDVRNF5/69Ge/sWvX
rqBD4Z0jfyhbBiCbQ7BwWDGnmM//7W8dra37/llZVUO5AKJk4YqCispq7N2zZ/3atWvbXSO/c/TP
2gah2dY+Zr0HtzwAzXpOffP1zRuvvvqqj2uaroT6+7PcDILIP2prGwDGo6tXr/pKa+v+sGv0Dzk8
gKwkAOHBnoCGIw8QscQEYL786qud69e99kh5eSV0nz/LzSCI/MLn86OsvBLr173y0CuvrOtyxf4R
Vw4ta2SrDsCJ7qgFsEuDdQA+VVXZoQOtj5eVlzccPrTfg6YQRO5hjKFp/GT09fYemTh5ymqr8i9s
Kb5d+mvXAGR1c1AvAnBpeRqKQzgARQjBqqsq3z19+RkXcs5ZKBT0oDkEkVuqa+uh+3zy9jtu/9bf
/vZSmzXy2x5y0BUCZCX5Z+OFBwCrMrDc4QUErMpAHQB77bV/fGXxoqWXHT3yAYLBPo+aRBDe4w+U
obFxPDZsXP/b5cvPusdScHvhT9Ax+vdla+7fiVcGgFvKH3AYgjLLAGiqqrK9u9//VX1D4/QPDu2H
aXhyKApBeIqiqBg/cTLa2tren9o87bPW03bRT79D8YPW46wfD+ZVJY5wuDhOMQCYhmHIj1++6oZo
NBysbxgHxpDztdkkJJkUxoCGpnEIhULBVZev/qqlF6YrQe4UT84G9HISXrimBe28AAOg7N9/MFJV
VbV92WnLVvj8Ad7f1+th0wgiezDG0NA4HoqqmXfd+eNvPvDgQ/ssy2Bn+kMu8eRUIHhsAGDdtFPx
mdMYPP/8C4daWppbFyxcdJau+1h/P+UDiMKntr4JvkCZ/N1vH7/l+hu++qr1tOGI/e2En70JqCej
P3JkAOBSfO70DJ566k97li5e0jNnzpxTFEVFKEhFQkThUlvXgPLyCjz717/cs+aKK5+2nna6/WFH
AjCU7Xl/N14lAd3v6bcSgs5ZAd0SBQBefPG565adeto1wf4+HDva5rAdBFEIMNQ3NCFQVo5X//GP
B8497/xfWi84p/z6HRLMZs1/KnJViC8dI78zFIj/vP/+37y+ZOni7tmz55zsDwRYsL+PjABREDDG
0ThuAnyBMvnC88/9/IIPX/Qb6yXhivuDrpJfz1x/m1waAOEKAZgrHGCPPvrY9unN01oXLFy4vKy8
nAeD/RDS88+IINJGVVU0jpsIRVHFbx9/9JbVq6980nrJnfQLu9z/rNX7D0Uul+Il2+OcOcISBQB7
6umnd1dWlr+9ZMmSs2pq69VoOAwjGs1BcwliaAJl5WgaPwnRaDT4k7vu/OZXbvi6nfCTDrc/5FB6
2wPIWYfORQ7A/f66lQMIOHIDdpWgZtcqLFq0qPLJJ/7w46Zx42d2d3Wgs/0YhQREXsAYQ01tPSqr
a3H40KHdV15x5VdfWbfOPgLLrfxBlwGI5LIj59oA2G3wuYyALZolcU/lby+s/deTTz3tCmGarP1Y
G8K0foDIIT5/AHX1TVAURW5+/fU/nrb8jJ84XjaTTPc5lT/rtf7DkS+7cdjxD3NNFdoGys4V4P/d
/8AmDvHPBQvmL25smlChajoi4SAdN0Z4CucKauoaUNfQhN6e7rY7br/jpms/9emnHb9iOpb1hlyL
fDxZ6JMO+eAB2NjTgz5XKOCzwgF7WzGGWLKFPfPM059ctuz0q1VV1bq7OtDT3QkhKElIZA/OOSqr
alBVXQsjGjXWr1v36IUXXfxLa0mvjXMPjHAKA5Bz5UeeGQA4cgJuA+A0Arqz3aefemr1fb/8xb9N
nTbtZIUrvLu7E91dHRBmTpKqRJGiKAoqq2tRVVUD0zTF3j171n3m05+5dd3Gjd2OX3Nm+p3ZfqcB
yIuR3ybfDACsNmmWAfA5EoLOxKDmDl/OPfesurt+fOf1LTNmnqGoqtrf14u+nm4Eg/359HkTBQVD
IFCG8soqlJVXwDSi5p7duzd++1s33f6nP//ZfbKNOYTy22W+Wdvdd7TkowGAwwjoLi/A7woHNPeK
xpNPXlR5990//dzMlplnVVRWVpnCRF9vD4J9vQiHQ5QrIIaEMQafL4BAeTnKK6qgcI7e3p6unTt3
vvSlL3/p55s2veFepSZd23c53f6IwwB4tsBnJOSrAbBRkngBPocnoLpzA06++93vzrvqyjXXTJw4
8SR/oEyXUiIcCiIU7Ec4FEI0GoZJoUJJoygqNE2Hz++HP1AGnz8AxhjCoWD4wIH9mx9+5NGHvv/9
H2xJ8qcyyQ6+YYfSOw1B3nayfDcAcEwT+hzrBXyOn5pjq7GkhgAAvvzlL7SsWbPmw9Oapy2pqamd
ovt8KgAIIRCNRGBEIzCFCSkEhCVE8cA5B+ccjHMoXIGq6dB0PXY4jQSi0bDZ1dX1wf7W/Zv/98/P
PHvzzbducSX2bJyK73T7nSf5OBf65HVHKgQDAFdIkEw01xFkylCbnVRU+Pnll6+eeuEFF86bPn3a
rLq6uuaKisomVVF9iqroiqqqnHGVMUZHFxUBQgohpTRMwzBMw4wYphHu7ek93N5xbN/uXe+/89e/
PLflt79/rLW3NzSUsgrXWZdOxXdL2Pq9vI83C8UA2HBL2X0u5dccj20j4NyItNDuk8gPpOOAG+Ea
9SMpdvOJ5rPL76ZQFUNxeQCqywioLk8gvvOQq8CIIJxIh9LbI75IclZfxLV/v/PMi4KikBXBVmjN
5Qk4vQDNZQjcm5C4lyQTpYN0KbzzZyrFd0/1RRyv5727n4xi6PS2IiebGXAfTMod4YHbALjjfTIK
xYNMoqAihQEwk5zQa7pOubKVP9mK1oKimDo4c7j7yU4ldovTCHCHAWCOn8X0+ZQyTgNg/xQOcbv9
RgojEHXkAwpa8W2KtYMzRxigupRecYUEjAxA0TOUAUgW8xtJPAGzWJTeSSl0cKdn4AwByACUDuka
AHcIUDQjfSpKsYO79x/krhwAGYDiI5UBkEkMQVErvBvq4AO4PwsyAMVDsiRgSSk6QRAEQRAEQRAE
QRAEQRAEQRAEQRAEQRAEQRAEQRAEQRAEQRAEQRAEQRAEQRAEQRCFw/8HlPVL6mm58WoAAAAASUVO
RK5CYIJpYzA4AAAxZ4lQTkcNChoKAAAADUlIRFIAAAEAAAABAAgGAAAAXHKoZgAAAAZiS0dEAP8A
/wD/oL2nkwAAIABJREFUeJztnXecHMW1739VHWZmc1bWSiuBJIQCCoBARItgsIzBQiIZJ66vE8YB
21x/nv3u/fgasC9gML5wbWP7YbJxIPhiGxGMMaBgIUBIAgmUVgGtpM27k7qr3h/TPdvTO7M7uzvT
k85Xn/PZ0cxuT/VMnVPnnDpVBRAEQRAEQRAEQRAEQRAEQRAEQRAEQRAEQRAEQRAEQRAEQRAEQRAE
QRAEQRAEQRAEQRAEQRAEQRAEQRAEQRAE4Sks1w3IE5J9DvTZFBcyzedKilLs5AwAd/x0PobjMynF
z6aYka6fwnosXI9LyiiUQie3lVtxCHcJGYDiZzgDYIvpkKI3CMXayZml6KolTsV3GwGnJwAyAEVL
MgOQzAiYLjEsMYvRGBRTJ7cVWU0iztFfqa2tDaxefeWZEyZMuHjcuKapnLEpNbU1AU3TFUVRWCDg
55qmQ1WVXN8TkQEMw0Q0GkEwGBKmacpoNGJ2dnQGhZStbW2H9x44cPDpxx9/7JWOjo6QQ+mTGYCo
9bhoPINiMAD2aK9ZYiu95nhe+drXvnbunDlzP1VeXnbixImTyidPngTOOXp6erBvXyv279+P7u5u
BIMhBINB9Pb2Qcqi+I5LHsYYKirKEQgEEAj4UVVVhcmTJ6O5eSoqKioghEBraytaW1tDvb29723e
/MYLjz768M96e3vDltLbhiDq+mkUuiEoZAPgVHzdYQDiiv/5z3/x+hNOOOGq2bNn106fPo2Fw2G8
9dYWbN78BrZu3YZ9+1rR2dmZ6/sgckhNTQ2mTp2CuXNPwKJFJ2H+/HnQdR27du2W7777bse2bdse
/J//uecel/LbEil0Q1CoBkCxlN4We8TXV65c2XLxxStva2xsnDtv3lx+7Fg71q59Hq+++hq2b38H
pmnmuu1EHqOqCubMmYPTTz8NK1aci7q6Wrz99lZx+HDb1qeffvIbzzzzzG6H4ttGwJaC61yFZgC4
peg+h/JrsdH+usnXXPOpW+vq6pZKCf7SSy/j2WefxebNb0IIket2EwUI5xwnnbQQ559/Hs466wxA
Stnb17PlsYce/vodP/nJXssIRFwSLSRDUCgGgDlc/QT57Gc/OfHGG2+6c9KkSQsA8A3rN+CGr96I
7u7uXLeZKCKqq6tx1523YenJSwFIceDAwTduueWWG37zm998kMQI2IYg78OCQjAAzBrxnaO+T9d1
38aN678+c+bxn2SAdritDQcPHMDevfvw7Zu+m+s2E0XIf/3oPzFlyhRMmjQJTeOaIIU0Dh469MhJ
J530w97e3pCl+GFL7Md57X7yNH4nlygAAgDKLCkHUPHrX//6zI6Ojr/NnTvvOiMa1fbu3YMjbW0w
TROVlRVgDCQkGZeKigqYpom2tjbs2b0bkUhEnT59+ifa2tr+9sADD5zp6KcBh+T1XHK+GgBmjfQB
xwdaput6+c4dO7537bXX/srv8zX19nSjo6M9IbHn9/tz2nCiePH5fPHHQgh0dXWip7sbuq43XH31
1b/cs2vXD3RdL7cGKufApeert52PBsCO9wPWB1kGIHDZZZeNP3bs6B9nzJx5lZSCRSJhGIYx+I8Z
IyHJmrgxTQPRSBhCmGzqtGkfP3b06FOrV6+e5By4rJ95aQTyzQDY8b7ThQo89thjKx577LHnysvL
jzMNA4Km8og8Q5gmTMNAeUV5y8MPPfSXBx988GxXP/ZbfTuvjEA+GQBmfUh+5wf33F//etmqVR//
KefMbxhRSGmXZA8lrAQk38j15+GFDN3vpDRhGFEwzgJXXnHF/7z4/POr3IOZ1b/z5gtUc90AC+ZQ
fJ/9eN26dZ9eunTJNwAw04imf7G8+XgzR6ws2S35RKKyJHOXSwIpYRpRKIrGzzrn7O+//vo/mxYt
WvIz61XuUP5QPnyJ+WAAmEPp47J969ZvHj979qekFDCTxPpSuiRP1WKsSDmwYG3u+Bp8dN50LJs+
EQ2VAdRXlsOX4wVLYcPEsZ4+HO0J4rXdB/HUlt3Y+kEnpOSWIcgnJ3NsJJhfd/9zdTzDiEJRVbZg
wUlf2bZ1a8UJc+fe7lB++7dzbgRybQCYlRxJUP516177zPGzZ39KCgHTHKz86V22sImN+LEVqqc2
N+A7FyzFvAm1QG9nTDoOA0cikDmuctQ5xwRVxwTNh3nzJ+Jzp83FO22duOUvG/H33W2WYvCS9AhM
w4CiqJg1e/ZnNm5c37V06Sn3WS/JuFWP1QvkzAjk2gBobuX/85//fMnSpSd/XcrRKn/hhwCx0mUB
jQvccenp+MjcZuDYQeD9fYOHmlxjmoAZBMLBmGFiezG7ugH3f2IFntq6Bzf+8RVEhYSUHJwXjzeQ
LqZpQGEqFi1a8tXnnnuuc8WKFb9LEstFctW+XH4jmjtB8vDDD559/vnnfx9SsmRuf/rkOlk0ehEi
NjA0lGv4479chItbGiB3bYHsaIMUAlLK/BYhYm3d9RZWzmjEH667CPVlGgBh3VvuP+PRy+gwDQOQ
kp1zztnfe+CB+89IkhTM2UCcKwOgOEp7fQB8l166cvzll6+5DZCKMYKEXzJyXTE2WonF+yY0LvDr
q87FCX4B7N8JGAYgZGGJYQCtOzA3IPCbaz4EXZEATEgpcv45j1bGgtWnlSuuuPLOSy9dOd5R3m7n
v3KSzMmFAWAOxfcD8GuaFrj//gd/oXAeiGX7h5vmG04Kj9gIGnP9b7/kNMytUiEP7y2MUX8ob+Dw
XsypVPGjlcsACEgpCnijlbH1S9OIQuGK//77H7xP07RAkjUungevuTAAzrjfB0Dftm3rdyoqKlsM
M5qhzpFrV3H0rv+y5kZcfMJUyAPvA0IkTzcXkggBeeA9rJw7FadMaSjwUGBsSClhmFFUVFRO37bt
7Ztcs18+Szc8xWsDoDgVH4Dvvvt+dtqMlhkfF6aRsYx2rl3F0bn+MblpxWLItv2QppH7ETxTYhqQ
bftx03mL4vdZiKFAJpBCQJgGWlpmXP6zn91zissb9nkdCnhpAJhrLb+vrKwscNWV1/ynhGSGYYxp
oEmMAHI9UoxMYk6PxInjajC3scpK+Mniko42zBtXizmN1VbVXOF9T84+Npa+aq1hYZ+45pM/cIQC
uuNnhszN8HhpANwbevheffWVL/kDgYZki3pKBWfs/5E5U4Hu9uJw/ZOEAug+hpVzpxZBLmDsGIYB
fyDQtHHjxi8k2ejGs1DAKwPAnRl/APolF1/cOHfuidcI08x4MUuuXcWRuZUDw8op08ZB9LTn3mW3
hB2/GPzMy8COX5yZa3Z34JTm8Qn3nOvP3+sQwCYWCpg4ce7cT37sYx8b79YPr3TTq/nHQdt5/fyX
v/xPhXM1Es1GDYRnHtSYcQ6CjRVlQNvBxCdzhPqJ74Av/lD8/2LT8zAeuHlM15SREJoaygb+Hw8D
ShPDNKBrunrPPff83yeeeOJLrrMHotaOQlnFCyvj3LNfB6CvWbNmQkNDw1LTNLPS2XM9UozOAwCq
/T7ISCTn8To7fnGC8gMAX/whsOMXje3a4TBqAvamGqXtAcQ+AgnTNDGuqenU1atXT0yyvX3W9dMr
A5BwY7fddtu/McZ4rNR3rHP+yeb+8yBhlGbyz2n//JoKmMaY4202dRa0r90N323PQPva3WBTZ43s
76ccn/SLZFNGdp1BYhqxe7QYuP/cfxfpiZPM9FvTNMAY47ff/l83us640L3w0LNtALhL+fXzzjun
dsKECacNKD9hk4k4G1V10L74I/DpcwHdDz59LrQv/gioqkv/GkqKfqeomWkj4UDCFAYmTJh05gUr
VtS59SXbOpptA2Af2KHaN3bvvT//CudMMUX2dvXJtas4atcy1TrTEQg/8TSwssrEz6OsEvzEZelf
ZyjGPCNQBN9ThjFNE5wz5b/v/e8vOXXFoTtZI5sXZy5LpgHgkydPPltkKfZPfOtCQLrcy7GPkKyq
LsXz9elfO9XvZWQEt//eed+F8n1lCSkhTBNTpjSfC+DmJOdcZu2MgWx6AINO6r333ntP1XW9yjTN
rE45FyyZWIST6v5l4vVZZR3U01dCPX0lWGXdqK4xailQstlnTdOEpmtVd99112LXAbdZTQZm0wOw
D+mMG4CPfeySa6VE1o/qKpzNJ+yts6ykYAY8AJlCe53X5tNOgO+GO8DKKgAA6qWfR/iur0Ps2Z72
NcbWPha/91S77ZYaQghICVy2atW1199ww0aXB6Bm67ixbBkA5or/1UAgoDY2NC6gHX2HQA7hfo/k
GsNcW199fVz5YeUI9MuvR+hHX0j7GuAK1FMvAJ+1CAAg3tkEY/2zwHC5ncJ1ALKOME00NjYs1jRN
jUajissTyMrOQdkyAIpj9NcAaLfeeutCrnA9Ggln6D5ST60U0oDibGtaWXJVg37Jv0Bd9mFAShjr
/oLIk78A4nsopNbeuAfQPHvQq3zaHMd7D38N9ZTzoSw6O/6KsvgcSADGq88M2Xzn/XmRYMssI5mK
HjlCGNB0n37LD34w78ZvfWuTwwDY+pTxmvlsxRaKq+H8ggvO/7AX7n+MXM8Xj1Lk8MU02kevg3bh
NWDV9WA1DdAuvAbaR68b+J3U+bv470BNUmquaiO6hjJr8aA4Vpm9eNj2xy6eB5/1mOsAMo8QApDA
RR+56MMuHVKztUowGx4Acyh+3ABMmDBhYa43sByexLnqMWfkE2LcNDpQGiGAdtqHkzx3ESKP/7d1
jaG0N40pvnSvUV45eNQrq0zjPYZ+2fmLmaodsHMMI/oucoSQApMmTlpkDc5uPWKZDgOyYQAGNby2
tlYrKyufJKQ38f/Ik0qxTiZEbLMKf1MdmpbOR6ChBixVUcwwRHr70bN7H469vh3CNMEYh6JwV+cb
MBBSsrQ6O6tuSPJcelN8w/2OF9eQlgeQ6sgte3WkEAIK5zhjcQNmNVehqmJ0C+SihkBbexgvbjyM
Q0dC4JyBc3u78vwzBEKYKK+omFxZWan29PQUhQHgX/zi51sUhSvRyNj2+ssOsXpsISRq5h6Hedet
Ru2s6egWUYSFSJkRHw6FcRynqND6I9j5pxew8+E/wYhGwDkH56m8uTHMY45k9M7ENVKmCYZrf+rX
hTAhhIDfp+BLa2bhqotnojJgAEbfGJLgDOA6/v0LC/DGjg788L63sGl7FziXlkHOr52KpRDgqqZ+
7nOfnX777Xdud+tSpo8b98QAnHXWOQuRAZc608S2Ho8p/4zVF2HOtZdif7Qf73UfyZiZDXAVzZed
h8nLl+DV792J4ME2AEhqBKSIxdijwf674eL3zF0jxVThsO+R/HkhTJimwOQmP37xH6djxngTCG6H
7AoNeb30YVg4tQkP3XoGfvG7d3Dbb3ZCSglFQV4dXmLryHnnXTj/9tvvfDdJGJDRRGC2DAB3GALe
PGXKrFgCMHMGIFmFqS3phQASphlz+Wde81HMvOIjeKuvHeEMlyj3iQi29bZjUm05lv/wW3jxy/8B
s7vH4f4iHgJkxAMYag4vXQ8gnWuMyQNw33vM5a+v1vDIj87EuLIjQO+hYa4zCkKHwCPt+NdVsxGO
Stz9yHtgTEBVWVqeQELOP0sFaLEQCJg2rXm2U4ccklEyfUHmaiwHwGrr65oHjrjyQoZjwO2vPmEm
Zq2+GFt7jiFkRGM72WZB9gd70Fmm4qQbPwvTjHke0jUcxnbJGVpS3pH9+pBlvN5dI917sL0w0xT4
8Y2L0FTWDhk8kLXvQRpByO5t+NKaWVg0qxpCxAaCdPuNFyKlQG1t7TTH9EOCPqXR0LTJpgGIz58E
AoEmL2cA0jnj3U76zf30Zdgb6kHQiFpJwOzJnr5u1M+fhboFs61RQ8bbG5sGTDG0pDPMpBvjZ+wa
KWTYulfEPQD7e5ASWL6wDqeeWAP0t2a35lZKwAyBh/bh258+ISHxmk6/8QIpJMrKysY59Im5HmeM
TIcAzkbGrZbKFX++RP/ObL+voQa1M1uwo+uwJwVqJiQO9vdh8odOR/ub7wyOPa06gNEwEL+niM3T
uPZIrpHSSRiu/a4/FCL2faxaMQUieAgQHu0PGTyMBbOmYEK9jg/aY8Y/lhTMPRISmqL4knnThWAA
BnkBiqqqGQuS0mnEENbaafEbFs9DRzQE00Pv5Fg4iOPmzLDaAsQqFwcKgcY+C5Dq9TTi80xeY8jX
7alPGe/PJ82uByI7U2cJM44ANzpxxkn1ePz5D+L9Ii/OL5QS4IruRQiQLQOQIIwxLX9mAAbm/AMN
tQhacb9XBGUE/qoGCCEsxR+ovHOGBakQHUfAaxsTn2tvG1EZbypGdo3UXsLQ7zH494QQqKv0AX2h
zGXT0kAaQUxq8EMIAc4zPsU+JhTOVS9KErNtAGJPcqYIIz88AGcRCvfpMITI6OzEcAhIcF2LZ8Ht
j8k2BsMpQOTvT8N/yWcGPee1ByB7usAqqhNf7u1MaxbAOQMC6959Oofs8bZOhAkDZQEloUIwH1Ym
ythn5NbNrJQwerIrMEMeTbS6SkxjNeoelyjHz/tDogcgho/T+x+5G5AS+pkrAUv5+x/9aXydfVo5
ACM6eD2AER1RDiC6ZT30ZecnvB7dsmEUeQY7FJAeuv/xxiT0h7zxACTAExNELMXjMeNJCCDTHIBG
wqDkuEPS9QAGEoLedjwhZUoPYNhQKRpB3wN3oO+BO0b8vva1jfe3Qp21MOE14723R1QKHPr705BS
Qpt3SqxZW9Yj/PKfRu0BpGP8Mo618CltD2CYyY5M4TBFBRcCDEGmLaxMfc2hvkTXGtR0suMZR8jB
62AZy4yVHGIO336t75c3o+p794FVVMVe6u1G369uQUIyYphrwDAQfvEJhF98YoTtc34H1nPx8CcX
HoCrT4woBHBPg2asYRm81tB44gFk+D3SasRQr8UbJWPuf048gCR+XSZWvg0dvlvu+84t6Lj+YuhL
zwEARDa+CNF5dETXGHX7HPce139YYZHXoZiUYK725D4DkEAxeQDeMZQb53Q/pRyYh/YS6QgBZNwZ
sBuURQ/AcW3RfgShv/52TNcYbfsS3X/73jMcI6bZFmcbSnF7sqI0AGn7ABKx8lSvDYAQSY15OtOA
w2Eea0v+/NHDI9gVOPXzY/cAkHwgkyJ2gKiXWBtw5NhhzSlFaQBGkAKAMCWE6e3II4VMmgLIRDYp
suF5yE9+I2GKTvZ2IbLxhRFce0gLMKb2xTwAuDwAO/zJzSyAV/v/5yNFaQDS9wBkfJGIlzinwBzP
pjcLMAzmsTZ0fu8zqLjuO1Bb5sDYtR29v7g5pWeQDBFJfmCriEQyfC6A47lMhBcjJb4GiDyAomI4
D8D+Ka0R1/McQAoPIBQ1wDgHxrhzcvTdN9HxzTWj/ntj55bUz4/FACgKglEjfzwAa28Nd1tKCY8M
wHAlpqO9ZrJpGJl2DCBhzQV7PPJIOXgakHGOzv4IahUdMtrvaXvchDe9jNCLT8J/ziXx50IvPonw
ppfHdF3m09HZF44ZubjW2RoocjQNyEcwDejsx6n6X8Yal+HrJcc7DyDTxRJDrPZkQ7hxzPEPOSsE
EmBg4IzHv2YhBY72h1Cn+yCDfZ62JxldP/wagmt/D3Xa8TD27EDk9X+M+ZpM9+NoMBy/d1i6LyAt
/c9BPYaUCX1iqL4z3CrjjOHhx1CUIYCiKjBTudHOUC9eDux19lnGQ834jrWcYdPhTsxqrIfsPOZt
e1IQ3vTymEd9J6ymHhsPdYJx13Qbg70fWsbeKy3sEtI0UgCqmpVduXNOURoAn+5DMBhM+prT0gsR
m3ry0gNgAExTWCMNjysCB/BsaxeuOX4WsGeH93Pi2YYx8JoGPPfPd8AZj++FIK0RWJh2EtDD+5ax
GaB0PACf7vOuXR5SsAYg+a4tsdf8fh2hUAoD4Aj1ot09CDDFU9dTV1REevvibYgtQwWEYNjVF8H2
ziCOqx8Ps+2gZ23yAmXcRGxr78fu/ig4Vxz3HUuIdveFUcFUQCSfgcgGjGk40hVMKwXg8+nW3yTv
e4VKwRqAoaiuqkJnV3fS1xjnsSSU4AgebEOjqnnqAVT6NPQdPhpvB1diy1FhmpAAfvLmAfx0eQvk
0cOA6dHuONlGUcEnTsNPX9kFxhVwRYGiKLHwCwCTHPvb+jGnugIydDSNC2YItQI79ncAjA/0ixTK
XFNTnfT5QiePlumOjKH2bmtorB/k1tn/OONxCe7cCz1iIKCoWd8P0JZGfxk63n4XDLE2KFyJC2cc
b3eH8fyBTmgzTojd6Fj2vssHAaDNOAFr93dgS1c44X7te2bgeOmNdsDfmNamopkQKGXoDuvYuCOU
0CdS9ZuGhvq82C8w0xSsARiKhsb6lMsoGGdxgQQ+eHkDZlTWQpoy61Kl6KgVHO2vbEpoB1d4XBjn
uPmtQ9hh+qA2HxdfgFOQAkBtPg7vmTpuffsDy+Nx3uvAZ/DI3zvRY9aBKRWxXECWhVW24PEXP4AA
S+wTKfpNo2UAig0PDUCqudPRi33ME3dN5U6dPGlID8A5Ah174TWUdfVjakV1Vkd+lTGcWNeEfU+u
BcJGwghot0lVVKiKCskUfGvDXrynVEM/bj7AFE+UIqPCFOjHzcdOpQo3btgHgdj9JbtvhSvoDzHc
/cdWoPZESKZmdfRn5VOwp92PX63tSOKNJP83deqkhLJhzhHvf9no217hmQHIvGc5YJ4ZG7AAjHNM
mDgePr8vpTV3jkIwJXb96reYAgXHVdeBOcqDMyVVmo6TmybiyEvr0L3p7YT35wof1CaucHQL4Auv
7cZzXSb0haeCN00sDG8AAB83CdrCU7G2y8QXX9uDbjH4/pLd8x9e68WDLxwDb1gCplYMTA1mSgDw
qpk4Yk7BDffuRdjAoDYlE7/fh/ETxg/kCFiszw2cL8iyETl5QkEnAWPn7MWm0tyPW1qa8c47O5P+
HWMMijIwr2t29mDHXfdj0pqLcFpLM1p7OnE02I+gEYUxigQhs7L91T4/xpdXoB4K9v/hWfS+vhWq
qkKxkmCKnQC0UFU1HlMKIWCaDD/YegR/3NeFz8+ZjHmTWyDa22B2HIUMBSEj4dwnChUVTPeB+QNQ
ahvB6xrxTncY967fh7e6I+CKClVRwDmP33PCn1v/t+/7J093Yl9bBNdfshCVrB2y/wPIaDdgRkY3
MjIVTA2A+euB8inYsDOE//PALnT1y4TvYqjdgGfMnD6wj6TVz5x9rZApeAPgVKTYlxL7YuadOAfv
vvNeyr9VFSWxJiAUwYFf/wG+aZNQs2QeJjdPgl5fAUUf+am0UghE+0MIHmtH96ZN2PHaG4BhxFxg
WxkslzNVuwQT8Z/v9pm4YUMrppcpWDG+EgsbZqA+oKHGr8Gn5LZAJWya6AxHcbQ/ijeP9eK5d/Zg
d78Jxhg0VUtQmMGnI1uFUNyux4n9e2pDCM+9uQtrlldg+dzpmNwUQFWZBj6KEDwcNXGsO4ot7/bg
iXX7sen9KDjnUB1GOFm7nMw7cY5lABIVfzjDUQgUvAFwfhExiX05M2fOQKDMj2Aw1eGSDIo64PYx
wcAEQ7T1ENr2HcThDJ1LHx85VGVQW1O3S4m1h7N4DoEJhr1hifv2dEHu7gQysDtPpohXM1r3qqhK
guIPfb+Iu99MsPjPYFTg1y/04lfP92T0e3C2LR3lLysrQ0vL9IS+5Rx4yADkEOcXoSSMNApUVcGS
xQvxj3+sH+IKDKoSSwzaiiYdqwMzagAcBiqd02hjHgKDYBySy3jbnJJPuKfFBkbKkd2v+7vIxL3G
qy1d4WIsgTe0W7Fk8UKoqpJguJ3eAxmAHMIYi8dxqqqCR6MJYcDSpYuwfsNmRKND7TfPwJXY9CCX
HEJIcKvDZdIA2MowkvXmjClQOCClAJc8vmNQ/hsAxF3mkV0jdr9MmOBSybgBGDBI6bVN0zQsWbIg
wf1PGHRcOZxCpIB3BY6hqkpcbENgGAYURUEg4MfSJQvx2msbh71ObCYBUPhAh8uUARjrJhN22wbO
EMhfA5CJDTUUbuc1Mm8ARtK+U05ehEAgEA8VBgabAcnOlJ13321BewCw3DpVVWOiKIg6LLRpmjj9
9FOwffuOlKXBg2EJS9Xzi3xuWzZgCbuHe0lVVSWWLVsyKN5XrUFGVdWCd/9RDAaAMQZN06wvZcAD
sN01TVOxYsVZ+P0fns51U4kC4sILzoWmaa68kgpNU62fWsG7//DMAMjs7vrMuQJN06GqESg8Nt1m
WD+FKXDczBactHA+3ngj+VZXBOFk8eIFmNEyDZzxePVivIpRUaFpOjhXstafJbyLAgreA4BVTKJp
GnRdRzQahWmaUFXVOvNdgRACHzr3DBw6dBiH247kurlEHjNhfBPOOXs5YPUrxeHya5oKXdehadqg
gqZCpfCDGAtVHfhy4jkBVYVixWqqqmLVx1eipqoy5XErJKUtNdVVuOzSlQPFWo5+ZPcvXdehqkUx
bgLF4gHAsta6rsPn88E0TZimOTCfLASi0SgqKsqxavXH8Ogjv0dff/INQ4jSpLwsgMtXfRQVFWVW
7kiDpg7E+7quxQ1AsYz+KIZpQCcxF02DYWgwjChMU4EQCoSIrS6LRgXqa6tx9dUfx+O/exqdnV1Z
bQ9RGFRXVWLVqo+irrYGjCGeTLan+nRdtQyABk1TPQjQi3A1oBcwxuDz+eKewEBIoEBRtfhim5rq
alx5xaUY19SUB44nSS5l/PhxuOrKVZbyW4VlaqzP2HklW3w+X1Fk/p0UTQhgo6oq/H6/tZrOjJeU
xogVlRiGgYryclx91WV46e+v4fXNNDtQisyffwI+dM7yeEWfoihQNQ26I9mn6xp8Ph/8fn9Rxf42
xXdHAHRdT6gnd8MYi1cLnnvOcjQ3T8HzL7yM7u6enLSX8Jbq6ip86JzlaGlpBjCwPFzTdeiOUd/n
0xEIBOD3+6Hreq6bnRWK0gAwxuJGwC4lTWYMDMOAlBIzWprRPHUS1q9/HZs2bxlm7QBRqOi6hkVz
Q/S4AAARCElEQVSL5uOUpYvi+/zbbn9s5Nfis0i6rsHv98dDyWJz/W08MQB2YYOX5eucK/D5/BBC
xsWO+2LnQcQeG4Zh1QuoOO20k7Fo0Xxs3rwFb27ZOsRSYqKQKAsEMH/BXJy0YB78/tj+/lI6y8hj
Gf9YMZlqjf7+uGSz6Ccp0rs0YFF6ADaxBUGB+P/t5aBwLQ01DAOmaUJKCb/fj2XLluKUUxZj955W
vPPODuzdtx/hsHf71RNjx+/3YeqUyZgz+zg0T5sCxVG3H4/3VRWKEhvtB+b5YyN/IBCILwQqZora
AMBlBJIZgGiUgXMFhhGNhwRSSnDOMaOlGTNamiGlRFvbURw8+AHaOzrR3tGJ3t4+hMNhRCJRz88W
JGJwzuNJusrKctTW1KC2rgaTJo5HU2PDILfdXrFoj/qKYs33W26/3++Lu/2loPwo7NOB00dROAIB
v7UWPPb/UCgEzhkUhSMajYLz2Pyv7Q04cwaMAePGNWDcuIactJ8YLfb3xxIW9NiFPs4qP59Ph9/v
jxuA2E5BuVxyXWynA+cY2xOwO0KsU4QTVnvZqwjtKUSnIci39ffE0Dh3JnIu53XW9tvJPp/Pl1A/
UgzLfNOlZAwAMFAoZHcETdMsNz6CaHRgKfGA8ksIYSbs75+pzUKIzJK4649zL0LF8vQUR9yvQNNi
Jb5O5S+WJb4joaQMABxThM5tnVRVRTQaRTQahWGo8ZmBxDUFtheQv/vylSqJR3QNbL82aDMPVYWi
cEeRj16U9f0joeQMgI2iKPD7/fEkUDQaRSQSgWEY1pJiETcE7k0q3ZuGkiHIDYlbfQ0kdt1egK34
A3P8AwagGPb1GwueGQCvTzxJDwZFUeH3xzYU0TTd8gKMBDHJAOQlwxkA1bWe317ZZz+2/y7fvj46
GchjnLsL67qeqPxWGGDXCbi9AZAByBnu8wicJ/a4QzznPn6lPOK7KarlwGPFniJUlFhBiDMP4JwR
IAOQHyQzAO7Mvx3/Jyp9vn9ftCtwznGOIrCU3Hb9yQDkB8kMAFwFX8TQkAFIE+eBoqWaMSaKj9Kp
eCAIYhBkAAiihCEDQBAlDBkAgihhPCwEotJZgkgHL/WEPACCKGHIABBECUMGgCBKGDIABFHCkAEg
iBLGm1kAa5tjmgUgiOGR8G49EHkABFHCkAEgiBKGDABBlDDenQuQn3uCEUT+Ib3bPMe7swELYB8W
gsgXvNIVCgEIooQhA0AQJQxtCkoQeUcxbgpK+k8Q6VGM5wKQ/hNEenipJ5QDIIgSxuNtwckHIIh8
wlsDQPpPEHkF5QAIIs+gHABBEJ5AdQAEkXcUWx2AJP0niLTxUFcoBCCIEsbTWQByAAgiv/BuPwCK
AQgiTbzTFQoBCKKEocVABJFveKgn5AEQRAnj2ZZgMSEXgCCGw0tnmTwAgihhaDEQQZQw5AEQRAnj
4WpASTkAgkgDL/WEPACCKGGoDoAg8g2qAyAIwgtoPwCCyDuKbT8AC1J/gsgvaEMQgsg3aEMQgiC8
wMP9AEAuAEGkDe0HQBBElqFzAQgiz/BST2gxEEGUMFQHQBB5B60FIAjCAzzeEYggiOHwUldoMRBB
5Bse6gnlAAgi76AcAEEQHkAGgCBKGE9zAJIiAIIYnuLMAYByAASRZ1AIQBAlDBkAgihh6Hhwgsg7
vNMVz3YEkqAkIEGkg4R3YyWFAARRwpABIIgSxpvFQFIKBnDKARDE8DAGCCmEF+/liQEQQpiMcU76
TxDDw8AhhTS8eK9MGwCZTIQ0o4wxjfSfIIaHcQbDMIxU+pTJ9/IkB2BETYNxSjcQRDowxiGljHjx
Xp54AKZpBHVdq6IcAEEMD+cckUgk5IUH4EkOoL+v70gg0DiO9J8ghkdRVPT2trc5npIpHo+ZbHsA
AIBjx9r3jhs/8UTSf4IYHlXVcKz92F7X01kpD8x0YJ7UZdm9d88Ozjk4VzL8dgRRXHBFAeccu3bt
frcQk4B2A4UlEoB84YXnt0hIqJo6xD2RkJCoqgoJibV/efZtxwvCpVMZg2XyYpZBKQdQ4fjpr6io
CBw+fGhtKNiv9PZ0ZfgtCaJ4qKishj9QZowbN+H83t7eIIAQgF5L+izJWJFQNnIACaM/ANnb22v2
dHcfKC+vmApJBoAgUuHT/eju6t7f29trOvRJuh5njGwagASXpbX1wBvzF8yfCsYgaVkgQQyCMQbN
50Prtm2vW09lPQTIRnWOs7Gm/fh/n3l6LWMMmqblPM4iIclH0XUdjDE8+cSTa5PpUCZdf5tM5wAA
QHPlAcoB+P1+v+/okba/RCIhvburIwtvSxCFTVV1HTRdD9fW1l9oGEbEiv/tuN/OA2R0jUA2CoFs
q2U6rVcoFBIfHDz45uSpU5d2d5IBIAg3ZWXl2Ltn92bDMKTLAzAcupRRshUCmEmMgPzt4797mHMF
Pn8gC29LEIWLzx8A5woeeezRh6yYQLj0x04KZpRshAAA4HNNBZYB8ANQOtqPPcUYqjraj2TprQmi
8Kirb4Rpiq66+sZLLGUPAeh3TP/1Aghn+n2ztUTP6bYYlgUzAOD9Xe/9PVBWTlWBBGHBuQJ/oBzv
73r/JespM4kOmdl472xpobTyC7Yo9uM33njr7WuvvWYNZ5yHQ6EsvT1BFA6V1TVQFNW84oqrvr1/
//4QgCiAiDXiOyXjZMsDkNZNRC3rZXsB5oYNG3r27Nn9akVlFTjtEUCUOJxzlFdUYdf77728bt26
btfobzj0KOPxP7LoAdhoyTyBd7dtf+OKq65cDYCFw+QFEKVLZVUNVE0Xn/r0Z7+xa9euoEPhnSN/
KFsGIJtDsHBYMaeYz//tbx2trfv+WVlVQ7kAomThioKKymrs3bNn/dq1a9tdI79z9M/aBqHZ1j5m
vQe3PADNek598/XNG6+++qqPa5quhPr7s9wMgsg/amsbAMajq1ev+kpr6/6wa/QPOTyArCQA4cGe
gIYjDxCxxARgvvzqq53r1732SHl5JXSfP8vNIIj8wufzo6y8EuvXvfLQK6+s63LF/hFXDi1rZKsO
wInuqAWwS4N1AD5VVdmhA62Pl5WXNxw+tN+DphBE7mGMoWn8ZPT19h6ZOHnKaqvyL2wpvl36a9cA
ZHVzUC8CcGl5GopDOABFCMGqqyrfPX35GRdyzlkoFPSgOQSRW6pr66H7fPL2O27/1t/+9lKbNfLb
HnLQFQJkJfln44UHAKsysNzhBQSsykAdAHvttX98ZfGipZcdPfIBgsE+j5pEEN7jD5ShsXE8Nmxc
/9vly8+6x1Jwe+FP0DH692Vr7t+JVwaAW8ofcBiCMssAaKqqsr273/9VfUPj9A8O7YdpeHIoCkF4
iqKoGD9xMtra2t6f2jzts9bTdtFPv0Pxg9bjrB8P5lUljnC4OE4xAJiGYciPX77qhmg0HKxvGAfG
kPO12SQkmRTGgIamcQiFQsFVl6/+qqUXpitB7hRPzgb0chJeuKYF7bwAA6Ds338wUlVVtX3ZactW
+PwB3t/X62HTCCJ7MMbQ0DgeiqqZd935428+8OBD+yzLYGf6Qy7x5FQgeGwAYN20U/GZ0xg8//wL
h1pamlsXLFx0lq77WH8/5QOIwqe2vgm+QJn83W8fv+X6G776qvW04Yj97YSfvQmoJ6M/cmQA4FJ8
7vQMnnrqT3uWLl7SM2fOnFMURUUoSEVCROFSW9eA8vIKPPvXv9yz5oorn7aedrr9YUcCMJTteX83
XiUB3e/ptxKCzlkB3RIFAF588bnrlp162jXB/j4cO9rmsB0EUQgw1Dc0IVBWjlf/8Y8Hzj3v/F9a
Lzin/PodEsxmzX8qclWILx0jvzMUiP+8//7fvL5k6eLu2bPnnOwPBFiwv4+MAFEQMMbROG4CfIEy
+cLzz/38gg9f9BvrJeGK+4Oukl/PXH+bXBoA4QoBmCscYI8++tj26c3TWhcsXLi8rLycB4P9ENLz
z4gg0kZVVTSOmwhFUcVvH3/0ltWrr3zSesmd9Au73P+s1fsPRS6X4iXb45w5whIFAHvq6ad3V1aW
v71kyZKzamrr1Wg4DCMazUFzCWJoAmXlaBo/CdFoNPiTu+785ldu+Lqd8JMOtz/kUHrbA8hZh85F
DsD9/rqVAwg4cgN2laBm1yosWrSo8skn/vDjpnHjZ3Z3daCz/RiFBERewBhDTW09KqtrcfjQod1X
XnHlV19Zt84+Asut/EGXAYjksiPn2gDYbfC5jIAtmiVxT+VvL6z915NPPe0KYZqs/VgbwrR+gMgh
Pn8AdfVNUBRFbn799T+etvyMnzheNpNM9zmVP+u1/sORL7tx2PEPc00V2gbKzhXg/93/wCYO8c8F
C+YvbmyaUKFqOiLhIB03RngK5wpq6hpQ19CE3p7utjtuv+Omaz/16acdv2I6lvWGXIt8PFnokw75
4AHY2NODPlco4LPCAXtbMYZYsoU988zTn1y27PSrVVXVurs60NPdCSEoSUhkD845KqtqUFVdCyMa
NdavW/fohRdd/EtrSa+Ncw+McAoDkHPlR54ZADhyAm4D4DQCurPdp596avV9v/zFv02dNu1khSu8
u7sT3V0dEGZOkqpEkaIoCiqra1FVVQPTNMXePXvWfebTn7l13caN3Y5fc2b6ndl+pwHIi5HfJt8M
AKw2aZYB8DkSgs7EoOYOX84996y6u3585/UtM2aeoaiq2t/Xi76ebgSD/fn0eRMFBUMgUIbyyiqU
lVfANKLmnt27N377Wzfd/qc//9l9so05hPLbZb5Z2913tOSjAYDDCOguL8DvCgc094rGk09eVHn3
3T/93MyWmWdVVFZWmcJEX28Pgn29CIdDlCsghoQxBp8vgEB5OcorqqBwjt7enq6dO3e+9KUvf+nn
mza94V6lJl3bdznd/ojDAHi2wGck5KsBsFGSeAE+hyegunMDTr773e/Ou+rKNddMnDjxJH+gTJdS
IhwKIhTsRzgUQjQahkmhQkmjKCo0TYfP74c/UAafPwDGGMKhYPjAgf2bH37k0Ye+//0fbEnypzLJ
Dr5hh9I7DUHedrJ8NwBwTBP6HOsFfI6fmmOrsaSGAAC+/OUvtKxZs+bD05qnLampqZ2i+3wqAAgh
EI1EYEQjMIUJKQSEJUTxwDkH5xyMcyhcgarp0HQ9djiNBKLRsNnV1fXB/tb9m//3z888e/PNt25x
JfZsnIrvdPudJ/k4F/rkdUcqBAMAV0iQTDTXEWTKUJudVFT4+eWXr5564QUXzps+fdqsurq65oqK
yiZVUX2KquiKqqqccZUxRkcXFQFCCiGlNEzDMEzDjBimEe7t6T3c3nFs3+5d77/z1788t+W3v3+s
tbc3NJSyCtdZl07Fd0vY+r28jzcLxQDYcEvZfS7l1xyPbSPg3Ii00O6TyA+k44Ab4Rr1Iyl284nm
s8vvplAVQ3F5AKrLCKguTyC+85CrwIggnEiH0tsjvkhyVl/EtX+/88yLgqKQFcFWaM3lCTi9AM1l
CNybkLiXJBOlg3QpvPNnKsV3T/VFHK/nvbufjGLo9LYiJ5sZcB9Myh3hgdsAuON9MgrFg0yioCKF
ATCTnNBruk65spU/2YrWgqKYOjhzuPvJTiV2i9MIcIcBYI6fxfT5lDJOA2D/FA5xu/1GCiMQdeQD
ClrxbYq1gzNHGKC6lF5xhQSMDEDRM5QBSBbzG0k8AbNYlN5JKXRwp2fgDAHIAJQO6RoAdwhQNCN9
Kkqxg7v3H+SuHAAZgOIjlQGQSQxBUSu8G+rgA7g/CzIAxUOyJGBJKTpBEARBEARBEARBEARBEARB
EARBEARBEARBEARBEARBEARBEARBEARBEARBEARBEIXD/weU9UvqabnxagAAAABJRU5ErkJggmlj
MTQAAG2KiVBORw0KGgoAAAANSUhEUgAAAgAAAAIACAYAAAD0eNT6AAAABmJLR0QA/wD/AP+gvaeT
AAAgAElEQVR4nOzdeXwb9Z0//tdnZiTLt+M4vmLHzn0HQoAkEELIwQ2l5Wi3XUqhd5dt9/j2u+2v
x24P2m+v7X53t9/2u223++1JYSk3lKtQoLRACYVyBXInzp3YceLYljTz+f0xGmk0GsmSLVmjmdcz
j08ky7I0mtF8Pu/P+/OZGYCIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI
iIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI
iIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI
iIiIiIiIiIiIiIiIiIiIiMpMlHsByBPEGPf5PSGqPNJxm+s+BRAr9mCxN+j24nzM7flEVFmyBQDS
8Tu3xygAWLH7l73xVlwafQYARP42ngDAXgwGBf7Git0/rG2puDT6DACIgqdYAYD9vuHymlShWLFX
NmcDr2Rp+BkAEAVPsQIAZyDg9jhVIFbslUc4GnvFpaEvNAsABgBEvjORACBb7995aziCAgYDFYQV
e2XI1ug7G/9cAUCuIAAMAIh8Z7wBgJHlZ2fD7xYEMBioIKzYvc1qtNUCG/9cPX/nz7joostm19fX
buju6prVMm1a18jI6Iza2ppQJFIdjkTCIU0Lq1VVYWEYhqiqqoKiCEju2kSeIYSAYRgYHR2Fqihy
NBqVsVhMHxkZjY6ODseGTp6KhcJVu48dPby3b1/f1oGBwccefvjBHYk/z6fxH6vn73xMTzyuMxDw
LgYA3mM1zG6NvpojE+B8PKPRX7VqTfvs2TPfPW/e3AVCiMUtLdPqGhoawu3tbWhvb0d1dXW5PzsR
ldjw8DD27z+AQ4cOor9/MHrs2OGTUopXtmzZ8sZbb2372fPPP3OowPS/dGn0swUEDAY8hAGAdwhH
Q29v8HNlALJmAq6++rrTZ8/sfU9tff2q1tbWxu7uLm3OnDkIhUJ5L1Q0GsXx44OIxaI4eXIIgISu
GxgaGirpyiCi/NXW1kJVzV2/rq4WoVAYjY0NCIfDeb9GLBbD1q1bsWfP3vihQwePD504+Ycd23f8
5PZf3f7yGOn/bI2+vfE3HM9hIOABDADKz9nAq45b5+NZG/9FixY1rl59zs3Tp3dv6O3tnTZnzmxt
+vTOrG9sGDp2796Lvr4+7N9/APv378eBAwdw6NBhDAwcx+DgIEZGRiZ1ZRBR8UQiETQ2NqKxsQGt
rdPQ0dGB9vZ2dHS0o6trOrq7u6Aoata/7+vrw6uvvm709e3pP3zw8GNP/e7Jf37ttdeO5zEHwNng
O4MAnYFA+TEAKB/7+L6z0XcLCJw/CwDK8uVntW5cv+6Tre0d5/f29tQvXbrEtYcfj8exZcsWvPrq
a9i2bQe2b9+OHTt2IhaLleXDE1H5hcNh9Pb2YPbsWZg9exYWLVqI+fPnQ9O0jOfGYjH8+c+vYOfO
nScOHTjw+GOPP/bNzZs3H7Gl992GAZyZAT1LMMBAoAwYAEw+58Q+NUsQkHUooKenp+btV739M9O7
ujfOnj2rYenSJRlRfDQaxUsvvYzNm1/En//8CrZseRPRaLRsH5qIKkNVVRXmz5+HpUuXYMWK5Vi2
bFlGp8IwdLz88ivYtm3b4N7dux/5xS/v+PLhw30jeaT+7UGA7hIUMBCYRAwAJpezwXc2/M7GP633
f93V151+1qqzP9XW1rb07LPPFs6d8uDBg3jmmT/g2Wefw4sv/onpeyKasEgkghUrlmPlyrOxevUq
tLa2pv0+Go3iD394Tr7xxuv7du3a9Y+33vrzZ8YIBJwNv7NwsuAkYQAwOfJp+F0b/3A4HLrppg98
dt68eVeceeaK6unTp6e98OHDh/HEE7/F44//Fq+99jokj88johIRQmDx4kW44IJ1WLduLVpaWtJ+
39fXhxde2Dy8ZcuWe//zP3/w5Wg0Ghuj8c8VCBhZF4SKggFAaYksDX+u3r8KQO3t7a36xc9+cr0a
qvpATU1tg/0QvdHRUfz2t0/h/vsfwJ///AoMg/sJEU0uRVGwbNlSXH75pVi79ry0Iw6Gh4dxYnDw
ZH1D3Y/f/e73/PDll18ezjH+P1Zhr6ZEGACUjgJAyyMASGv4FyxYUHPnHXd8sL6x4YYpTVMiEsDh
w0dgGAZ27tyJe+65Hw8//AhOnjxZ7s9HRAQAqKurw0UXbcIVV1yO3t4eKIqCadNaIAD0DwwMDx4/
/v+ufNvbvr9161a3QMB5P+4IAOLMBpQGA4Dis3r9+Tb+KgB1+vTp4dtuu/W9s2bN/mBjY1M9gGQ6
/4UXNuM73/kefv/7PzDFT0SetnTpEnz84zfjvDXnAEJACLOZOXHixKmjR4782CUQyLfEmQ0oLgYA
xaXmaPyzBQTKvffe+5erV6/+WG1tbYP1QtIwcOToUezdswe3/vJ23HnnPeX9ZEREebrmmnfgumvf
ga6uLkxtaUkGAQAwNDQ0+PTTT//7VVdd9fMcwwDOLID1GLMBRaSUewF8QiQa+FCi2O+HAIQdP4cA
hL70pS8tPnLk8J2bNm36VH19fYO1kwweP47XX38d27dtw/DwMLpynMyHiMhrpne249SpU9i2bRte
e/VV9B87BiQmEdbX1zdccvHF/9+xY8ce+NrXvna2W93oUmdqtsc1dl6LI/NsD1QoxdbD13L0+JM/
b9iwofE/f/jDr7d3tJ+rKIqQUkJK4OSJEzhw4ABOnjyJeDyefIPGpqa0CJqIyMsaGxuT90dGRrB7
924cO3YM7R0dqK+vh1AE6uvrZvzN33ziR+9853VP3nDD+z7929/+9niWi5llu9AZjxSYIGYAJkbN
EqVmLY889NCVD9x//yNdXV1rVFUVgEA8FseB/fvQ19eH0dFRiMS4mVWqI5Fyf04iorxVV1dn1GOj
o6Po27sX+/f1Jc5AKqCqquju6j7/4YcfeuyJJ5642pEBCLtkBJx1LDuxE8AAYHycKX/XFL/9i3zD
e97T2X/s6M82bNr01VAoVAsA0pAYPH4c+/fvw6lTp7K+WW1tzWR+NiKiCcl1ZdHh4WEc2L8fg4PH
IQ1zTl9IC1WvXbv2i/3Hjv7k3ddd1+7SyGuOujZse5xDAuPEAKBwist4f66ev/bAffdd8oP/+tF9
jU1TllkvEo/HMTDQj1Onxr6qHi/TS0SVpLp67KzlqaEhDAz0p12PpLFpyuk//vnPH3z00UevdGn0
Q45G3/k427MCcYUVxq3xz2jwrfuLFy+u6+vb++2LL7nkG6qqJfYIiWh0FKdODeV9Ah+3C3MQEXlV
vnWWYRgYHj6FaHQ0eYSfoihV69df8JVDBw9+f8WKFQ056ltn54tBQIG4svLnHO/P9UUMfeMb31j8
wgvPP9zR0bkRiQl80jAQj8Wg6/o43l6wsLCwVEgpjK7riMdikMlOkUDLtGmrnnn66Qe+/OUvL3AZ
VnULBqz72a9vTGnYtcyPfYZ/yDHrX3P+/Lvf/e7aVStXflrYLtFn6PEJnbKXBwEQkd/pehxCKlBV
s2kKVVU1f+pT//DLtWvX3rJ27do7AMRsEYbiiDisDq31WNz1TSiJGYDchKOhz5aGCgEITZs2rWrX
rl23rF616rNW4y+lhB6P8Xz9RER5kIYBPR5LnvVUUVR1zZpzP7+/r+/bHR0dNWMMCTjnCbDrlAMD
gOyErWef6wsWAhC64IILmrZt23pbd3f35faUv/2LTEREY7M6TvYhgbaOjvVbtrzx87Vr1zaOMQ/A
fl9lEJAdAwB3zsY/ZwbgxhtvnH7//ff9qq6ufo71AoYeh67HbJe2nmghfynW98IvhfylON8LXY/B
0FNHCdTV1c976KFf33vzzTd35zgayy0oYBDggnMAMjnT/s5inwMQ+rd/+7clH/7wh36gaaHEsXqy
RL1+fn8rj8xy3+1nSiey3KegMQwDUkahaiEAAlVVkeZvf/uf71i0aMFHP/axmzcnnuacfej2peHF
hBwYAKRza/ydKf9kue22W9e+4+1X/4uiquZkP2lGrKVI+XMSYGVIbftst8jyc9A5v+DCdiuTP/OU
2MFkDQmoaggQAqqqVX/oQx/+YUdr+9+//ZprHndp/LN9URgE2HAIICXfxj8EIHTfPfdc+I53XP2/
rcZfSgPxeJTj/QFlXs/BSJyaPJ9S7pS710p+601Kg/tYQEkpE3WsOS9AUVT1yrdf9a377733ojHq
a+djjCITmAEwCcdFe3J+mR566KErNm7c8AUhFAWJFJUej439LglSZikcIa04ZmPk3FLpW21JxxSc
P2c6FnVMxYzmBrQ11KI2EkYkrEEVwY7BdWlgJBrHyZEoDg0OYdexQby27yh+u7UPrx7ot61HkZYN
kNL8mRkBb8oZ7mWr//Ks6OKxGFQtBEVRIISiXnTJJV977LFHajds2HRnAYums2plAGBxTvhzTiSx
jv/XHnnkkavWr1//jyJR8xiGDj3Ow02DJrPhT2/0z+xqwbvPmo91C3rQXJvjVM4B782qEKgNh1Ab
DqGtoRZLu1px+bI5+J8Ajp0cxm/e2IVf/HELXth7xCUYYCAQVHo8BmgaFEWFoihi3br1n3/00Yf1
jRsvvCfxlHy+EIGvuBkAuM/wd57kJwRAu/vuuzeuX7/+8+Vp/FnBeYV7429uobcvm4mPnLcMc9tb
Us+Px4ChQWBkCIiOALFRQI8BhhH4AABCAIoCqCEgVAWEI0B1HVBTjym11bh6xQJcvWIB3jxwBN97
8iXc9eedibWdvt6kZBAQNHo8DqiAoqoQQoh169Z/4d577x294oorHko8JZ+dK9BBQNADAOcZ/TLO
6mc1/j/7yU/Oufyyy74mhEik/Se358+6rfzMcX73nv85va344hXnYHZrs/lkPQacOAYcP2I2/ORO
SkA3AD0ORIeBIQD9id9FaoHGFqC+GfPap+Kfr1uPj607hs/d8wz+sOuQ44WMZBDAQCA4dD0OCCQz
AZdccslXb7311uF3vetdT7o83W2czhoOCKQgnzNZcen1u95+5zv/uvyGG278njXhb6KNv2EY0HU9
sxgGDEeRUsIwDNx334PF/OxUoFTjnz6Bryak4ZtXnYNPX7wKzXU1QCwGHOkD9m8HTgwABcwNIYd4
DDh5HBg4BOg6EK5Bc0Mdrj59LnqbavHktj7EM86wyaMFvODyyy+BoiiuRVXVrGU8pGEkAj8FQgix
cOGCTc3NTc/++tcPH86SOnVmBgI71SqoM5AUl56/a+P/3ve+t/ODH/zwd1KNv8Ex/4BJn+GfavwX
tzfhwY9diSuXz4MQEji6D9jxEtB/ADB010wByziKoQPH9pvr9uh+CAFctWI+HvjolVjY1uR4Po8U
CCI9nrrWiqKo2l997K+/99GPfrQrnw4eAnwVwSB+aDFG6j/5u3PPPbfh/37vez/WtFANkDq1LwVH
qvFPNTCAxJqZ7fjFTZdhxtQmYHQYcsdrkIf2QupGzlnOLBMougF5aA/kzteA0RH0tkzB7R+4HOtm
d6RtG0AyCAgg+6mDVU2r/tY3v/njCy44r8mlbrff2u8HLm0UxADArfHPKC0tLaEH7r//R1WRSAtg
HYNazsa/3Jf3DF4xGx7nkCFwxaIZ+OH1m1BfFYY8cQxyx6vmOH/ZW8iAlOGTkDtegTxxDLXhEL73
7o24bGG3bTsl7kkJc/OV/7sUvFIecdtZWCPV1c1333XvfzQ2NmY9mZsjCxC4IfGgBQDOHn+2YEDd
/Mc/frG+oWE2YE5UYs8/WDJ7/mY5b2Ybvn71+QirGuTxw0Df1kS6nyaVoQN9WyEHDqFK0/DP167D
BWmZAIOZgIDS4zEkIj/U1TfMe+lPf/qi/WiuMdqBQAUBQToKQLFtbGfDn5YSevLJJ67p6u6+xPrD
uAeu6Mc5TZMnc6a/2Zgsam3Ed/9iI6o0FbL/IOSBneVe1GCTEti/AwAQapqG//3O9XjnD+7H64cG
rCek3XJiYDCY2do4tFAIANA9Y8aljz32yOYNGzbdkajj85l8EojrtwclAyCyXN0vIxj43Oc+N2/1
6nP/wWpx9Xi87I0/Ta703r95Wx1S8e/XXoCacAg4fgzywK6yz41jMYvcvxMY7EddOITvXrcONSEt
bdsxCxA8UqYmawshcP756z59yy23LMij968GaT5AUAIAt0kfGcHAkiVLaj77mU9/T7Ud7mcY8fLU
ahmFJoP7sf7A/7psFXqnJSb87d8OuAwPsJSpSANy3zYgOoIZLU340qVnWVszWVLblSZH+b8XhhGH
kRieUxRV/bu//dvvLFiwoDpLBtjtMd8LQgCgZInwMsrDDz/01VA4MgWwIkgvjfuXe1KP/4uUgGHY
Gwnz/qqeVly2bDZgGJB9W81j0stfv7HYi65D7n0LkBJvO20uVs2YlrYNAXPbclLgZBVvMC/Nbmbz
qyKR5scefeTLOeZ/BW4+gN8DADFGhGdNDFHvvfeuC9va2teaf8ZJf0HkdpY/AeBLl66CEALy2H7I
kSFI/vPmv5EhyKP7IYTAP126MtEMpW9PZgGCx6zLze3e3tG5/sEH77/UpQPo1jb4fijA75MAsx3v
ad/gyrXXXtt20UWXfEF4eNyf85dKK9v5/d++pAezpjUBsVHIw3uTs4vJm+ThvRANzZjb2ozLF3bj
3tf3pG3PZGDHHSowpJTQ43GoWghCCGzcsOmzV1555bP33HPPYccOb5/4Y7/v2zO/+TkDoNga/Gzn
+VcBKN/77ne/oWmhMJLj/jysK2iyjf1/6Nyl5hOO7DfPWV/uVDdL7qLrwNEDAICPnrfM2rppGQCv
BfdUevZ6XdW0qh/98Adftx0Zlu1aMNZ937aTfv1gztR/1nL//fdeOqV5yhIAHj/ev9xjev4t1vll
UuvZdFZXC+a2TQHiMciBgx5o3VjyKbL/AKDHMb+9Gcs7mx37EGzbu/zfPf8W77GfH2BK89TTH3jg
vsvyaSMSbYk3P9QE+TUAGGtjqgCU1atX12/adOGnrW1rHu9fvhOc5azXqGSy9f6vO22WuW2OH+Ep
fiup6AbkwBFICbzz9DnWVmYWYDLlqMvK+d2IW9dxEQIbNmz69PnnntvoyATkajt8x48BgPOEP9nO
/6ze8d///SXrPP9miigQ534gm8zGIBUArJs/w3xkwDlUyOL1Io8fBgCsn9+dsV3dtzsFgX0oIBQK
Vf/01ls/N0ZH0V5811767gPl2/h/82tfW9LW3r4GAJCYJOJlQrCUsjh7/4vbmjClptq8vO/wULnb
M5ZCy6mTQCyG5toazJ/WmNiLUk8o9/fN78XL9HjcTAcA6OzsXHfLLV9cmOUQQLcgwFf8FgC49f7d
ojjlwx/5yBdFYipwXPferH+aHNnS/2tntps9yZMDyeewVFgZOg5A4oJZHdbWTmUImAEILCkldD15
lkBx81/99ZesdiHP9sM3/HQYoMhzQofy8K9/fWVtXd0MAJDSgKFz1n8Q5WoAFrYlJo+NnJy8BaoU
WgjqOZdDOWM9RMdMAIDcvwPGC49B//39gFcm0g6fBBqnYkFbU9anSMlDAoNI13UoqgohFNTXN/Q+
+OD9l11yyWX3JtoIw1bcfk4fT6pgfgoA8orepk+fXnX+unV/Y+WpvJ76T2ElVQoyecnYdD3NdYCU
kCPDcH1CQInGFmgf+grE9Nnpj/cshNqzEMrKixH/j89AHj9StmVMGjkFSIkZTfUZv7ImhZmNP/et
INLjcWihMCAELli3/u+mTp3666NHj0pHo58tIPBFr9Ev6Yy8e/93333n9aFwuB6c+Ec5tNXVmjH+
6HD5x7O9UtSQa+NvJ6bPgfahWwA1VPbllaMjgATaG2on9btDlcEwjOSEwHBVVcM999zznjw7kqpf
oka/ZADs4zfZNqAyY8aMyNKly26w/qhyev/en1hTiTLH/lM9/aqwZj6ix9MeDzL13MtzNv4WMX0O
lNWXQn/qrklZrqz0GCSA6rC9msvc5hwCCC49HocSNuf2nblixU0zZsz45e7du4dtPX17BkBP/Kwn
2pmKzwL4IQMwVu/fCg6Uu+6668ZQKGwe9qfrnAREWUW0xIRfXvgnWdQVG/Nef8qZG8u+vEjM7YmE
/NLPoWKTUqYOCwyHa++8847r7W2G37MAftgznI296rLxlBkzZkQWL170HvNPJHQ9dYGIyZetxiKv
0FQlkUf20BCRFoJ67hVQztwIJTH5zti/A8bzj0J/5t6ST74T7T15P9dcvjJ/pxMZHnNbknfkitom
nx6PQQkrAASWLFl6fWdn50/27dvnHO9XbL1/++MVnQWo9ABA5BGpKQCUX/7yF9eFQqEIKrb3X/HB
pqdYk/+yfg2k47bMRFMLQh/5XxkpeKVnIZSehVBXXYLY//005EAJJ99VVRf2XC+su4xlyHbaWu5f
QSWlhKEbUFQVoVCo5tZbf3HN2rXn/8zRtrhNAlRtFw2qSJUeGruN/TsfU0KhkHraaaf/pbWT6zzs
j8ZQ9mPY7UXVXBt/O9E1B9qHvwqpaiVbjkpeh7alSpbU78f5JSHf0JNzfQRWrFjx3lAo5JxPlqut
qViVvPAiywbJ6P3//Oc/XR+pikxBYua/9FJal2gM6por85p8p3TNgXru5ZOyTER+IqWRPCKsOlLd
/NOf/nid21ByljanYtNHlTwEILJEYxk/X7jpog9a0+gNvXJm/ttxonLxWactde0BJocAyt89VM/M
f/KdeuYm6E/8qqTLkzcPrLtcydlKOn0tlZ6hx6EoKiAELr7o4g8BeNwlCHCbD6BX6jBAJWcAck76
s8pHPvKR7vr6+l44ojyivJR7JrsElI7evBdX6ZxZumWpwHVHlC/DMJLZ4br6+lk333xzd5YjAtwy
ARWpUgMAZ/rfuXGSqZlPfvJ/vN860LeyT/lb7ut7B6VYEuPEHvhX6OS7ki1Hgcq93qRrJFDu71dQ
SmWy2gghFHziEx9/X+LDuA0xO4OAivzQlRoA2Fd6tsl/orm5OdTV1XWB+SeSk/8of+XuuXqx5+2V
5WAmgEpEN1LZ/J6eng3Nzc2hsdqZSs4CVGIAIMbYIMmN8qMf/ejCkGYe+qcnDv2zDv2qtEKTrdwt
lhdbXq8sByMAryt3fTnuYqQ6ipqqVf/w+99f72jocwUCFZcFqMRJgCJHw28v4txzz7k2Nfmvsnv/
nKRUfPYJYM4gy/q5EoOvnMushaCtfRu0szZB6ZwFADD2bUf8uYcRf+qeop5MyAvrLtsyVNo17Gny
GLoOVdUAIXDumjXXAXjYEQDY2x7npEAPfOvzV4kBQK6G3zo9o1i8eHFtY2PjfMA63SMn/1Eh/BcB
iKZpqPrrb0DpmpP2uDJzEcIzF0E75zKM/vv/hBw4XNLlmFxeWAaqJOZkQPMaEVOapyxavHhx7auv
vnoicdIft86mPRCoqIam0oYA7FFYtpSMAkD59re/fZGqqip80Ps3lXtST5CKD2kh18bfTumei6qb
vw5ooUldtMlT7u9VkEpls9oMVVXVb33rWxvG6HgKx/2KUWkZAJElAnNuDLHijOVXWdvCutgDUd6s
jqMnerEFcllm7by35Wz8LUr3XGhrrkD88TtKshxJqgZ1yUoo85ZDaW4HABjHDsB480XorzwLFOt8
HRW4+aj8DEOHCg2AwIoVy98O4F5H+2Pv9Tvbn4r51lVaAJCr0U/ezpw5s6qhsXEOwGP/aXz8NgdA
W3lh3n+vrbwIsd9MPADIOv5e14jQFTdBaelIe1xpm2GWBWchdt+PIE8eL9kyEOViHwZoapwyv7u7
O7xnzx7d2dZkKRXT4FRSAJB37/9LX/jCKlVRVUAmUjleqwUKmbls3uckpeLLNQkwff0XgRZC6Pyr
oK28MH3y3R8eRuzJu4p8Jb/MZRadM/P+azF9VpE+t8trqBpCV9yY0fjbKdM6Ebr8RkRv/7ciZAKy
zIfgJMASy6zDKu1oDcPQoaoqVFVVv/jFfzrrxhvf/3SOeQDOYQBvfZgsKjUAyBUMiDVrz7vUGolh
75/GpYgpADFlGiIf/xaU7rlpjyszFyM8czG0NZdj5F//HrK/dJPvRAEnExJV1cXpOru8hrp4JZSW
zjH/VJnWCXXR2dBf/l3Rl4EoH+bRACoggAvOX3cpgN8V0BGtiC9eJU0CzNb421MyAoBom9a6HDA3
gX/G/8s9qSdIpYi0kGvjb6d0z0Xk49/y8eS7FHX+Gfk/d0H+z81Pub9XQSqVzzD0ZDM+ra3tDMcH
zNUWVUy7WikL6lzx2dIu4vrrr+8MR6oaAMDgVf9KwEzVlffSrpOXLpzosmrnX5Wz8bco3XOhnfe2
kl2G1yuvIZrb8l53orm9iJcBLqVg7RNBYrUhkUhkyjXXXNOWrd1x+bkiVEoAALexfpefxfXXv+cc
YZ38xze9/3KyKhlzMqXXipSGrQIs6scuStFWXZz3W2qrLirdCfi88hqhcP5/Hwp79ESAAd0nAsga
QhZC4Kab3rc6z85oxRwOWClzALI1/Ipjg4iFCxeeY/2R5Pj/OFmnTJbJ+6nbxDPKOLYqkjO2rMmR
wnabuj8xxZkEqBQw+U7pml26yXeBfY1ifU+5TwSRNPRkM7lkydJzANw1RhBgf8zzPdBKCQDcVrZr
Kqa5eep8wBr/908AMDmzlK2eDWypRWTcOu9PPuG4Lx23AkLIRKWYfcU5Z4GnfaQiHQRQ+OS7ib0f
4JF21yuv4fL3bkcAZN+/grVPUDrDMJKrsLm5eWGO7LNbIOB5lRAACLeevsuEC3HmmafXVVVVTYEv
x/9L+31KVXKZFZ2UEtWtU9Gx9ky0nrYQDdM7UDO1CaFIFYQyeaNI0jAQGxnFqWMDGNyzH4defh37
n/wjhg8dTVTiwhw7TtxPVe7Z1l32SUzW5W/HcxncCX3GIrwfX8Pt7wufuDbWPtHZWhUQQeIAACAA
SURBVI1L13Rg5bJWzOxqwLTmGlRHQlCVyav7dUNieCSKw8eGsX3vIJ57+RAeeHo/9h0aHuc+QU6G
NKAIBZFIZOqyZYtqXn75tROJX7kOQzvaLE+Pw1RCAICx0v7W4zfccOMCRZh7H9P/+bPGDK1iGKmK
rnXlaVjwzsvQungelEls7N0IRUG4phrhmmo0dXVgxuozID/4Fzj46pt4/db7cfi5l9JSofaviBDj
XPbJ3n290Gsu5WsU+rplqj5z7RPrz27Fh6+djzMWt0Fxbewnb6FVBairCaOuJoyZXY3YsKob//AB
ic2vHsT3btuCx58/VPx9ImCkYQCKAkUo4n3vu2n+3/3d/3ghS1vEOQAlkKvnn7aSz1m9+gzrEem7
DEApmBWb26ziup5OrPibm9C62JzBbkDiaHQEA/EoTuoxjBo64tKY1PpZANCEgoiiolYNoUkLoykU
RtuS+Wj78nwceGULNv/Lf2Fo9z5bb0dCCAVCGInKOs/9MjkEMMktUImOv/fOaxT4uhNdjoL/PPs+
MXdGLb7yiTOxfNG05HNldACIDwDxIcAYBWR8kqMWAQgNUKsAtRbQmiBCjVixpA3fX9KGF149iM/+
62a8tXto4vtEQCWHdgRw7rnnLgew2fbrXFkAZgCKYMyev/VzR2fHIuuPrIidsrFXdEZapdf7to1Y
/oF3QasKIWYY2Dc6hIPRYcTKHFRJAFGpI2roGIxHsX90CCGhoL2qBh3hGrQtnodN//4FPPfdH6Pv
gScTFZ6AohgABAxDgZnEGLvCK9IUgIJ5ufNeia9R2N9n3yfed+VMfPL9pyMS1gAjDozuB0YPJhr8
cpKAjAJGFIidAHDADAiq2oGqdqxY1IY7/3UTbvne8/j5g3sntE8ElX04ubOzc3GWVH+2TICne6KV
EACMtbKTz6mra+gBvD8BMDWu6Cg5jmIq7pCdldI0kpOcrHda/IHrsOjaywAAh6PD2Dl8ouwNfy4x
qWPP8AkcGBnCrOoGTA1HsPoTN+G1Wd14/Ts/AxLr21x/BqS0KryxJgHK9NvJ4uneewW+httZEV0n
AWbfJz79/kX4wDWJvkXsMHBqpwca/hxkDBjZA0QPANUzEQk340sfX4mFs+rx+f/zuvkU132ieJVM
zqMys9V/Hu2zST01EbCxoal3jIkkzjbK07weAOSzgpMlEqmeCgCGV79JE1K875LZszF3OMOwbiWW
fPQ9WHDVJkhIbDt1HAejw0V7z1KLSh1vDPWjq6oWM6rrseiKTTCiMbzxH7dBUQQSw3iJyr2ACWFM
ART3Nco2ByD39s62T/zTRxfj+isXmA8MbwdGDxVrgUpPjwIntwCR6UCkG+++fBFGRyW+/IM3XPcJ
TgzMzpASihCIVEda8pxRWhHDAJUwCySvIGDDhg1TFEXRwPH/nFKTm1IpTsMw0HPleix420ZIKfHG
yX4cGD1V1jObjbfsGTmJLUP9kFJi8TsuQecla5NX9kp9XpnHdyRnH6aAUvAW4muM+RrF3Q7Z9on3
XdGL669YYP75yTeBkUPFW5zJLMN9wNBbgARufMdivPvi6ePcJ4LLmgegKGpo1apVDQV0Tj3N6wHA
WKmWpLVr13ZYEWx5j8f1LuesZquiq50xHae//12QEtg6NIgj0ZGcaTqvl8OjI9g9fBKQwJkf+UvU
drdnVHj2w7rc11VxSuHbiK8x1msUcztk2yfmzajFJ286zXzOqW2QsaOQlfwvegRyeA8A4DMfPhNz
umoL3ieCzAqOhBDYuHFju+PXOTPTZVngPFVyAJBWli9fPsvKYJkbq9xhd7HLRNl38vRDnJZ/4r1Q
wxoORYdxYHSo7L34YpTdwydwJDoMLaxh6V9d7/h96vNnX7fl2m58jbFfo1jbIfs+8ZWPL0ckrEKO
HgZGDpY/qi1GGd4DGT2CSFjFl29eMo59ohzbzRvFCoyEAFasWD6zwCEAz/JNANA7o3uW9Ud+jGKz
nb0s35JZGZo7fevK09C6cC7ihoEdQ8fLX0kVsew4NQgpJTqXLcCU5QttgSHS1oXr2eDY/nv3NSaw
HfLZJzaubMXyhdMAIwYM7Sj797ioZWgnIA2ctaQDa5dPyWufGF994y/24ZGeGb1z852X5vUAoBIn
Abqu0IbGxrbkDz4MACbyPTIje5FI96XXB3OvvgSQEn3DJxH12cWTRvQ4+oaH0BWpxYJ3XY7fv/h6
8nMDzlvHVyxZJ07yd6kY7+fp1yjwdSe6HMk/T9++qW2e/j2QEvjQO+YCEpAj+8zD6/xEH4Ec2QcR
mY6PXbcAT774+7T6ALb1wUmBNrbv4ZQpjc4hACcGAEWQa8VlBAWR6uop1i/9mAGYKHt6z7pf1dKM
aQvnQJcS+0eGfLne9g6fQGdVDdoWzUfV1CmIHhtIfs58Pu5kr5FivJ+XX6PQ1y3l+rendc0GUKKz
JWKe6EfqwMiBMnwDJsFwHxDpwIolbWifWoWDx6KJOgHJ+oGNfzp73VhdU91UqT1+J98MAYTDoQbr
j/zYkE1EeuOf+rnjvBUQikB/dARRQy/7uH0pStTQ0R8bgVAEOtacYfsd0oIhl7VmlommXAvfWP5+
jYLT9xNd/+5jD9n2icvWtEMRAjI2AGnEyp6xL0kxYpDRAShC4NI17QXsE8FlXx3hUCTbUQAVFxRU
cgCQJqSFauHX7P8EpCb1ZDaO05bMA6REf2zEA7VS6Up/1Px8LUvmZawD5ySf1Ior7thz/huMrzHm
a0xwO+TaJ85eOhWQEjLaX/bvbSmL9flWLpma/z4RaFaABIRCZlvjUHGNPypgCCDvFalpocR1V/35
pZ1ISi79xDdW2lOgvrMdkMCJWNTXgdOJWAyQQN30dsd6TN1PHUGSGCNOrCdeDbCyX8N5NUDrVLhu
hBCY2Vlv7iPxE76tSwAkP9/M6fUu+8TY6yqYJAABLaSOdY1vt7bLk18mLwcAbrJGWUIRiZMAlXsR
vcUe0du/g1JKRJqbICExHI/7Otof1mOQkKhpbnKMb9rXh+OPZMZTxkWOnIKI1OT33OEhbw/gV+Jr
uPy9TFweN0UkH29pTtTt8RF/Vya6eZbP1uYal30ilQFgAGBjtv8QQglVao/fycsBQEErU0leq9bH
O+04pWf/Umk+NRyClDCv6ufjyi5mGJASUKvC40htTmy96Hu3Q5uzJM/nbvNIq1nK1yj0dUvzvUz/
CqT2ieqwmthH4v4OAAzz80WqVMdQiEjWFWz700lICDMzopZ7WYrFywGAJa9JFgL+vrj1eCJx+yzn
VDHTelIKKIoCJM585mdGokZTFNWR2szMAFjrJvWLib139Kn78g4Aok/d7+22uwivIaNRiFA4vz+P
jhSx/U9PZ7tnAARUJXFIgM8Oic0gdUBKaEp6ut/tWH5mAdIJIcY67r9isgKVEADkR3h+QqPnJMe5
/dzTSSh0LDl1qODE1s3II7ej6oKroPYuyPk8fecbGHnk9qL0OouxPUv1GsaR/VA7evL6e+PIgQkv
RxC+2zS5/NTZ9PIHKTSiMj8L9/cM2YYAkjOCA1CSKyAt3Wl7uFRiUZz46l9B3/lG1qfoO9/Aia/+
FRCPlXBBvCH26vMleW6hsu4T7k/wZ0l92MndJypVaj6pW7vJDEA5Ce+u4yIZ7+fL/p20dvIgXAQs
VaHls0+K1B8UoSY0jh7E8U/9BSKbrkX4vMugzpgLANB3v4XoU/ebPf9iNv4uy1zYZMSTxWkBXF4j
tvkphJaugtrWlfNP9YN7EXvxqYkvh0zV2pO93T3Pdd1UVPtVFn5qa3wTAMjEf7IC9t2sAbnbhP3E
/fEOw2U7V7c9yg9CmtT+Ecc6X7m0vkwAipZSikcx8uDPMPLgz4rzejllLrO+dxu0OUvz+mt9Twkn
I+oxDN/+f1B97UehtnW7v//BPRi+/buAHi/qMuSz3Ys19FMRZOa6Kdq5/V3qMKvklZTwIHsb4xe+
CQBoHALZ25mUPysrt2Ue/e29eQcAo0/eV6oEgPn44ACG/uvrCC9fA23x2VCndQIA9EN9iL/2PKIv
Pg3o5Z6EV4EbnqhAPgoAnOGml2Xr7udS/CEABLK3k28q2Pl3FcRlmUcfvg1V698BbWbuyYjxHW9g
5OHbSjYEkHqjOKLPP4Ho809M/H1yLoN1J8/tjgAFxXDbJyZrCMCtDvT6Oi9yVtADfBQA+FuxhwBE
Whvnny90NsmqLo+0ph+PepKxKE7c8lHUf+a7WYOA+I43cOKWj/pyMmLe291/dXx2yUNfg3d5XzJ5
OQDwxXGWXhak8c6CP2MlD49kWWbj6AEc/5/XIXLhdag6/4rUZMRdb2L0yfvMnn+JJyNOuoKXIYAR
AI2HL9onLwcAVGqV3MgVqsDPWMmrJucyx2IYvv9nGL6/9JMRvbDuCm//gxMUiwB8RsqNAUClKMEY
QCUPcxcqNRQchFywV5bZC8vhkufORlT43I9CuY2LcQwgUBgAVIgSTAG0zXcKTmWX71Qw599VFK8s
s1eWo6DtXsGpn4KZn7Fi89c0YQwAAoxzAHI8P3lb/nVT0El8Tp30xDLDK+tu3H9R/mUvvSB8RsqF
AUDFKEUOIHi9ncIPA5yERRuDvnsrtHnL8npufM9WTywz4I11V/BhgB7a7iXnum6YAwgSBgAVoiSH
AQYwA5D/FADvBEcjT9yNujwDgNEn7vHEMgPeWHcocLsH8eyYnAIQXAwAgixAlV0l9+hGfv1LRDZe
A23WwpzPi29/HcO//uWkLZc/BTIFQAHFAKBiFH8IIIgZgELPCOeFdSOjoxj4wgfR9I/fzxoExLe/
joEvfBAyFp305cvGC+uu4KGfwA+LcQggSBgAVIoSTAEI4hFPhbYDXukkGUcOov9vr0bkknchsu5K
aD3zAADxXVsw8sS9GHnwVsgSn8FPDp+CqM5/MqIn1l3B7X+AAoDkGADb/6BiAFAhSnMYYPAqu3zb
Ad0woCpKYmDYG9dLlvEohu/9MYbv/XFZ3j++5y2E5p2W33N3by1/9CTMy7bHDWMc7b//9wm2/8QA
IMgCVNkV2haNxA3UhhRAUYC4NwKAchv5zd15BwAjj99d/vZfVQEJjMQKuaywx1I/JRWEz0i5+DQA
8PoX23kFrHxKCeYAeGicu9Rknrlgc9azwKloDDUhFVC1kqfWK8Xwg79A9YXXQJu1KOfz4ttfw/CD
vyj/eQA0DRISw7E4hBDJ4sbcBWy/8/8uYVOKHMB46rhArXRP8GkA4EOlmAMQxEmAic+eyA67PM/8
/eFTI2ipjUBUVUOODE/qsnqVjEbR//kPYMoXf5A1CIhvfw39n/8AZKz8QZOoqgYAHDw5OnZbljw1
RvCGxTgGEFy+CgAqZVKblPkV2O5zDsAE5TUHQCT+F9hzfBgLWxrNM/ANHJ3URfUy48gBHPv421F9
6V8gsv5t0HrmAwDiO9/AyOP3YPiBX3gmYyIiNYCU2Dt4CsL2z5T+nc/8TgRgn0goSf/fpQ7Lq87z
uApYxIL4KgDwt1IMAZgCkQFI3rM+f5YUQOI5bw0M4UIASl0jdOyZlGWsFDIew6l7foxT95RnMmK+
lLoGAMCb/adcmjPn/mRYaTEgIPtEqsVlCiCoGABUCFVToet64X+Ya59OzG3zyCT30rI+o+3zuw4H
J7Itzxw8gY9JCdQ3BqMx8CFR3wQpJZ45NAihmMM+btvcGvbhEEBx2n9NU0uyuFR8DAAqRFU4jOHh
wseic+3TQZwDkFmvZdZuAgJvHR/BwHAUTZEwlNoGGCcHJ32ZafyUukZADeHYqVFsGxyFoiiOIQA7
mdnOBWCfsBS7/18VDpdoSanYGABUiKqqKgwPj4zjL3MNAQQoAMh61rN01lEAQih4es8RXD63E0pL
O4yTxyd9mWn8lGntAICn9xyFEIrtCICxZgEGUXFDgHC4qmRLSsXFAKBChKvC46ufcuzTMq5DqCoU
AIaPgwBFmKc9lLqesQ6ch4VJCQhFQEDi7l1HcdncTijNrZC7tgLGOIZgaPKpmrnNANy180gi/W+O
+bgdBigNmfw+xOM6NFVJ7CA+HhsTCiAlYrpR9BRApIoZgErBAKBChEuQVotHRxGKVEOBgO7jyk5V
zMouPjqa9rizMbB+ltKs9f7cP4ztxwYxq7kealsn9P27J3W5aXzU1g5A07D16HG8dnwEQpgNupUF
yJXxGhnVUVstIKEA0scBn1AhpcTwSPE/YzjCAKBSMAAoA/tJSXIVu0hVVZbxyzHey+WfkrjG58jA
SWjtEVSrGqJ6IWdLqyzVauKEMP2DUIT5+ZP/XHqEilAAARgS+Mnr+/GP59RDa58B/eA+wMfryRdU
DVpHDyCB/3ptPwQUKMIsbttcSpm2TxweGEVttQqhVkPq3rmwUrEJtRqAxOGB4cx9wuVfISJVkfT3
Gkd9R5ODAUCFaGpqLPprDh08hNq2FtSHwhgYHc/8gspQH6qClMDQwSMZv3NNCUuZrJQe6hvEDf0n
0NtUB62zJ3GOe/IqbXovoIWw7egJPLb/hDn5L7GN3RoaZzZg14Eh9HbUAKE6IDowqcs+qUJ1AIBd
+08V/aWbGotfV1Fp5DoYmjykpaU5v7E6+/i2IlxLYqYbBt/cBUhgalV1YWfrqLDSXFUNSGDwzR3J
z+5cJ4qqQFEV2zpKjBsrAl/fvBuGlFA7Z0DU1kHynyf/ido6qB3dMKTEN1/anbEt3bazc594YcsJ
QEqIcHPZv7elLNbne27Liaz7hH39FVKmTmsud3VJeWIA4HFWr6VlanOh+2HOogjg+EuvQxoGmiPV
0IQCKaXviiYUTK2KQBo6Bl96HW71mZUCdSuqIvDSwDAe2n4QgEBozlJA0cZ/qnOW0hRFM7cNBH69
7QBe7h/OuV3NlHfmPvHQ5kHoOoCqZkgRKnc7XZoiQkBVM+K6xGObB133iYmUlmYGAJWCAYAHmI28
62+S96ZObR7X7mgeAuVe9IFBHNu6AwJAV11D2RvrUpSuxNng+rfuhD540nU9KIqadR0B5u3X/3wA
uwaGIKqrEZqzMLFpyt3qsQDmDP7QnEUQ1dXYe/wkvvXKgZzf+1zb/GB/HH966xgAAaW2q/yfrQTF
/FzAn94awKHjes71NJ46p6WlJedhl6lDbTkHoNwYAJTBeL74U6Y0mWfYmmB47kx5Hnj0d5BSYkZd
A0KKv7IAIUVBT+JMfvsefToj1ZnPcIlZFESlxGef245T0TjUKa0I9S4odz3Okiih3gVQp0zD0GgM
//DsDoxIQChKWto/V1rbuU/810MHzf20tgsQIQ902YtYRAiithsA8J+/3p9znxhP0UIaGhvrS1p/
UvH4NADwQK00jiJSdZBrmTZtasFrIluwYf08tGU7+rftgiYULGhqKX8FVcSyoKkFKgSOvbUTp7bs
yLoOhBDJyWJZfxYC24fi+NQzb2E0rkNp7YQ2a6G55TwQ7ASyANBmzofS2oloXMfnntuOnUNxM72f
ozi3rfP78NRrp/CnN/sBoUFpnF/273Exi9I4HxAqXtjSj2deH865T4ynVz5tWsuY9ZhVyl3fFl78
x6cBgLflcxiM287X29OT81CdbP+sw6Cylb23PwA9GkVrTS16G5rKX7EXocxsmILWmlrER0fR998P
jLkOsq0nVVHN3yd+3twfxZef346YYUBt7UR43jJA5cE0k07VEJ5/GtS2LsQMA198fjueOzKctq2s
bZfvtraXL/+iD9HROERkGpS6nrI33EVp/Ot6ISLTMDoaw1d+vjevfaLQf7Nm9mRsqmyBBIcAyo8B
QBnke0ysc6ysd2b3hFP/brOfo4eO4c07HoSUwOzGqWirqSt3XTWh0l5Tj1mNzZCGxFt3PIjo4f68
ZzlnSxnbH3v80BA++bu3MBSNQ2mehqqlZ0OpqS//Bw9IUWrqzXU+pQXD0Rg+9cxbeOLQqWTaP9f2
y3ef2H4gjq/ftsPMzDXMBqpby36Uw0T+oaYNomEWpJT4+q07sOOQXtSZ/1bp7el21GWF1Xk0uRgA
lFE+O4D9d7093VCUwjeZ8zhot3Lqj3/GnsefAaTE0qltmNs0tey9+PGUnvomLJ7aCkiJ3b95Bqde
eKWgysctVey8FULBC/2j+NhTb2L3wBAQqUFo6dnQZsyFVLRyt4/+LYoGrWceQkvPBiI12D0whA/9
9k08d2w0j22WuZ3H2id+9fsh/PyRvYAUUKcsg9Iwt/xZ6HEUpa4XatMSQAr89JG9uPPZUyVpkBVF
wYwZ0zPqLbf6iI2/N/gndylTt9LjwzXm8onkbapLklns+3IoHEZnRxv6+g4U/J6KUMyeQOKtrPtC
ETAMAxICR+9/AjKuo2vDuehpaEJE1bCl/zBG4t4/+11YVbFoaitaa+ogpcTup55D/4O/hSLU9AZB
pG6t4iSESK4ja/3Yb6WUMAwDO4Z0vP/p7fj7ha3Y1NsKdXoP1GkdiO/bifiBvbx2QLGoGrS26dA6
e4FwGIYBPLTjAP759SOIGjK1TV0affv2dspnn/jWXf0YjQM3XjTdHApQIzAG3gT0CjhxlhqG0rQQ
SrUZEP/3E3vwL3cPjGufyEfX9A6EwuH0UXPXwf9UsQd4nicdtz7gnwCgguQTfbv1WKSUmDmzd1wB
gL3HoyiK2ZjZHjMpOPbQUxg5cgyz3n4R2mpqMa26BrsHB7BzsB9R3XsNWlhV0V3fiN6GKVAVBfGR
UWy/8yEMb3417Spwbj37XD0Pax3Btn7sjymJIyZGDQNfefUg7ts7gL9bNh0zG2uh9cyDNn0m9CMH
oB/eD+MEryQ4Hkp9I9RpHVBb2gEtBADYdmwI336lD38+Pmoeqpdj8qY9IHCT7z7x7/f1Y9+REfz9
db2IVLdCRFogT+6GcWInYMQmaW0UQAlBqZsBUdcDoagYicbwjVt34a7nhie0T4ylt3cG4BjzH6t+
K8b70vgxACgT1x3C9TlKWsOzeMkCPP27P4z/Pc2uTnIilGEYyVszbFdwavNreGP3PrRddSGmzulF
b0MTehqacGR4CEeHT+H46AiG4zHEDGNSryKoCIGQoqBaC6GxKoKp1TVoqa5NrreBrTux766HETvc
b44HZ0kLC0Ukb3O+n5paP1av334fEsmfXx6M4oantmNjWy3eM6cVs6fUQm3vgtreBcSi0I8fgzw5
CGN4CHJkGIhHzasTGv69CFNeFAVCVQEtDBGphlJdC6W+EUpjc7LRB4Ctx07gp9sO4zcHhxLbboyj
NsZo/C357hO/enYEL25/E595ZyuWz2uGqOuBUtcDOXIEcuQoZHQQUj8FGPHJvYqgUABFg1BrIMIN
EJGpEJGW5K83bxnALbcfwM6DelH2iVwWLZpvLlLydZWMhl1wCMBTGACUiaIoGZWWswIzeySpvxFC
YFrLVLS1teHgwUPjfl/DkFASaU77bbJhg0T8yHH0ff82HJrVhfYN52LKrG60RGrREqkt3kooBsNA
//bdOPzEsxh+a1fikq8uqeC0da1AUdxPUuJkrS8gtc6s+25zEB47NIzHDu7E4sYwLp/ehFUdjWiO
hKFObQemtk/KKvGLY8NRPLN/APftPY7XB6OAEIkT+OTXoyx0G4+1T+w4LPGBfzuAlfOO4qaLWrF8
TiOUqhaIqpY83mXyxA3gT28dx/979CieeWOk6PuEm86OtsQhgJmTmPOp66g8GACUSSGpf2sHsrIA
y5YuxKPjDAAAAUWkxuckzJOmmGOe5n17gxbf0Yc93/8l9jXWoW7JXNTOnIHqac0IN9RDrdIgFLU4
KyQP0tChj8YRHRzEqUPHMLR9N06+uhXG4EnXXmCutHD+VzgTUBWzo+62fqz1llyficdfG4zhtcHD
kK8dwuxaDWdPrcWchip01UUwtTqE2pCGKlWBOoEelx/ohsSobuBkLI6jwzH0nRzB1sFRPHt0CNuH
4mnDL+mNi3vPv9DG31TYPvHcW3E8+2YfWpsOYtNpNVgxpwYz2iJoaQwhElahqZO3TeO6xEhUx5GB
KHYeHMYLW0/hsZeGE2f4K9U+kWnp0kXJ+/bXtMu1PFQeDADKyL4DukXJ9kbfer6UEkuWLMJvHn8q
7XeFvq89fW1PbWcrxokhDP7+Tzj+zItFXAMTk2wc1MyZ3m4VzfjHGwUUVaQ1+skZ1o71JiAyft4+
rGP73kEgcdIgys6+bRRVST7m1vgXb/uOb584PKjj50+dwM+eHCziGpiYydsnUhRFSUv/25cl23ty
7N8bGACUST6pMcB9HkBtbTVmzuzBtm07JvT+FmtCm1tAIWy9WnisAXM2CMjSOGQ7FGy876eMccrk
XOvMS+vPi5wNCPLYvsXqTXKfGJ/Zs2aitrYm+V7O8f/ke+YIBKg8GACUkVsGQHE8Zs0DsO84Ukqs
WrkC27ftnPD7Q0gYhkwe8uZszGA71S0qtLITBaeEx3hPYa0fuAYAyLHOvLT+vGh8AYD13OJtX+4T
+Vu16gyX93Hv5LhlO6l8GACUUba0f64d19LbOwNdXR3Yu3f/BJdCJCY7GZDSfWKbFXTAw5UdcjYO
xZ5kZG0LmXzffNeZl9afF2ULAODYvm4/F3EpuE/kafr0DsyY0Z32/m51Vq5ggMqHAUCZpfX+HcU6
Ljk1S9l8XE8cj3/OOWfjttvvLspyCKFAwOrVCtceDyqqsoOtoS7d+1tj/tZhZLnWmTUngHJz267I
0qst7XJwnxjLmjWrkvdTDXzuXr/9ZyovBgBl5DYeZh8GELaJgPaUmmEYkFJi9uyZaG9rw4FxHxGQ
sUTJq3QJW5obFVPZpVLBk5laTFWu9nXm7XXnZW7b1fpuFivVX8DScJ/Ioq2tFbNm9STfL9XoZ04A
VHJMdqby8VEAYD9Po3d2yLEoikgrQiBxmzlhxsoIWOlHIQTOOecs3Hnn/UVdpmQlK+yNmbDdeoO9
YbDflnGJEmPIsAUA3lx3Xua97cp9ws3a81a6ZhycvX1rvoFVtymKgKpa5x2oObaHIgAAIABJREFU
nLraj+cC9lEAUJkyev8uwwCpxl+BEOlBwPz5c9DT24Vdu/aWYulSFQmQ1qst706Q3jP0plzrDr6q
RIrDPvaPCt2uwdknuru7MGfOrMR72ucvZT/sz1nY+y8/BgBl5txBVFWFrutpKbPUXAABKdMPCRRC
4MJN6/GfP/oZdL3UpyC1Kj8qHNedPwVvu6qqgosvXp/WgKfqMJeGP3FfVVUeAeAxDAA8wC06VlUF
um0SoD0LYP9ZSomWlmacdeZyPPvsC+X+KETkcyvPXoGWqc3Jn+2T/9wm/Znpfmf9NnlnEKXsOA3T
A7KlyFTXx90Pn1mzZhUaGxvK9hmIyP8aGupxzjlnJX9Ob/BdGn+Xhp/pf+9gBsAj7On/5DCAkpr8
ly0LYB0SGAppuPDCC/Dfd9zrqVnJROQPQghcfPEGhEKpqzRm6/2n7mem/3n4n3f4JgBIOwagAts/
cwdSElc705O3AolLkyZu3e5bDf7sWb0468zT8dzz3jlfPxH5w8qVZ2DWzJ5kZWse3mfWQwJI3k89
Jmx1WupWCKUi62j/HQPgowCg0pljZekZAPPWbOCVxLnJrQha2qJvay4AAKw7/1zs23cAfX0TPUMg
EZGps7MN5527OvlzWm/fZXa/cEz8s98y/e8dzMV4iHNHMYvzeNr0mbXOlJqiKHjblZcgUh0xjwZi
YWFhmUCJVFfhyisvgaqm1zNudZG9jlJVez2mJus28g5mADzEHjUbhpHMAlg9fHsWwDolqTWb1p4F
qK+vw2WXbMKv7rqvIlNtROQNQghccdlFaGxoSHvMbVzfeRSTs/fPyX/ew3DMY5wRsz1ydj2ZRpaJ
NXPmzMSFG9eV7XMQUeXbsP48zJrVm/ZYttS/26F+zkLewgyAx6Sn0Mzev1WkVJO9fisDoBgGYM0L
cFy//PTTl+Lk0Ck88/vnyvqZiKjyrDl3JVaccVraY9lS//ZOSrbUP3v/3sMAwIOcDb9VdN3IGAaw
TwiE4zrlSOzEI6Oj2Lz55TJ+IiKqJKeftgTnrD477TFronKu3n+27CV7/97EIQAPsnY05w6kaZlD
AaqqmifbyDHOtuGC87Bg/pyyfR4iqhwLFszFpo3npz2WNgE5Uee4jfFbvX9N09LqMPb+vYkZAI+y
DwFompZM71uT/ezDAFJKqOZFy5ORtnWCIFgTeS6/CJFIBC+99EoZPxURedmSJQtx0YUXZDTYaUco
jTHxjzP/K4fPAgD/nKpBCPOiG4bhVgxIKRKH5UhIaf5sXpZUgZQGAMURBAAXbjofjY31ePKpP5T1
sxGR96w8+wysPW9V4qdUHWo24qlL+Nov6Wt/zPrZWcxYovLrZJNfPofJZwGAv1hRt7P37yxWr19K
CZnYYa2f7ZMCkdjJw1VhPPbokz77KhPReAghsGnDWpx22uKM39mHGoVjnN/e+9e09LS/dZ+9f29j
AOBxVgBgDQPYgwHYJv3ZAwHrcbhMCgSA5actQUNdHR789WMYHhmd5E9ERF4RiURw2aUbMWvmjIzf
2Sf9Ocf97YGBpqlpDb89ECBvYwDgcdZO6N77j6f19tNoGhCPQ9M0xOPxjN/Pnt2LG977Ttx3/yPo
28fTBhMFTXtbK664/ELXq4gKIaBpmtnIa1qy8XeeqTQVBGgZjT8n/nkfA4AKYKbYUhMBxxwGkBJS
AjLxmHVtAWcQUF9fh3de9zb84dkX8Mzv/1iWz0ZEk0sIgeWnL8H5a89JO72v/ffOnr+z1+9M/TvT
/0z9VwYGABXCHgQ4A4GcEr8XQrhmAhRFwTmrz0JHexsefvRJnDhxopQfg4jKqKGhHps2rMVMl5Q/
HD1/c8a/89ok9nR/5ri/9TNVBgYAFcKKyu29fril/jNogDCPBtA0DbquZ0wMBICZM2fg/Te+C88/
/yKefe7FtCMIiKiyqaqC05Ytxpo1KxEKhVyfk9a7V1Woipr10D57z9+Z/qfKwQCgguSeD5A9KBAC
0IUA4vHk67g18JqmYfXqs7Bg4Tw89punsWvXnkn6ZERUKl1dndi4fg2mTm3O+py0k/loGhSRflx/
+pVKlbQGn+P+lcuXAYCfr4AnhAJNCyFx3h/Xoihq4tb2mACgagD05O/sVxC0a2psxNVvvwxvbd2O
Z5/djEOHj5TlsxLR+LW2TsOqlWdgzuyZQJZ6MXWpcQWKkmjshTXer0JR1OTvhLACAi1ZNC2UvBVC
8XXd60e+DAD8zjkfwI2zl2+PzO2/yxYEAMDcObMwd84s9O3bj2d+/0fs2dNX9M9CRMXV2dGGs886
AzNnzsjZI7df1jf9dL7ZZvqbvf1QKJSRAeCkv8rEAKBCWfMBLM5gIJHtT3KrCIQQiYsMuc8LsEzv
7MC1V1+BPXv34YXNL2PXrj05n09Ek0tRFPT0dGPFGcvQ3dWZ1/PdLjOe7VA/52x/jvv7AwOACqZp
qc0npYQQItnQm7P+M8f5rd6/EAqESM8Q5MoGAEB3Vye6uzoxMjKKN7dux+uvvYl9+w8U/XMRUX6a
m6dg0cJ5WLxoPmpqqsd8ftpFfZJBgHWqXzUjEDCLkuz5Oxt/ex1ElYdbr8LZd8Cx0n1mw28FCAaE
SDX8zpIrEIhEqrBsyUIsW7IQR48ew5tvbseuPXtx8OBhZgaISkhRFLS3TUP3jOlYMG8Ompun5PV3
zoY/26V8nbfO2f6qqqYNAVBl4xb0gWw7on1czp4ZcAYDgEg+bj02VhBgmTq1GatXN2P16jMRjcbQ
t+8A9u7pw96+fThytJ+HExJNgKqqaJnajK6uTrNM70AoVFi17dbrNyf2iYxG334/26F+TPv7h08D
gOBNRdU0NfG5ZfLqW/bbeDxxOKCOtMeFQKLXj+TP5mMir2yAXTisYWZvF2b2dgGJYYnBwZPoHxjA
sf7jGOgfwODgSUSjUcRiMURjMYyORhGNxpg5oEBRFAXhcAhVVWGEQyFooTCqwiE0NNRhSnMTpjQ1
onlKExoa6l3+Or/9MZ9ev/1Svtkaf7PXr9kyAlbjH7x61m98GgAEk6ZpGfMA4Oj1O3+29/zNokBR
MocE7BcfypcQAo2N9WhsrEdvT3dJPjMRpVj7vFsjb/X6s53W12r47cf2s+fvbwwAfMZ+Mg6rUTd3
/lQjH4+nGn57A28GBGY2ADD/zm1uQF6nICaiSWPfv50Nv7kv5274nY2/8yQ/oVCIh/r5EAMAH1IU
JbnDOnv41mO6rkPXnb3/zAmBzoxAtksSE9Hkcvb2nQGAeaSPezbAmf539vqdgQAbf39iAOBTzsbf
7WdF0aHrZs9fUZTkkEBmzx9pgYCUMvmcfE5FTETFkTlkJzIa/2wNv1t2wDrEz+2CPtYtT+/rXwwA
fMy6spdbhZEqOhRFQNeNtAyAe/rfCg7MyYbOjADSLkcsM05URET5cZ65097bhyPAz/bYWA2/+0V+
0ht/8jcGAAFgRfHWzh+Px10qBz1tWMA6sZA9ELAaekWRid8rkNJs+K0AwHkLx1kKmSUgypRt4q7F
3sjbb62Jfe6ZAJGxn9tn+9t7/s6fmfIPBgYAAeE+BKAkU//2jICup2cB7EGAoiiOQEBJDgmYFxnK
DACcwQAYABClyTcAsNL7Yw0D2Bt9e+Pv1ut3Fqb8g4MBQIBYQwLZJwOpiSyAnrw+gGGkBwGpxl/J
SP+bt+kBgXXfwgCAKJMzAEg8mmjUxx4GcDb2qUAgdcEfJeMUv+mFvf7gYQAQQPYG3xoOsBp/ZzCQ
mgMgXbMAsJ010KpAnPMBLLkOH2Q8QEGSrZPt7Pm7Nfxjjf0LIZKp/lyNv/137PUHEwOAALMfLmg1
7PbGPzMISAUDVgCQ6u2nJv5ZFVMhY//MCFCQZGtwcw0FOAOAzJ6/22Q/90v7KslTArPhDzL/BAAy
dcu2pBACqqpBUWRiQpGVCUjd2k8UZB8GMAwDhmPWv7PRZwBAlGk8AYDrIYCuE/3UrEGAs+HnblcA
6bj1Af8EADQh1vwAKWVaBsDe8Fs/O48KSN5nAECUl4kEAEqWyX7Zev9M9VM2DAAojTl+qKbN/Hc2
/G5BgP02o4wx/g8GABQwuRriZA9/jBP/uM/0zzzFLxt+yoYBALmyAgF74y+lzBgGyCsAyOPEQAwA
KEicDbLbxL9sJVsAYO/lc3yf8uGjAMA+QMPGpJjMyUVqYnhAcU//59H4MwAgMk0kAMh1op/0owi4
TxWX/yYB+CgAoFKzVz5Wg50rAHA7PbCFAQAFWb4BAFyO93cGAG6vR5QPBgA0LlaFY50v3D7Jzx4M
gAEAUYZCAgBno+/290TjwQCAisJeMdnPA2AZ62qBDAAoSNwacLeZ/9meS1QMDACoZFiJERF5F0/+
TEREFEAMAIiIiAKIAQAREVEAMQAgIiIKIAYAREREAcQAgIiIKIAYABAREQUQAwAiIqIA8s2JgGTi
P/PSs+VeGiIi8hN7G+MXzAAQEREFkG8yAOn8FKMREREVHzMAREREAcQAgIiIKIAYABAREQUQAwAi
IqIAYgBAREQUQAwAiIiIAogBABERUQAxACAiIgogBgBEREQBxACAiIgogHx0KmCZuuXVgIiIqKik
47by+SgA8OPmISIir/Bb28IhACIiogBiAEBERBRADACIiIgCiAEAERFRADEAICIiCiAGAERERAHk
q8MAU/x2sAYREVFx+ScAsJ8EgO0/EREVkw9PNOOfAMDGR9uHiIioJDgHgIiIKIAYABAREQUQAwAi
IqIAYgBAREQUQAwAiIiIAsiXRwHwOAAiIqLc/BkAsP0nIiLKiUMAREREAeSbDABPBEhERKXiwxMB
MgNAREQURAwAiIiIAogBABERUQAxACAiIgog30wCTE3/4zRAIiIqNv+1L8wAEBERBZB/MgA8DpCI
iErFh8cBMgNAREQUQAwAiIiIAsg/QwA2PsrQEBERlQQzAERERAHEAICIiCiAfDkEwEEAIiKi3JgB
ICIiCiAGAERERAHkzyEAjgAQERHlxAwAERFRADEAICIiCiDfDAHwUgBERFQqPrwUADMAREREQeSb
DEA6P8VoRERExccMABERUQAxACAiIgogfw4BcASAiIgoJ2YAiIiIAogBABERUQAxACAiIgogBgBE
REQB5KNJgKnzNEnOAiQioqLy37kAmQEgIiIKIAYAREREAcQAgIiIKID8MwdAOgoREVGx+LB9YQaA
iIgogBgAEBERBZB/hgDS+ChHQ0REVALMABAREQWQLzMA7P8TERHlxgwAERFRADEAICIiCiBfDgFw
DICIiCg3ZgCIiIgCiAEAERFRAPlzCIBjAERERDkxA0BERBRADACIiIgCyDdDALwYIBERlYof2xdm
AIiIiAKIAQAREVEA+WYIII2fcjREREQlwAwAERFRAPkoAyBtt0wBEBFRMUnHbeVjBoCIiCiAGAAQ
EREFEAMAIiKiAGIAQEREFEA+mgSY4p8pGkRERKXBDAAREVEA+ScDwKMAiYioVPx3FKCPAgDAn1uI
iIg8wl9tC4cAiIiIAogBABERUQAxACAiIgogBgBEREQBxACAiIgogHx2FIDJX/M0iYiIis+XAQAj
ACIiotx8FADwTEBERFQq/jvPDOcAEBERBRADACIiogBiAEBERBRADACIiIgCiAEAERFRADEAICIi
CiDfHAbIgwCJiKhU/HcQoI8CgDTST5uIiIio+DgEQEREFEAMAIiIiAKIAQAREVEAMQAgIiIKIAYA
REREAcQAgIiIKIAYABAREQWQf84DkHYmIJ4HgIiIisiHZwLyTwBg46PtQ0REVBIcAiAiIgogBgBE
REQBxACAiIgogBgAEBERBZCPAgBO/SMiotKSPmprfBMASMAAAIhyLwkREfmNEInGRSbaGh/wzWGA
0pAGAEVAMBtAREQlIaXBAMBrpDQMSECw/Sciov+/vTsPl6us7wD+Peusd18JhASiIQlKAJdCxCKo
UESWx9ZabW1xidQuVm0R9emjJTxgBXx81OJWFyANBZHLIqjQyJKQ3EhbSIJlueSGxKz35s5dZ585
c/rHnRlO3rznzExyk5kz9/t5nvPcuWfOTebcSeb3e3/vNscURZktNc82NptC0yQAhXJWpjD+ExHR
3Cp2ARQKBaveL2WuNPIYALuWo2AV8nD20xAREc2RUmyxbTtXa3yq92t308gJQE1y+XwSAFRNq/dL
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
q4tAbP2LXZ90nPGDv34USUvfKwkQqwDiwkFidwAcX6tJABThtaHCvw/+2yFqHF6B05ZcIwv68EgA
ICQCzlJ/aU6+14Y+XoMAGfjrhB/i9SerCMgCfzVLCMtmCYAJAFHTO94JQLVz+2sZHMjAX2f8EG8c
iiTYVyr9V5MEyMYHgAkAUVM5XgmAV9CvlAC4JQEM/A2CH+KNR/EI+m6l/1oTALGrgAkAkb8dSwJQ
qY/fa25/LV0BNgN/Y+GHeGOTVQXcgr7bioGVZgxAeA4eX8XXRkSNQRZYxcAva+VDEuwrTfcTg7vs
nDMZYNBvUPwQ9wdFEuyrWTK4mumCYAJA5HtzkQDIkgCvBMCrC4CtfR/gh7j/uCUDYhJQbTcAmAAQ
+d5cJQCVAn+lSgCDvo/wQ9zfxODuVv6vtFYAJN+DCQCRb1STAKDK4O8W+GWtfwZ9H+OHePMovZe1
tP6ZABA1hxOZADDgNwl+iDcvZ/BmAkDU3I5nAuD255PP8UN8fpEFeyYARP43VwmA259FTYgf4lQi
C/ZMAIj8oZYEwO16IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIi
IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIi
IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIi4P8BNTXemJ/BQcYAAAAASUVORK5CYIJpYzA5
AABtiolQTkcNChoKAAAADUlIRFIAAAIAAAACAAgGAAAA9HjU+gAAAAZiS0dEAP8A/wD/oL2nkwAA
IABJREFUeJzs3Xl8G/WdP/7XZ2Yky7fjOL5ix859B0KAJBBCyMENpeVot11KoXeXbff49rvtr8du
D9pvr+1+d7ff9rttt/vtSWEpN5SrUKC0QAmFcgVyJ86d2HHi2JY08/n9MRppNBrJki1Zo5nXM49P
JMuyNJrRfD7vz/vzmRmAiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI
iIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI
iIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI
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
GWDQb1D8EPcHRRLsq1kyuJrpgmACQOR7c5EAyJIArwTAqwuArX0f4Ie4/7glA2ISUG03AJgAEPne
XCUAlQJ/pUoAg76P8EPc38Tg7lb+r7RWACTfgwkAkW9UkwCgyuDvFvhlrX8GfR/jh3jzKL2XtbT+
mQAQNYcTmQAw4DcJfog3L2fwZgJA1NyOZwLg9ueTz/FDfH6RBXsmAET+N1cJgNufRU2IH+JUIgv2
TACI/KGWBMDteiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIi
IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIi
IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIuD/ATU13pifwUHGAAAAAElFTkSuQmCCaWMxMAAA
8eOJUE5HDQoaCgAAAA1JSERSAAAEAAAABAAIBgAAAH8dK4MAAAAGYktHRAD/AP8A/6C9p5MAACAA
SURBVHic7N13nNv0/fjxtySP2zOXW8klXCbZE5JAQkICISQhIUAYDVBGSoGWAr8uCoVCKWkpHZTR
L6W0rAJtgUKghS+j0H7LLLOEGQij2fsul9ywLf3+8A1blmzZZ5999uvJ44NtWZYVn9b7/RkSAQAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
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
ve/7wPUpDlWvzT+udT9uPoA0Rb/if4URAKxMrbT+R68bdQxE/1asC3/679tPP+3U6cc85rGnF4td
8x7L5wuhr28gTIwLAQAAoJ58vhA2bjopdBVrRtiG6enJcP75P/7M69/wpp+kOFSj+b7SjvdvZkgA
K4QAYOWpJhTw9cbwp+0GaPT8WN/57jm3/NqvvXjtphNOfGIhsjJAoVAIvf39QgAAAEiQz+fDho0n
hu7unprHZksz4aqrrvj+b/32q76Y4lDRwr9eGNDKuP+4kIAVxCoAK1OadTiTWnfi2n4arQjQsHL/
9d/4rU/dfvst15YrtRP/dXf1hPUbTgy5mHFMAACQZblcLqzfcELo7u6teaxcKYc7b99y4++84nc/
neJQjQr/uPqg2foh+lxWGBXZypR2vE6j51Uix4u2BUX/w5Foamqq8qpX/cF77rtn6z2Vau1/C3p6
esP6DZtCLle3mQAAADLjWPHf09NX81ilWgn3brv77le86lXvGhsbS1Nspyn8QwuFf71agxXGEICV
r9mW/6TnppkEsG71fvDgwdIll1520W+89CUvGF61alW02C8Wu0JPd2+YGB/znwsAADItl8uFdRs2
hb6+gZrHqtVKuP++ex/4w9f+tz+/bcsd4ykOl6bwb+bMvnH/xykBwMqWpshPKvqTrpOK/oZLA4YQ
wu7du2evv2Hzz//LS170wqHhkaGaEKCrK3R1dYeJibFG7w0AAI5b69ZvCv39gzXbq9VqePDB7bte
/4Y3/NkVV159KMWhGnXxpjmz3+yQYgHACiUAWNmOffFaKfZDpOBv1EFQLySYZ/v27VO333HXJS96
4QteMjg83J+LPL2ruzt0dXWHyck0YSYAABw/jp357x+IKf5DNex46P59b3jjW9588cU/35/icElL
/IWYMCBNcZ92SAArlABg5YuuChCaDATm3o7OCZF2+cAaW7dundh6z9ZLfuXMF/zq4NBQX1wI0N3T
EyYnhAAAAGRDLpcLa5PO/Idq2LXjoUP//R1//ZYf//jHu1McLq7wT+oCiCvuWx0SwAomADh+LKQL
YO7tNEV/wy6AEEK48867xnfv2HX583/5eS8dGBzsju7S1dUdenr7wuTEuCUCAQA4ruVyubB+4wmx
Y/5DCGHfnl3j737Pe976rW99+4EUh0sq/OuFAdHivtzCkAA/2lc4AcDxp9Wz/80EAdF9E918662j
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
BaiLAAAAAElFTkSuQmCC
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
