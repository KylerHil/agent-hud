import Foundation
import Observation

/// User preferences, persisted in UserDefaults.
@Observable
final class AppSettings {
    private let defaults = UserDefaults.standard

    var opacity: Double { didSet { defaults.set(opacity, forKey: "opacity") } }
    var collapsed: Bool { didSet { defaults.set(collapsed, forKey: "collapsed") } }
    var panelVisible: Bool { didSet { defaults.set(panelVisible, forKey: "panelVisible") } }
    var showIdle: Bool { didSet { defaults.set(showIdle, forKey: "showIdle") } }
    var pulse: Bool { didSet { defaults.set(pulse, forKey: "pulse") } }
    var staleMinutes: Double { didSet { defaults.set(staleMinutes, forKey: "staleMinutes") } }
    var endedRetentionMinutes: Double { didSet { defaults.set(endedRetentionMinutes, forKey: "endedRetentionMinutes") } }
    var notifyNeedsInput: Bool { didSet { defaults.set(notifyNeedsInput, forKey: "notifyNeedsInput") } }
    var notifyFinished: Bool { didSet { defaults.set(notifyFinished, forKey: "notifyFinished") } }
    var playSound: Bool { didSet { defaults.set(playSound, forKey: "playSound") } }
    /// 0 = never re-remind.
    var remindMinutes: Double { didSet { defaults.set(remindMinutes, forKey: "remindMinutes") } }
    var trackProcesses: Bool { didSet { defaults.set(trackProcesses, forKey: "trackProcesses") } }
    var watchClaudeDesktop: Bool { didSet { defaults.set(watchClaudeDesktop, forKey: "watchClaudeDesktop") } }
    var watchChatGPT: Bool { didSet { defaults.set(watchChatGPT, forKey: "watchChatGPT") } }
    /// Experimental: ordinary chats in Claude and ChatGPT, through Accessibility.
    var watchChats: Bool { didSet { defaults.set(watchChats, forKey: "watchChats") } }
    /// Coordinator replies to Claude in VS Code: press Return in the editor after typing the reply in.
    var editorAutoSend: Bool { didSet { defaults.set(editorAutoSend, forKey: "editorAutoSend") } }
    var hotkeysEnabled: Bool { didSet { defaults.set(hotkeysEnabled, forKey: "hotkeysEnabled") } }
    /// One row per project instead of one per session.
    var groupByProject: Bool { didSet { defaults.set(groupByProject, forKey: "groupByProject") } }
    var checkForUpdates: Bool { didSet { defaults.set(checkForUpdates, forKey: "checkForUpdates") } }
    var installUpdatesAutomatically: Bool {
        didSet { defaults.set(installUpdatesAutomatically, forKey: "installUpdatesAutomatically") }
    }
    var lastUpdateCheck: Double { didSet { defaults.set(lastUpdateCheck, forKey: "lastUpdateCheck") } }
    var findShortcut: Shortcut { didSet { save(findShortcut, "findShortcut") } }
    var panelShortcut: Shortcut { didSet { save(panelShortcut, "panelShortcut") } }
    var collapseShortcut: Shortcut { didSet { save(collapseShortcut, "collapseShortcut") } }
    var coordinatorShortcut: Shortcut { didSet { save(coordinatorShortcut, "coordinatorShortcut") } }
    /// How much the menu bar pill says while the panel is collapsed to it.
    var pillDetail: PillDetail { didSet { defaults.set(pillDetail.rawValue, forKey: "pillDetail") } }
    /// Notifications are paused until this time (seconds since 1970; 0 = not paused).
    var pausedUntil: Double { didSet { defaults.set(pausedUntil, forKey: "pausedUntil") } }
    /// History: silences longer than this between transcript events don't count as active time.
    var idleGapMinutes: Double { didSet { defaults.set(idleGapMinutes, forKey: "idleGapMinutes") } }
    var dashboardRange: String { didSet { defaults.set(dashboardRange, forKey: "dashboardRange") } }
    /// Finish notifications only for turns at least this long (0 = every turn).
    var finishedMinMinutes: Double { didSet { defaults.set(finishedMinMinutes, forKey: "finishedMinMinutes") } }
    var showContextGauge: Bool { didSet { defaults.set(showContextGauge, forKey: "showContextGauge") } }
    /// Claude's context window in tokens; 0 = work it out (200K, or 1M once a session has used more than 200K).
    var claudeContextWindow: Int { didSet { defaults.set(claudeContextWindow, forKey: "claudeContextWindow") } }
    /// Where the palette starts new sessions (`Launcher.Host`).
    var launchHost: String { didSet { defaults.set(launchHost, forKey: "launchHost") } }
    /// The list's Simple / Detailed switch: Detailed adds each session's agent, app and latest line.
    var homeDetailed: Bool { didSet { defaults.set(homeDetailed, forKey: "homeDetailed") } }
    /// Which kinds of session the panel, menu bar and notifications show.
    var showTerminalSessions: Bool { didSet { defaults.set(showTerminalSessions, forKey: "showTerminalSessions") } }
    var showTmuxSessions: Bool { didSet { defaults.set(showTmuxSessions, forKey: "showTmuxSessions") } }
    var showEditorSessions: Bool { didSet { defaults.set(showEditorSessions, forKey: "showEditorSessions") } }
    var showAppSessions: Bool { didSet { defaults.set(showAppSessions, forKey: "showAppSessions") } }
    /// Allowlist suggestions you turned down ("<root>|<rule>").
    var dismissedSuggestions: Set<String> {
        didSet { defaults.set(Array(dismissedSuggestions).sorted(), forKey: "dismissedSuggestions") }
    }
    /// Editor window folder names in AeroSpace's tree order, from the last "Sync Dot Order". Empty: urgency order.
    var dotOrder: [String] { didSet { defaults.set(dotOrder, forKey: "dotOrder") } }
    /// A small creature per session along the bottom of the screen. Off until turned on in the Menu; independent
    /// of whether the panel is shown.
    var deskPets: Bool { didSet { defaults.set(deskPets, forKey: "deskPets") } }
    /// The display pets live on, by name ("" = the main screen, with the menu bar).
    var deskPetsScreen: String { didSet { defaults.set(deskPetsScreen, forKey: "deskPetsScreen") } }
    /// 0 Small … 3 Extra Large (`DeskPetsController.sizes`).
    var deskPetsSize: Int { didSet { defaults.set(deskPetsSize, forKey: "deskPetsSize") } }
    /// `DeskPetLook` raw value: blob, pixel, wisp, bot.
    var deskPetsLook: String { didSet { defaults.set(deskPetsLook, forKey: "deskPetsLook") } }
    /// "right": the right part of the screen; "wide": the whole width.
    var deskPetsRoam: String { didSet { defaults.set(deskPetsRoam, forKey: "deskPetsRoam") } }
    /// `DeskPetWorld.PointerMode` raw value: fade, aside, duck.
    var deskPetsPointer: String { didSet { defaults.set(deskPetsPointer, forKey: "deskPetsPointer") } }
    /// Color each pet by its project (a collar keeps the agent color) instead of by agent.
    var deskPetsProjectColors: Bool { didSet { defaults.set(deskPetsProjectColors, forKey: "deskPetsProjectColors") } }
    /// A small name under every pet.
    var deskPetsNameTags: Bool { didSet { defaults.set(deskPetsNameTags, forKey: "deskPetsNameTags") } }
    var deskPetsDoing: Bool { didSet { defaults.set(deskPetsDoing, forKey: "deskPetsDoing") } }
    /// Running subagents follow their pet as little ones.
    var deskPetsSubagents: Bool { didSet { defaults.set(deskPetsSubagents, forKey: "deskPetsSubagents") } }
    /// Idle pets sleep together in one heap.
    var deskPetsNapPile: Bool { didSet { defaults.set(deskPetsNapPile, forKey: "deskPetsNapPile") } }

    init() {
        defaults.register(defaults: [
            "opacity": 0.95, "collapsed": false, "panelVisible": true, "showIdle": true, "pulse": true,
            "staleMinutes": 15.0, "endedRetentionMinutes": 3.0,
            "notifyNeedsInput": true, "notifyFinished": false, "playSound": true, "remindMinutes": 0.0,
            "trackProcesses": true, "watchClaudeDesktop": true, "watchChatGPT": true,
            "watchChats": false, "hotkeysEnabled": true, "pausedUntil": 0.0, "idleGapMinutes": 10.0,
            "dashboardRange": "today", "checkForUpdates": true, "groupByProject": false, "installUpdatesAutomatically": true,
            "lastUpdateCheck": 0.0, "finishedMinMinutes": 2.0, "showContextGauge": true, "claudeContextWindow": 0,
            "launchHost": "automatic", "showTerminalSessions": true, "showTmuxSessions": true,
            "showEditorSessions": true, "showAppSessions": true, "homeDetailed": false, "deskPets": false, "deskPetsScreen": "", "deskPetsSize": 0,
            "deskPetsLook": "blob", "deskPetsRoam": "right", "deskPetsPointer": "fade", "deskPetsProjectColors": false,
            "deskPetsNameTags": false, "deskPetsDoing": true, "deskPetsSubagents": true, "deskPetsNapPile": true,
        ])
        opacity = defaults.double(forKey: "opacity")
        collapsed = defaults.bool(forKey: "collapsed")
        panelVisible = defaults.bool(forKey: "panelVisible")
        showIdle = defaults.bool(forKey: "showIdle")
        pulse = defaults.bool(forKey: "pulse")
        staleMinutes = defaults.double(forKey: "staleMinutes")
        endedRetentionMinutes = defaults.double(forKey: "endedRetentionMinutes")
        notifyNeedsInput = defaults.bool(forKey: "notifyNeedsInput")
        notifyFinished = defaults.bool(forKey: "notifyFinished")
        playSound = defaults.bool(forKey: "playSound")
        remindMinutes = defaults.double(forKey: "remindMinutes")
        trackProcesses = defaults.bool(forKey: "trackProcesses")
        watchClaudeDesktop = defaults.bool(forKey: "watchClaudeDesktop")
        watchChatGPT = defaults.bool(forKey: "watchChatGPT")
        watchChats = defaults.bool(forKey: "watchChats")
        editorAutoSend = defaults.bool(forKey: "editorAutoSend")
        hotkeysEnabled = defaults.bool(forKey: "hotkeysEnabled")
        groupByProject = defaults.bool(forKey: "groupByProject")
        checkForUpdates = defaults.bool(forKey: "checkForUpdates")
        installUpdatesAutomatically = defaults.bool(forKey: "installUpdatesAutomatically")
        lastUpdateCheck = defaults.double(forKey: "lastUpdateCheck")
        findShortcut = Self.load(defaults, "findShortcut") ?? .findDefault
        panelShortcut = Self.load(defaults, "panelShortcut") ?? .panelDefault
        collapseShortcut = Self.load(defaults, "collapseShortcut") ?? .collapseDefault
        coordinatorShortcut = Self.load(defaults, "coordinatorShortcut") ?? .coordinatorDefault
        pillDetail = defaults.string(forKey: "pillDetail").flatMap(PillDetail.init(rawValue:)) ?? .icon
        pausedUntil = defaults.double(forKey: "pausedUntil")
        idleGapMinutes = defaults.double(forKey: "idleGapMinutes")
        dashboardRange = defaults.string(forKey: "dashboardRange") ?? "today"
        finishedMinMinutes = defaults.double(forKey: "finishedMinMinutes")
        showContextGauge = defaults.bool(forKey: "showContextGauge")
        claudeContextWindow = defaults.integer(forKey: "claudeContextWindow")
        launchHost = defaults.string(forKey: "launchHost") ?? "automatic"
        homeDetailed = defaults.bool(forKey: "homeDetailed")
        showTerminalSessions = defaults.bool(forKey: "showTerminalSessions")
        showTmuxSessions = defaults.bool(forKey: "showTmuxSessions")
        showEditorSessions = defaults.bool(forKey: "showEditorSessions")
        showAppSessions = defaults.bool(forKey: "showAppSessions")
        dismissedSuggestions = Set(defaults.stringArray(forKey: "dismissedSuggestions") ?? [])
        dotOrder = defaults.stringArray(forKey: "dotOrder") ?? []
        deskPets = defaults.bool(forKey: "deskPets")
        deskPetsScreen = defaults.string(forKey: "deskPetsScreen") ?? ""
        deskPetsSize = defaults.integer(forKey: "deskPetsSize")
        deskPetsLook = defaults.string(forKey: "deskPetsLook") ?? "blob"
        deskPetsRoam = defaults.string(forKey: "deskPetsRoam") ?? "right"
        deskPetsPointer = defaults.string(forKey: "deskPetsPointer") ?? "fade"
        deskPetsProjectColors = defaults.bool(forKey: "deskPetsProjectColors")
        deskPetsNameTags = defaults.bool(forKey: "deskPetsNameTags")
        deskPetsDoing = defaults.bool(forKey: "deskPetsDoing")
        deskPetsSubagents = defaults.bool(forKey: "deskPetsSubagents")
        deskPetsNapPile = defaults.bool(forKey: "deskPetsNapPile")
    }

    var staleAfter: TimeInterval { staleMinutes * 60 }
    var endedRetention: TimeInterval { endedRetentionMinutes * 60 }
    private func save(_ s: Shortcut, _ key: String) { defaults.set(try? JSONEncoder().encode(s), forKey: key) }

    private static func load(_ d: UserDefaults, _ key: String) -> Shortcut? {
        d.data(forKey: key).flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
    }

    /// Collapsed and not hidden: the panel lives in the menu bar as the pill.
    var inPillMode: Bool { collapsed && panelVisible }

    var notificationsPaused: Bool { pausedUntil > Date().timeIntervalSince1970 }
}

/// The menu bar pill: who and what (full), who (compact), or a capsule colored by the most urgent state (icon).
enum PillDetail: String, CaseIterable {
    case full, compact, icon

    var label: String {
        switch self {
        case .full: "Full"
        case .compact: "Compact"
        case .icon: "Icon only"
        }
    }
}
