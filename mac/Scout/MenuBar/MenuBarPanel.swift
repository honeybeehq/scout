import ScoutCore
import SwiftUI

struct MenuBarPanelState {
    struct RecentTask: Identifiable {
        let id: String
        let title: String
        let state: SnippetCard.State
        var linear: String? = nil
    }

    struct WalkthroughSummary {
        let title: String
        let summary: String
        let transcriptProblem: String?
        var inBasket = false
    }

    struct UnsentSummary: Identifiable {
        let id: String
        let title: String
        let target: String
        let reason: String
        var needsFinalize = false
    }

    var collecting = false
    var basketCount = 0
    var basketProblem: String?
    var isScouting = false
    var shortcut = "⌃⌥S"
    var breakShortcut = "⌃⌥B"
    var noteShortcut = KeyShortcut.writtenMode.label
    var noteShortcutTaken = false
    var dogfoodShortcut: String? = KeyShortcut.dogfood.label
    var basketShortcut: String? = KeyShortcut.reviewBasket.label
    var noteDraft: String?
    var recent: [RecentTask] = []
    var lastSessionSaveFailed = false
    var lastWalkthrough: WalkthroughSummary?
    var walkthroughProblem: String?
    var unsent: [UnsentSummary] = []
    var drops = DropTally()
    var dropsExpanded = false
    var hive: Integrations.HiveStatus = .checking
    var apiaryRunning = false
    var sdkApps: [String] = []
    var setupComplete = true
    var version = "1.0.0 (1)"
    var canCheckForUpdates = true
    var updatesUnavailable: String?
    var update: Updates.Available?
    var hasDebugData = false
    var parakeetOffer: String?
}

extension MenuBarPanelState.RecentTask {
    init(_ card: SnippetCard) {
        self.init(id: card.id, title: card.title, state: card.state, linear: card.state.isFinished ? card.linearReceipt?.sentText : nil)
    }
}

struct MenuBarPanelActions {
    var toggleScouting: () -> Void = {}
    var setCollecting: (Bool) -> Void = { _ in }
    var sendBasket: () -> Void = {}
    var emptyBasket: () -> Void = {}
    var writeNote: () -> Void = {}
    var changeNoteShortcut: () -> Void = {}
    var splitIntoTasks: () -> Void = {}
    var openReview: () -> Void = {}
    var sendWalkthrough: () -> Void = {}
    var copyWalkthrough: () -> Void = {}
    var revealWalkthrough: () -> Void = {}
    var resendUnsent: (String) -> Void = { _ in }
    var retryFinalize: (String) -> Void = { _ in }
    var revealUnsent: (String) -> Void = { _ in }
    var dismissUnsent: (String) -> Void = { _ in }
    var revealDebugData: () -> Void = {}
    var optimiseWalkthrough: () -> Void = {}
    var openSetup: () -> Void = {}
    var openSettings: () -> Void = {}
    var checkForUpdates: () -> Void = {}
    var showUpdate: () -> Void = {}
    var quit: () -> Void = {}
    var setUpParakeet: () -> Void = {}
    var dismissParakeetOffer: () -> Void = {}
}

struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    var dropsExpanded = false
    @State private var offerShownAt: Date?

    var body: some View {
        @Bindable var preferences = model.preferences
        MenuBarPanelContent(state: state, segmentation: $preferences.segmentation, actions: actions)
            .scaledToUISize()
            .task { await model.integrations.refresh() }
            .onAppear { offerShownAt = state.parakeetOffer == nil ? nil : .now }
            .onDisappear {
                if let shown = offerShownAt, Date().timeIntervalSince(shown) > 1 { model.parakeetOffer.close() }
                offerShownAt = nil
            }
            .task {
                while !Task.isCancelled {
                    await model.refreshDrops()
                    try? await Task.sleep(for: .seconds(10))
                }
            }
    }

    private var state: MenuBarPanelState {
        MenuBarPanelState(
            collecting: model.basket.isOn,
            basketCount: model.basket.count + model.basketFinishing.count,
            basketProblem: model.basket.saveProblem ?? model.basket.items.compactMap(\.problem).first.map { "Not delivered last time: \($0)" },
            isScouting: model.isScouting,
            shortcut: model.shortcut.symbols.joined(),
            breakShortcut: model.breakShortcut.symbols.joined(),
            noteShortcut: model.notes.shortcut.label,
            noteShortcutTaken: model.notes.isShortcutTaken,
            dogfoodShortcut: model.slotHotkeys.flatMap { $0.isLive(.dogfood) ? $0.shortcut(.dogfood).label : nil },
            basketShortcut: model.slotHotkeys.flatMap { $0.isLive(.basket) ? $0.shortcut(.basket).label : nil },
            noteDraft: model.notes.waitingDraft.map { draft in
                let text = draft.trimmed
                guard text.isEmpty else { return WalkthroughText.truncated(text, to: 48) }
                return "\(draft.captures.count) \(draft.captures.count == 1 ? "capture" : "captures")"
            },
            recent: model.dispatcher.cards.suffix(5).reversed().map(MenuBarPanelState.RecentTask.init),
            lastSessionSaveFailed: model.review?.saveError != nil,
            lastWalkthrough: model.lastWalkthrough.map { finished in Self.summary(finished, waiting: model.basket.items.contains { $0.id == finished.walkthrough.id }, sent: model.basketSent[finished.walkthrough.id]) },
            walkthroughProblem: model.walkthroughProblem,
            unsent: model.unsent.map { .init(id: $0.id, title: $0.title, target: $0.target, reason: $0.reason, needsFinalize: $0.needsFinalize == true) },
            drops: model.drops.tally,
            dropsExpanded: dropsExpanded,
            hive: model.integrations.hive,
            apiaryRunning: model.integrations.apiary == .running,
            sdkApps: model.bridge.clients.filter { $0.hello != nil }.map(\.name),
            setupComplete: model.onboarding.isComplete,
            version: model.updates.version,
            canCheckForUpdates: model.updates.canCheckNow,
            updatesUnavailable: model.updates.unavailableReason,
            update: model.updates.available,
            hasDebugData: model.canRevealDebugData,
            parakeetOffer: model.parakeetOffer.isShown(engine: model.preferences.transcriptionEngine, parakeetInstalled: model.parakeetModels.isInstalled, isScouting: model.isScouting)
                ? "On device, about \(ModelSnapshot.roundedMegabytes(model.parakeetModels.downloadBytes)) MB. Nothing downloads until you set it up."
                : nil
        )
    }

    private var actions: MenuBarPanelActions {
        MenuBarPanelActions(
            toggleScouting: { model.toggleScouting() },
            setCollecting: { model.basket.isOn = $0 },
            sendBasket: { model.openBasket() },
            emptyBasket: { model.emptyBasket() },
            writeNote: { model.notes.openCard() },
            changeNoteShortcut: {
                model.requestedSettingsPane = .general
                model.openSettingsWindow?()
            },
            splitIntoTasks: { model.startSplitTasks() },
            openReview: { model.openLatestReview() },
            sendWalkthrough: { model.sendLastWalkthrough() },
            copyWalkthrough: { model.copyLastWalkthrough() },
            revealWalkthrough: { model.revealLastWalkthrough() },
            resendUnsent: { id in if let item = model.unsent.first(where: { $0.id == id }) { model.resend(item) } },
            retryFinalize: { id in if let item = model.unsent.first(where: { $0.id == id }) { model.retryFinalize(item) } },
            revealUnsent: { id in if let item = model.unsent.first(where: { $0.id == id }) { model.revealUnsent(item) } },
            dismissUnsent: { id in if let item = model.unsent.first(where: { $0.id == id }) { model.dismissUnsent(item) } },
            revealDebugData: { model.revealDebugData() },
            optimiseWalkthrough: { model.optimiseLastWalkthrough() },
            openSetup: {
                model.onboarding.restart()
                model.openOnboarding?()
            },
            openSettings: { model.openSettingsWindow?() },
            checkForUpdates: { model.updates.check() },
            showUpdate: { model.updates.showAvailable() },
            quit: { NSApp.terminate(nil) },
            setUpParakeet: {
                model.parakeetOffer.close()
                model.openVoiceSettings()
            },
            dismissParakeetOffer: { model.parakeetOffer.close() }
        )
    }

    private static func summary(_ finished: FinishedWalkthrough, waiting: Bool, sent: String?) -> MenuBarPanelState.WalkthroughSummary {
        let value = finished.walkthrough
        let asks = value.asks.items.count
        let state = waiting ? "waiting in the basket" : sent.map { "sent to \($0) with the basket" }
        return .init(
            title: value.title ?? "Walkthrough",
            summary: [WalkthroughText.clock(value.duration), "\(asks) \(asks == 1 ? "ask" : "asks")", state].compactMap { $0 }.joined(separator: " · "),
            transcriptProblem: value.transcript.failure.map { "\(TranscriptProblem.title($0)): no transcript" }
                ?? (value.transcript.isIncomplete ? "\(TranscriptProblem.gapsTitle(value.transcript.events ?? [])): words may be missing" : nil),
            inBasket: waiting
        )
    }
}

struct MenuBarPanelContent: View {
    let state: MenuBarPanelState
    @Binding var segmentation: Segmentation
    let actions: MenuBarPanelActions
    @State private var dropsExpanded: Bool

    init(state: MenuBarPanelState, segmentation: Binding<Segmentation>, actions: MenuBarPanelActions) {
        self.state = state
        _segmentation = segmentation
        self.actions = actions
        _dropsExpanded = State(initialValue: state.dropsExpanded)
    }

    private static let edge: CGFloat = 16
    private static let quietInset: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 14)
            recordGroup
                .padding(.bottom, 14)
            if let offer = state.parakeetOffer {
                ParakeetOfferCard(detail: offer, actions: actions)
                    .padding(.bottom, 14)
            }
            if state.basketCount > 0 {
                divider
                basketGroup
                    .padding(.vertical, 14)
            }
            divider
            recentGroup
                .padding(.vertical, 14)
            divider
            footer
                .padding(.top, 14)
        }
        .padding(Self.edge)
        .frame(width: 336)
        .background(Palette.canvas)
    }

    private var divider: some View {
        Rectangle().fill(Palette.hairline).frame(height: 1)
    }

    private var header: some View {
        HStack(spacing: 8) {
            ScoutMark(level: 3, pulsing: state.isScouting)
                .frame(width: 18, height: 18)
                .padding(.leading, -4)
            Text("Scout").font(.system(size: 15, weight: .heavy))
            Spacer()
            HStack(spacing: 6) {
                StatusDot(tone: state.isScouting ? .active : .positive)
                Text(state.isScouting ? "Recording" : "Ready")
                    .font(Typography.caption)
                    .foregroundStyle(state.isScouting ? Palette.accentText : Palette.textSecondary)
            }
        }
    }

    private var recordGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: actions.toggleScouting) {
                HStack(spacing: 8) {
                    Image(systemName: state.isScouting ? "stop.fill" : "record.circle.fill")
                    Text(state.isScouting ? "Finish scouting" : "Start scouting")
                    Spacer()
                    KeyHint(state.shortcut, emphasized: true)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(RecordButtonStyle(finishing: state.isScouting))

            HStack(spacing: 8) {
                Button("Record as tasks", action: actions.splitIntoTasks)
                    .buttonStyle(SecondaryButtonStyle())
                    .fixedSize()
                    .disabled(state.isScouting)
                    .help("Record, and Scout turns what you say into separate tasks for agents.")
                Spacer(minLength: 4)
                HStack(spacing: 6) {
                    Text("New task")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textTertiary)
                        .fixedSize()
                    ChoiceMenu(options: Segmentation.allCases, selection: $segmentation) { mode in
                        mode == .automatic ? "Auto" : "On \(state.breakShortcut)"
                    }
                }
                .disabled(state.isScouting)
                .opacity(state.isScouting ? 0.55 : 1)
                .help(segmentation.explanation)
            }

            HStack(spacing: 8) {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 14)
                Text("Dogfood mode")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
                Spacer(minLength: 4)
                if let shortcut = state.dogfoodShortcut { KeyHint(shortcut) }
                Toggle("", isOn: Binding(get: { state.collecting }, set: actions.setCollecting))
                    .toggleStyle(SignalToggleStyle())
                    .labelsHidden()
                    .accessibilityLabel("Dogfood mode")
            }
            .help("Every capture goes straight into the basket, with no destination sheet. Send them together from here.")
            Button(action: actions.writeNote) {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.pencil")
                    Text(state.noteDraft == nil ? "Write a note" : "Continue note")
                        .fixedSize()
                    if let draft = state.noteDraft {
                        Text(draft)
                            .foregroundStyle(Palette.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    KeyHint(state.noteShortcut)
                        .opacity(state.noteShortcutTaken ? 0.4 : 1)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle())
            .help("Point at something, type a note and send it to an agent.")

            if state.noteShortcutTaken {
                HStack(spacing: 6) {
                    StatusDot(tone: .caution, size: 5)
                    Text("\(state.noteShortcut) is taken by another app.")
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Change…", action: actions.changeNoteShortcut)
                        .buttonStyle(QuietButtonStyle())
                        .padding(.trailing, -Self.quietInset)
                }
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
            }

            if let problem = state.walkthroughProblem, state.lastWalkthrough == nil {
                HStack(spacing: 6) {
                    StatusDot(tone: .caution, size: 5)
                    Text(problem)
                }
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private var basketGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Basket").eyebrowStyle(Palette.textTertiary)
                    .fixedSize()
                Text("\(state.basketCount)")
                    .font(Typography.numeric)
                    .foregroundStyle(Palette.textSecondary)
                    .contentTransition(.numericText())
                Spacer(minLength: 8)
                Button("Empty", action: actions.emptyBasket)
                    .buttonStyle(QuietButtonStyle())
                    .background { ScreenProbeAnchor(id: "menu-empty") }
                    .disabled(state.basketCount == 0)
                    .help("Empty the basket. Undo brings it back")
                Button(action: actions.sendBasket) {
                    HStack(spacing: 8) {
                        Text("Review & send…")
                        if let shortcut = state.basketShortcut { KeyHint(shortcut) }
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                .fixedSize()
                .disabled(state.isScouting)
                .help("Sort the basket by destination, check it and send one message per destination.")
            }
            if let problem = state.basketProblem {
                HStack(spacing: 6) {
                    StatusDot(tone: .caution, size: 5)
                    Text(problem).lineLimit(2)
                }
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private var recentGroup: some View {
        VStack(alignment: .leading, spacing: 8) {
            if state.drops.dropped > 0 {
                VStack(alignment: .leading, spacing: 2) {
                    ViewThatFits(in: .horizontal) {
                        recentHeader(tally: true)
                        VStack(alignment: .leading, spacing: 2) {
                            recentHeader(tally: false)
                            DropTallyLabel(tally: state.drops, expanded: $dropsExpanded)
                        }
                    }
                    if dropsExpanded, let line = state.drops.untrackedLine {
                        Text(line)
                            .font(Typography.caption)
                            .foregroundStyle(Palette.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(.opacity)
                    }
                }
                .animation(Motion.snappy, value: dropsExpanded)
            } else {
                recentHeader(tally: false)
            }

            ForEach(state.unsent) { item in
                UnsentRow(item: item, isScouting: state.isScouting, actions: actions)
            }
            if let walkthrough = state.lastWalkthrough {
                LastWalkthroughRow(walkthrough: walkthrough, isScouting: state.isScouting, actions: actions)
            }
            if state.lastSessionSaveFailed {
                HStack(spacing: 6) {
                    StatusDot(tone: .negative, size: 5)
                    Text("Couldn't save the last session")
                }
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
            }
            if state.recent.isEmpty {
                if state.lastWalkthrough == nil, state.unsent.isEmpty, state.drops.dropped == 0 {
                    Text("Nothing yet. Start scouting and talk through what you see.")
                        .font(Typography.callout)
                        .foregroundStyle(Palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(state.recent) { task in
                        RecentTaskRow(task: task)
                    }
                }
            }
            if state.hasDebugData, !state.isScouting {
                Button(action: actions.revealDebugData) {
                    HStack(spacing: 6) {
                        Image(systemName: "ladybug")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Reveal debug data")
                    }
                }
                .buttonStyle(QuietButtonStyle())
                .padding(.horizontal, -Self.quietInset)
                .help("Open the last recording's debug folder in Finder")
            }
        }
    }

    private func recentHeader(tally: Bool) -> some View {
        HStack(spacing: 8) {
            Text("Recent").eyebrowStyle(Palette.textTertiary)
                .fixedSize()
            if tally {
                DropTallyLabel(tally: state.drops, expanded: $dropsExpanded)
                    .padding(.leading, 2)
            }
            Spacer(minLength: 8)
            Button(action: actions.openReview) {
                HStack(spacing: 3) {
                    Text("Review")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                }
            }
            .buttonStyle(QuietButtonStyle())
            .fixedSize()
            .padding(.trailing, -Self.quietInset)
        }
        .frame(height: 20)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            connections
            HStack(spacing: 8) {
                if let update = state.update {
                    Button(action: actions.showUpdate) {
                        HStack(spacing: 6) {
                            StatusDot(tone: .positive)
                            Text(update.title)
                                .foregroundStyle(state.isScouting ? Palette.textQuaternary : Palette.text)
                            Text(update.version)
                                .font(Typography.caption)
                                .monospacedDigit()
                                .foregroundStyle(Palette.textTertiary)
                        }
                    }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(state.isScouting)
                    .help(state.isScouting ? "Available when this recording ends." : "See what's new and install it.")
                } else {
                    Button("Check for Updates…", action: actions.checkForUpdates)
                        .buttonStyle(QuietButtonStyle())
                        .disabled(!state.canCheckForUpdates)
                        .help(state.updatesUnavailable ?? "See if a newer Scout is available.")
                }
                Spacer(minLength: 4)
                Text("Version \(state.version)")
                    .font(Typography.caption)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .padding(.trailing, Self.quietInset)
            }
            .padding(.horizontal, -Self.quietInset)
            HStack(spacing: 2) {
                Button(state.setupComplete ? "Setup guide" : "Finish setup", action: actions.openSetup)
                    .buttonStyle(QuietButtonStyle())
                Button("Settings", action: actions.openSettings)
                    .buttonStyle(QuietButtonStyle())
                Spacer()
                Button(action: actions.quit) {
                    HStack(spacing: 6) {
                        Text("Quit")
                        KeyHint("⌘Q")
                    }
                }
                .buttonStyle(QuietButtonStyle())
                .keyboardShortcut("q")
            }
            .padding(.horizontal, -Self.quietInset)
        }
    }

    private var connections: some View {
        HStack(spacing: 14) {
            switch state.hive {
            case .connected(let count): Connection(tone: .positive, name: "hive", detail: count == 1 ? "1 session" : "\(count) sessions")
            case .checking: Connection(tone: .caution, name: "hive", detail: "checking")
            case .unreachable: Connection(tone: .negative, name: "hive", detail: "not responding")
            case .missing: Connection(tone: .neutral, name: "hive", detail: "not installed")
            }
            if state.apiaryRunning {
                Connection(tone: .positive, name: "Apiary", detail: nil)
            }
            if !state.sdkApps.isEmpty {
                Connection(tone: .positive, name: state.sdkApps.count == 1 ? state.sdkApps[0] : "\(state.sdkApps.count) apps", detail: "SDK")
                    .help(state.sdkApps.joined(separator: ", "))
            }
        }
        .frame(height: 20)
    }
}

private struct Connection: View {
    let tone: Tone
    let name: String
    let detail: String?

    var body: some View {
        HStack(spacing: 6) {
            StatusDot(tone: tone)
            HStack(spacing: 4) {
                Text(name).foregroundStyle(Palette.textSecondary)
                if let detail {
                    Text(detail).foregroundStyle(tone == .negative ? Palette.negative : Palette.textTertiary)
                }
            }
            .lineLimit(1)
        }
        .font(Typography.caption)
        .accessibilityElement(children: .combine)
    }
}

private struct DropTallyLabel: View {
    let tally: DropTally
    @Binding var expanded: Bool

    var body: some View {
        if tally.untrackedLine != nil {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 4) {
                    line
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Palette.textTertiary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(tally.explanation)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tally.explanation)
            .accessibilityHint(expanded ? "Hides the drops that can't be tracked" : "Shows the drops that can't be tracked")
            .accessibilityAddTraits(.isButton)
        } else {
            line
                .help(tally.explanation)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tally.explanation)
        }
    }

    private var line: some View {
        HStack(spacing: 4) {
            if tally.isDone {
                Image(systemName: "checkmark")
                    .font(.system(size: 8.5, weight: .heavy))
                    .foregroundStyle(Palette.positive)
            }
            Text(tally.summary)
                .foregroundStyle(Palette.textSecondary)
            if let detail = tally.detail {
                Text(detail)
                    .foregroundStyle(Palette.textTertiary)
            }
        }
        .font(Typography.caption)
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .contentTransition(.numericText())
        .animation(Motion.snappy, value: tally)
    }
}

private struct RecordButtonStyle: ButtonStyle {
    let finishing: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .bold))
            .foregroundStyle(finishing ? Palette.onInk : Palette.onAccent)
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(finishing ? Palette.ink : Palette.accent, in: .rect(cornerRadius: Radius.control, style: .continuous))
            .brightness(configuration.isPressed ? -0.08 : 0)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
            .contentShape(.rect(cornerRadius: Radius.control))
    }
}

private struct RecentTaskRow: View {
    let task: MenuBarPanelState.RecentTask

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            marker
                .frame(width: 12)
            if task.state.isFinished {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(task.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(label)
                        .font(Typography.caption)
                        .foregroundStyle(Palette.positive)
                        .fixedSize()
                }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(task.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(label)
                        .font(Typography.caption)
                        .foregroundStyle(tone == .neutral ? Palette.textSecondary : tone.color)
                }
            }
        }
        .padding(.vertical, 3)
        .help(task.title)
    }

    @ViewBuilder
    private var marker: some View {
        if task.state.isFinished {
            Image(systemName: "checkmark")
                .font(.system(size: 9.5, weight: .heavy))
                .foregroundStyle(Palette.positive)
                .accessibilityLabel("Sent")
        } else if case .sending = task.state {
            SendingMark()
        } else if case .countdown = task.state {
            SendingMark()
        } else {
            StatusDot(tone: tone)
        }
    }

    private var tone: Tone {
        switch task.state {
        case .needsDestination: .caution
        case .countdown, .sending: .neutral
        case .sent: .positive
        case .failed: .negative
        case .withdrawn, .held, .preparing: .neutral
        }
    }

    private var label: String {
        switch task.state {
        case .needsDestination: "Needs a destination"
        case .countdown, .sending: "Sending"
        case .sent: task.linear ?? "Sent"
        case .failed: "Failed"
        case .withdrawn: "Withdrawn"
        case .held: "Held"
        case .preparing: "Preparing"
        }
    }
}

private struct LastWalkthroughRow: View {
    let walkthrough: MenuBarPanelState.WalkthroughSummary
    let isScouting: Bool
    let actions: MenuBarPanelActions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "doc.on.clipboard")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Palette.textSecondary)
                .frame(width: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(walkthrough.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(walkthrough.summary)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                if let problem = walkthrough.transcriptProblem {
                    HStack(spacing: 5) {
                        StatusDot(tone: .caution, size: 5)
                        Text(problem)
                    }
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
                }
                HStack(spacing: 4) {
                    Button(walkthrough.inBasket ? "Review basket…" : "Send…", action: actions.sendWalkthrough)
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(isScouting)
                    if !walkthrough.inBasket {
                        Button("Optimise…", action: actions.optimiseWalkthrough)
                            .buttonStyle(QuietButtonStyle())
                            .disabled(isScouting)
                            .help("Open the asks as tasks and let Claude suggest merges, splits and titles. Sends the transcript and frames to Claude, never the video.")
                    }
                    Button("Copy", action: actions.copyWalkthrough)
                        .buttonStyle(QuietButtonStyle())
                    ViewThatFits(in: .horizontal) {
                        Button("Show in Finder", action: actions.revealWalkthrough)
                            .buttonStyle(QuietButtonStyle())
                            .fixedSize()
                        Button(action: actions.revealWalkthrough) {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(QuietButtonStyle())
                        .help("Show in Finder")
                        .accessibilityLabel("Show in Finder")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            }
        }
    }
}

private struct UnsentRow: View {
    let item: MenuBarPanelState.UnsentSummary
    let isScouting: Bool
    let actions: MenuBarPanelActions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StatusDot(tone: .negative, size: 6)
                .frame(width: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(item.target.isEmpty ? "Not sent" : "Not delivered to \(item.target)")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                Text(item.reason)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    if item.needsFinalize {
                        Button("Retry finalize") { actions.retryFinalize(item.id) }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled(isScouting)
                    } else {
                        Button("Send again…") { actions.resendUnsent(item.id) }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled(isScouting)
                    }
                    Button("Show in Finder") { actions.revealUnsent(item.id) }
                        .buttonStyle(QuietButtonStyle())
                    Button("Dismiss") { actions.dismissUnsent(item.id) }
                        .buttonStyle(QuietButtonStyle())
                }
                .padding(.top, 4)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.title), not delivered to \(item.target): \(item.reason)")
    }
}

private struct SendingMark: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .strokeBorder(Palette.textSecondary, lineWidth: 1.5)
            .frame(width: 7, height: 7)
    }
}

private struct ParakeetOfferCard: View {
    var detail: String
    var actions: MenuBarPanelActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "bird")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                Text("Cleaner transcripts with Parakeet")
                    .font(Typography.headline)
                    .foregroundStyle(Palette.text)
            }
            Text(detail)
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Spacer()
                Button("Not now", action: actions.dismissParakeetOffer)
                    .buttonStyle(QuietButtonStyle())
                Button("Set up", action: actions.setUpParakeet)
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .padding(12)
        .surfaceCard(Palette.surface)
    }
}
