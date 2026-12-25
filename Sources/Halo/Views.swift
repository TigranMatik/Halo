import AppKit
import SwiftUI

struct RootView: View {
    @ObservedObject var model: HaloModel
    let close: () -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                // Clicking anywhere outside the design closes Halo, like Spotlight.
                Color.clear.contentShape(Rectangle()).onTapGesture(perform: close)
                GlassDesign(model: model, area: geo.size)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

/// Shared timing: springy pop-down entrances, quicker ease-out exits.
enum Motion {
    /// Materialize in place: quick ease-out fade + settle, no travel.
    static let appear = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.26)
    static let leave = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.14)
    static let row = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.26).delay(0.06)
    static let quick = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.18)
}

// MARK: - Shared pieces

/// The text you type: wraps and grows for long text.
/// `hug` sizes the field to the text; otherwise it fills the style's width (glass pill).
struct InputField: View {
    @ObservedObject var model: HaloModel
    let style: TextStyle
    var hug = true
    var color: Color = .primary
    var placeholderColor: Color = .secondary
    @FocusState private var focused: Bool

    var body: some View {
        let wraps = Input.wraps(model.query, style)
        TextField("", text: $model.query, axis: .vertical)
            .textFieldStyle(.plain)
            .font(style.font)
            .foregroundStyle(color)
            .tint(color)
            .multilineTextAlignment(hug && wraps ? .center : .leading)
            .lineLimit(1...8) // past 8 lines it scrolls inside the field
            .focused($focused)
            .frame(width: hug ? Input.width(for: model.query, style) : style.maxWidth)
            .fixedSize(horizontal: false, vertical: true)
            // Our own placeholder: the system prompt ignores our colour inside glass.
            .overlay(alignment: hug ? .center : .leading) {
                Text(model.browsing ? "Search apps" : model.clipboardOpen ? "Search clipboard" : model.inChat ? "Ask a follow-up" : Input.placeholder)
                    .font(style.font)
                    .foregroundStyle(placeholderColor)
                    .opacity(model.query.isEmpty ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .onAppear { focused = true }
            .onChange(of: model.openCount) { focused = true }
            .onChange(of: model.focusTick) { focused = true }
    }
}

struct AppIcon: View {
    let model: HaloModel
    let app: AppItem
    let size: CGFloat

    var body: some View {
        Image(nsImage: model.apps.icon(for: app))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Apps as a list: suggestions for this time of day, matches while typing, or every app when browsing.
/// Each name gets the full row and wraps onto a second line if it has to, so long names always fit.
/// Long lists scroll and keep the highlighted app in view.
struct SuggestionRow: View {
    @ObservedObject var model: HaloModel
    private let maxVisible = 6
    private static let rowHeight: CGFloat = 42
    private var rowHeight: CGFloat { SuggestionRow.rowHeight }
    /// Tallest the list gets (it scrolls past this), plus the tray's padding.
    static let maxHeight: CGFloat = 6 * rowHeight + 20 + 12

    var body: some View {
        Group {
            if model.results.count > maxVisible {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        rows(lazy: false) // all rows ready up front: no hitches loading as you scroll
                            .padding(.vertical, 6)
                    }
                    .scrollIndicators(.never)
                    .frame(height: CGFloat(maxVisible) * rowHeight + 20)
                    .mask {
                        // Rows fade out at the top and bottom edges instead of being cut off.
                        LinearGradient(stops: [.init(color: .clear, location: 0),
                                               .init(color: .black, location: 0.06),
                                               .init(color: .black, location: 0.94),
                                               .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .onChange(of: model.selection) { _, sel in
                        guard let sel, model.results.indices.contains(sel) else { return }
                        withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo(model.results[sel].id) }
                    }
                }
            } else {
                rows(lazy: false)
            }
        }
        .animation(Motion.quick, value: model.results.map(\.id))
        .animation(Motion.quick, value: model.selection)
    }

    @ViewBuilder
    private func rows(lazy: Bool) -> some View {
        if lazy {
            LazyVStack(spacing: 2) { content }
        } else {
            VStack(spacing: 2) { content }
        }
    }

    @ViewBuilder
    private var content: some View {
        appRows
        if model.offerClaude {
            AskClaudeRow(question: model.query.trimmingCharacters(in: .whitespacesAndNewlines),
                         selected: model.selection == model.results.count) { model.askClaude() }
                .id("ask-claude")
                .transition(.opacity)
        }
    }

    private var appRows: some View {
        ForEach(Array(model.results.enumerated()), id: \.element.id) { i, app in
            Button { model.launch(app) } label: {
                HStack(spacing: 10) {
                    AppIcon(model: model, app: app, size: 26)
                    Text(app.name)
                        .font(.system(size: 15, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if app.id == HaloModel.spotifyShortcutID {
                        // Opens inside Halo rather than launching something.
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.5))
                            .padding(.trailing, 4)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(minHeight: 40)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white.opacity(model.selection == i ? 0.16 : 0))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Open \(app.name)")
            .appMenu(model: model, app: app)
            .id(app.id)
            .transition(.opacity)
        }
    }
}

// MARK: - Apps panel

/// Every app in a glass panel that grows out of the Apps button: big icons in a 4-column grid,
/// a Recent strip, every app A–Z and then Services when you're browsing, one flat best-first grid while you type to filter.
/// Arrow keys move around the grid, Return opens.
struct AppGrid: View {
    @ObservedObject var model: HaloModel
    static let columns = 4
    static let maxHeight: CGFloat = 400
    @State private var contentHeight: CGFloat = 200
    @State private var appeared = false

    private struct Section: Identifiable {
        let letter: String
        let items: [(offset: Int, element: AppItem)]
        var id: String { letter }
    }

    var body: some View {
        Group {
            if model.results.isEmpty {
                Text(model.query.isEmpty ? "No apps found" : "No apps named \u{201C}\(model.query)\u{201D}")
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .frame(maxWidth: .infinity, minHeight: 96)
            } else {
                scrollingGrid
            }
        }
        .onAppear { withAnimation { appeared = true } }
    }

    private var scrollingGrid: some View {
        let scrolls = contentHeight > AppGrid.maxHeight
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 4) {
                    if model.query.isEmpty {
                        ForEach(sections) { section in
                            Text(section.letter)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color.white.opacity(0.5))
                                .padding(.leading, 12)
                                .padding(.top, 8)
                                .accessibilityAddTraits(.isHeader)
                            grid(section.items)
                        }
                    } else {
                        grid(Array(model.results.enumerated()))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollIndicators(.never)
            .scrollDisabled(!scrolls)
            .frame(height: min(contentHeight, AppGrid.maxHeight))
            .mask {
                LinearGradient(stops: [.init(color: scrolls ? .clear : .black, location: 0),
                                       .init(color: .black, location: 0.05),
                                       .init(color: .black, location: 0.95),
                                       .init(color: scrolls ? .clear : .black, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .onChange(of: model.selection) { _, sel in
                guard let sel, model.results.indices.contains(sel) else { return }
                withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo(model.cellID(sel)) }
            }
        }
        .animation(Motion.quick, value: model.results.map(\.id))
    }

    private var sections: [Section] {
        var order: [String] = []
        var groups: [String: [(offset: Int, element: AppItem)]] = [:]
        for entry in model.results.enumerated() {
            // One unbroken A–Z grid: a heading per letter would leave holes after every short letter.
            let letter = entry.offset < model.recentCount ? "Recent"
                : entry.element.isService ? "Services" : "Apps"
            if groups[letter] == nil { order.append(letter) }
            groups[letter, default: []].append(entry)
        }
        return order.map { Section(letter: $0, items: groups[$0] ?? []) }
    }

    private func grid(_ items: [(offset: Int, element: AppItem)]) -> some View {
        // Every row is built up front, so no icon is still blank when you scroll to it.
        let rows = stride(from: 0, to: items.count, by: AppGrid.columns).map {
            Array(items[$0..<min($0 + AppGrid.columns, items.count)])
        }
        return VStack(spacing: 4) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 4) {
                    ForEach(row, id: \.element.id) { i, app in
                        AppCell(model: model, app: app, selected: model.selection == i)
                            .id(model.cellID(i))
                            // Icons pop in one after another the first time the panel opens.
                            .scaleEffect(appeared ? 1 : 0.8)
                            .opacity(appeared ? 1 : 0)
                            .animation(.spring(duration: 0.4, bounce: 0.2).delay(Double(min(i, 16)) * 0.018),
                                       value: appeared)
                    }
                    // Keeps a short last row lined up with the columns above it.
                    ForEach(row.count..<AppGrid.columns, id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                    }
                }
            }
        }
    }
}

struct AppCell: View {
    let model: HaloModel
    let app: AppItem
    let selected: Bool

    var body: some View {
        Button { model.launch(app) } label: {
            VStack(spacing: 6) {
                AppIcon(model: model, app: app, size: 46)
                Text(app.name)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.9))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
            .padding(.top, 8)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .top)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.white.opacity(selected ? 0.16 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Open \(app.name)")
        .appMenu(model: model, app: app)
        .animation(Motion.quick, value: selected)
    }
}

extension View {
    /// Right-click on an app: Open, Show in Finder, Move to Trash.
    func appMenu(model: HaloModel, app: AppItem) -> some View {
        contextMenu {
            Button("Open") { model.launch(app) }
            Button("Show in Finder") { model.reveal(app) }
            Divider()
            Button("Move to Trash…", role: .destructive) { model.uninstall(app) }
                .disabled(!model.canUninstall(app))
        }
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Liquid Glass pill (Dotlight's glass bar)

/// Stacks cards under the bar (the first view), or above it when the bar sits low on the screen.
/// Every card gets its natural height, so none can stretch to fill the screen.
struct BarStack: Layout {
    var opensUp: Bool
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        return CGSize(width: sizes.map(\.width).max() ?? 0,
                      height: sizes.map(\.height).reduce(0, +) + spacing * CGFloat(max(sizes.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let offer = ProposedViewSize(width: proposal.width, height: nil)
        var y = opensUp ? bounds.maxY : bounds.minY
        for view in subviews {
            view.place(at: CGPoint(x: bounds.minX, y: y), anchor: opensUp ? .bottomLeading : .topLeading, proposal: offer)
            let step = view.sizeThatFits(offer).height + spacing
            y += opensUp ? -step : step
        }
    }
}

/// Dotlight's Liquid Glass bar, measure for measure: glass as its own layer with the shadow on the
/// glass only, 14pt glyph inset, text starting 42pt in, 18pt right inset, 9pt + 26pt-line height,
/// corners min(22, h/2), SF Pro Rounded medium 18 in white. Narrower than Dotlight (320 vs 380).
/// An Apps button morphs out of the pill's glass once the pill has landed.
struct GlassDesign: View {
    @ObservedObject var model: HaloModel
    var area: CGSize
    @State private var drag = CGSize.zero
    @State private var pillHeight: CGFloat = 50
    @State private var showAppsButton = false
    @State private var showClaudeButton = false
    @State private var showClipButton = false
    @State private var showHistoryButton = false
    @State private var reminder: KeyReminder.Stage?
    @State private var panelMounted = false   // Apps panel is on screen (opening, open or closing)
    @State private var panelOpen = false      // drives the liquid morph: false = folded into the button
    @State private var panelHeight: CGFloat = 200
    @State private var trayHidden = false      // suggestions fade out before the Apps panel, and back after
    @State private var spotifyMounted = false // the Spotify card, poured out of the bar the same way
    @State private var spotifyPoured = false
    @State private var spotifyHeight: CGFloat = 200
    @State private var opensUp = false        // low on the screen, everything opens above the bar instead of below
    @State private var stackHeight: CGFloat = 50 // the bar plus whatever is open with it
    @State private var nudge: CGFloat = 0      // slides the bar just enough for a tall card to fit on screen
    @Namespace private var glassSpace
    private let style = Input.glass
    static let pillWidth: CGFloat = 420
    static let buttonSize: CGFloat = 50
    /// How long the Spotify player takes to flow back into the bar.
    static let playerFold: Double = 0.4
    /// How long the "back to your last chat" button waits before it goes away.
    static let historyWindow: Double = 12
    /// The Apps panel spans the pill and the Apps button.
    static let panelWidth: CGFloat = pillWidth + 8 + buttonSize
    static let tint = Color.black.opacity(0.03)

    var body: some View {
        BarStack(opensUp: opensUp, spacing: 10) {
            GlassGroup {
                ZStack(alignment: opensUp ? .bottomLeading : .topLeading) {
                    if panelMounted { appsPanel }
                    if spotifyMounted { spotifyPanel }
                    pill
                        .overlay(alignment: .topLeading) {
                            // Apps and Ask Claude sit side by side, close enough that their glass joins.
                            HStack(spacing: 6) {
                                if showAppsButton { appsButton }
                                if showClipButton { clipButton }
                                if showClaudeButton { claudeButton }
                                if showHistoryButton { historyButton }
                            }
                            .fixedSize()
                            .offset(x: GlassDesign.pillWidth + 8)
                        }
                }
            }
            if let stage = reminder, !model.browsing && !panelMounted && !spotifyMounted && !model.inChat && !model.clipboardOpen
                && model.query.isEmpty {
                KeyReminderBanner(stage: stage,
                                  update: { model.onNeedKey?() },
                                  dismiss: {
                                      KeyReminder.dismiss(stage)
                                      withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.2)) { reminder = nil }
                                  })
                    .frame(width: GlassDesign.pillWidth)
                    .background {
                        GlassLayer(shape: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {} // clicks on the reminder don't close Halo
                    .opacity(model.isOpen ? 1 : 0)
                    .animation(model.isOpen ? Motion.row : Motion.leave, value: model.isOpen)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: cardEdge)))
            }
            if !model.browsing && !panelMounted && !spotifyMounted && model.clipboardOpen {
                ClipboardList(model: model, clipboard: model.clipboard)
                    .frame(width: GlassDesign.pillWidth)
                    .background {
                        GlassLayer(shape: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {} // clicks in the list's gaps don't close Halo
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: cardEdge)))
            }
            if !model.browsing && !panelMounted && !spotifyMounted && model.inChat && !model.clipboardOpen {
                ClaudeThread(model: model)
                    .frame(width: GlassDesign.pillWidth)
                    .background {
                        GlassLayer(shape: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {} // clicks on the card don't close Halo
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.97, anchor: cardEdge)),
                        removal: .opacity))
            }
            if !model.browsing && !panelMounted && !spotifyMounted && !model.inChat && !model.clipboardOpen, let answer = model.answer {
                AnswerCard(answer: answer)
                    .frame(width: GlassDesign.pillWidth)
                    .background {
                        GlassLayer(shape: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {} // clicks on the card don't close Halo
                    .id(answer.kind)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.97, anchor: cardEdge)),
                        removal: .opacity))
            }
            if !model.browsing && !panelMounted && !spotifyMounted && !model.inChat && !model.clipboardOpen
                && (!model.results.isEmpty || model.offerClaude) {
                SuggestionRow(model: model)
                    .padding(6)
                    .frame(width: GlassDesign.pillWidth)
                    .background {
                        GlassLayer(shape: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {} // clicks in the tray's gaps don't close Halo
                    .opacity(trayHidden ? 0 : 1)
                    .offset(y: trayHidden ? (opensUp ? 6 : -6) : 0)
                    .animation(trayHidden ? .easeOut(duration: 0.12) : .easeOut(duration: 0.2), value: trayHidden)
                    .opacity(model.isOpen ? 1 : 0)
                    .scaleEffect(model.isOpen ? 1 : 0.97, anchor: cardEdge)
                    .blur(radius: model.isOpen ? 0 : 6)
                    .animation(model.isOpen ? Motion.row : Motion.leave, value: model.isOpen)
                    .transition(.offset(y: opensUp ? 8 : -8).combined(with: .opacity))
            }
        }
        .animation(Motion.quick, value: model.results.isEmpty)
        .animation(Motion.quick, value: model.offerClaude)
        .animation(Motion.quick, value: model.query.isEmpty)
        .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.24), value: model.inChat)
        .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.22), value: model.clipboardOpen)
        .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.24), value: model.answer?.kind)
        // Wide enough for the Apps panel; nudged so the pill itself stays centred.
        .frame(width: GlassDesign.panelWidth, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stackHeight = $0; makeRoom() }
        // Materializes where it sits: fades in from a soft blur while settling from slightly smaller.
        .opacity(model.isOpen ? 1 : 0)
        .scaleEffect(model.isOpen ? 1 : 0.95)
        .blur(radius: model.isOpen ? 0 : 8)
        .animation(model.isOpen ? Motion.appear : Motion.leave, value: model.isOpen)
        // Hangs from the bar's top edge, or stands on its bottom edge when things open upward.
        .frame(height: area.height, alignment: opensUp ? .bottom : .top)
        .offset(y: opensUp ? GlassDesign.buttonSize - area.height : 0)
        .offset(x: (GlassDesign.panelWidth - GlassDesign.pillWidth) / 2 + historyRoom, y: nudge)
        .offset(livePosition)
        .offset(y: model.topInset + 12)
        .frame(height: area.height, alignment: .top)
        .task(id: model.openCount) {
            // Let the pill finish materializing, then grow the Apps button out of it.
            showAppsButton = false
            showClaudeButton = false
            showClipButton = false
            showHistoryButton = false
            trayHidden = false
            reminder = KeyReminder.current()
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled, model.isOpen else { return }
            withAnimation(.spring(duration: 0.45, bounce: 0.25)) { showAppsButton = true }
            if model.opensInApps {
                model.opensInApps = false
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, model.isOpen else { return }
                if !model.browsing { openPanel() }
            }
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, model.isOpen else { return }
            withAnimation(.spring(duration: 0.45, bounce: 0.25)) { showClipButton = true }
            // Ask Claude follows a beat later, growing out of the Apps button.
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled, model.isOpen else { return }
            withAnimation(.spring(duration: 0.45, bounce: 0.25)) { showClaudeButton = true }
            // Last conversation was cut short by closing Halo: offer it back from the Claude button.
            guard model.savedChat != nil else { return }
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, model.isOpen, model.savedChat != nil else { return }
            withAnimation(.spring(duration: 0.5, bounce: 0.25)) { showHistoryButton = true }
            // Ignored for 12 seconds: it melts back into the Claude button and the chat is deleted.
            try? await Task.sleep(for: .seconds(GlassDesign.historyWindow))
            guard !Task.isCancelled, showHistoryButton else { return }
            withAnimation(.spring(duration: 0.5, bounce: 0.1)) { showHistoryButton = false }
            model.discardSavedChat()
        }
        .onChange(of: model.isOpen) { _, open in
            if !open {
                withAnimation(Motion.leave) { showAppsButton = false; showClipButton = false; showClaudeButton = false; showHistoryButton = false }
            }
        }
        .onChange(of: area) { settle(); place() }
        .onChange(of: model.openCount) { place() }
        .onChange(of: model.isOpen) { _, open in if open { place() } }
        .onChange(of: panelMounted || spotifyMounted) { _, mounted in if !mounted && model.isOpen { chooseSide() } }
        .onChange(of: model.savedChat == nil) { _, gone in
            if gone && showHistoryButton { withAnimation(.spring(duration: 0.45, bounce: 0.1)) { showHistoryButton = false } }
        }
        .onChange(of: model.browsing) { _, browsing in
            // Reset from outside (e.g. Halo reopened): drop the panel without animating.
            if !browsing && panelMounted && !closing { panelOpen = false; panelMounted = false }
        }
        .onChange(of: model.isOpen) { _, open in
            if !open { panelOpen = false; panelMounted = false }
            if !open && spotifyMounted {
                // Closing all of Halo: the player draws up into the bar while everything fades.
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { spotifyPoured = false }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.19) { if !model.isOpen { spotifyMounted = false } }
            }
        }
        .onChange(of: model.spotifyOpen) { _, open in
            if open {
                spotifyMounted = true
                DispatchQueue.main.async {
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.55, bounce: 0.2)) { spotifyPoured = true }
                }
            } else if spotifyMounted {
                withAnimation(reduceMotion ? nil : .smooth(duration: GlassDesign.playerFold)) {
                    spotifyPoured = false
                } completion: {
                    if !model.spotifyOpen { spotifyMounted = false }
                }
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The Spotify card: one piece of glass that starts as the bar and flows down out of it.
    private var spotifyPanel: some View {
        let top = pillHeight + 10
        let shape = MorphShape(
            progress: spotifyPoured ? 1 : 0,
            from: CGRect(x: 0, y: opensUp ? spotifyHeight + 10 : 0, width: GlassDesign.pillWidth, height: pillHeight),
            to: CGRect(x: 0, y: opensUp ? 0 : top, width: GlassDesign.panelWidth, height: spotifyHeight))

        return SpotifyCard(model: model, player: model.spotify)
            .frame(width: GlassDesign.panelWidth)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                withAnimation(spotifyPoured ? Motion.quick : nil) { spotifyHeight = height }
            }
            .contentShape(Rectangle())
            .onTapGesture {} // clicks in the card's gaps don't close Halo
            // Closing: the music is drawn up toward the bar, softening as the glass flows back after it.
            .scaleEffect(spotifyPoured || reduceMotion ? 1 : 0.94, anchor: cardEdge)
            .offset(y: spotifyPoured || reduceMotion ? 0 : (opensUp ? 28 : -28))
            .blur(radius: spotifyPoured || reduceMotion ? 0 : 10)
            .opacity(spotifyPoured ? 1 : 0)
            .animation(spotifyPoured ? .easeOut(duration: 0.26).delay(0.1) : .smooth(duration: 0.24),
                       value: spotifyPoured)
            .padding(opensUp ? .bottom : .top, top)
            .frame(width: GlassDesign.panelWidth, alignment: .topLeading)
            .mask(shape)
            .modifier(GlassSurface(shape: shape, id: "spotify-panel", space: glassSpace, systemMorph: false))
    }

    // MARK: Apps panel morph

    /// The panel's glass is one liquid shape that starts as the Apps button's circle and flows down
    /// and out into the full panel (the grid is revealed inside it). Both live in the same glass group,
    /// so for the first moments the two pieces of glass are joined by a liquid bridge, like a drop
    /// pulling away from the button.
    private var appsPanel: some View {
        let top = pillHeight + 10
        let shape = MorphShape(
            progress: panelOpen ? 1 : 0,
            from: CGRect(x: GlassDesign.pillWidth + 8, y: opensUp ? panelHeight + 10 : 0,
                         width: GlassDesign.buttonSize, height: GlassDesign.buttonSize),
            to: CGRect(x: 0, y: opensUp ? 0 : top, width: GlassDesign.panelWidth, height: panelHeight))

        return AppGrid(model: model)
            .frame(width: GlassDesign.panelWidth)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
            .contentShape(Rectangle())
            .onTapGesture {} // clicks in the panel's gaps don't close Halo
            .opacity(panelOpen ? 1 : 0)
            .animation(panelOpen ? .easeOut(duration: 0.22).delay(0.12) : .easeOut(duration: 0.07),
                       value: panelOpen)
            .padding(opensUp ? .bottom : .top, top)
            .frame(width: GlassDesign.panelWidth, alignment: .topLeading)
            .mask(shape)
            .modifier(GlassSurface(shape: shape, id: "apps-panel", space: glassSpace, systemMorph: false))
    }

    @State private var closing = false

    /// Apps button: one thing at a time so nothing overlaps.
    /// Opening: suggestions fade out → the panel pours out of the button.
    /// Closing: the panel folds back into the button → suggestions fade back in.
    private func toggleApps() {
        model.focusTick += 1
        if model.clipboardOpen { model.clipboardOpen = false }
        if model.spotifyOpen { // fold the player away first
            model.query = ""
            model.spotifyOpen = false
            DispatchQueue.main.asyncAfter(deadline: .now() + GlassDesign.playerFold + 0.02) { openPanel() }
            return
        }
        if model.browsing { closePanel() } else { openPanel() }
    }

    private func openPanel() {
        let hasTray = !model.results.isEmpty
        withAnimation(.easeOut(duration: hasTray ? 0.12 : 0)) {
            trayHidden = true
        } completion: {
            model.browsing = true
            panelMounted = true
            DispatchQueue.main.async {
                withAnimation(.spring(duration: 0.55, bounce: 0.24)) { panelOpen = true }
            }
        }
    }

    /// Snappier than opening: folds straight back into the button with no bounce.
    private func closePanel() {
        closing = true
        withAnimation(.spring(duration: 0.26, bounce: 0)) {
            panelOpen = false
        } completion: {
            panelMounted = false
            model.browsing = false
            closing = false
            DispatchQueue.main.async { trayHidden = false }
        }
    }

    // MARK: Moving the bar

    private static let edgeMargin: CGFloat = 28
    private var cardEdge: UnitPoint { opensUp ? .bottom : .top }

    /// Where the bar may go: anywhere from just under the menu bar down to the bottom of the screen
    /// (or the Dock), with an even margin around it and its three buttons.
    private var bounds: (x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>) {
        let left = GlassDesign.pillWidth / 2
        let right = GlassDesign.pillWidth / 2 + 8 + GlassDesign.buttonSize * 3 + 12
        let minX = -(area.width / 2 - left - GlassDesign.edgeMargin)
        let maxX = area.width / 2 - right - GlassDesign.edgeMargin
        let minY: CGFloat = -8 // 4pt under the menu bar
        return (min(minX, 0)...max(maxX, 0), minY...max(floor - GlassDesign.buttonSize, 0))
    }

    /// Lowest point anything may reach, measured like `position` from the bar's spot under the menu bar.
    private var floor: CGFloat {
        area.height - (model.topInset + 12) - model.bottomInset - GlassDesign.edgeMargin
    }

    /// The "last chat" button is a fourth one: against the right edge the bar steps left for it.
    private var historyRoom: CGFloat {
        showHistoryButton ? min(0, bounds.x.upperBound - GlassDesign.buttonSize - 6 - model.position.width) : 0
    }

    /// Opens toward the roomier side. Never switches while the Apps or Spotify panel is out.
    private func chooseSide(at y: CGFloat? = nil, animated: Bool = true) {
        guard !panelMounted, !spotifyMounted else { return }
        let y = y ?? model.position.height
        let below = floor - y, above = y + GlassDesign.buttonSize
        let up = below < 500 && above > below
        guard up != opensUp else { return }
        withAnimation(animated && !reduceMotion ? .spring(duration: 0.35, bounce: 0.1) : nil) { opensUp = up }
        if drag == .zero { makeRoom(animated: animated) }
    }

    /// Slides the bar only as far as an open card needs to stay on screen; it goes back afterwards.
    private func makeRoom(animated: Bool = true) {
        guard model.isOpen || !animated, drag == .zero else { return }
        let y = model.position.height, top = bounds.y.lowerBound
        let need = opensUp
            ? max(0, top - (y + GlassDesign.buttonSize - stackHeight))
            : -max(0, y + stackHeight - floor)
        let target = min(max(y + need, top), max(floor - GlassDesign.buttonSize, top)) - y
        guard target != nudge else { return }
        withAnimation(animated && !reduceMotion ? .spring(duration: 0.45, bounce: 0.1) : nil) { nudge = target }
    }

    /// Halo is just appearing: put everything in place without any sliding.
    private func place() {
        chooseSide(animated: false)
        makeRoom(animated: false)
    }

    /// Saved spot plus the live drag; past an edge it resists more the further you pull.
    private var livePosition: CGSize {
        let b = bounds
        return CGSize(width: GlassDesign.rubber(model.position.width + drag.width, b.x),
                      height: GlassDesign.rubber(model.position.height + drag.height, b.y))
    }

    private static func rubber(_ v: CGFloat, _ r: ClosedRange<CGFloat>) -> CGFloat {
        let limit: CGFloat = 40, stretch: CGFloat = 140
        if v < r.lowerBound { return r.lowerBound - limit * (1 - exp(-(r.lowerBound - v) / stretch)) }
        if v > r.upperBound { return r.upperBound + limit * (1 - exp(-(v - r.upperBound) / stretch)) }
        return v
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged {
                drag = $0.translation
                chooseSide(at: model.position.height + nudge + $0.translation.height)
            }
            .onEnded { value in
                let b = bounds
                let end = CGSize(width: model.position.width + value.translation.width,
                                 height: model.position.height + nudge + value.translation.height)
                withAnimation(.spring(duration: 0.35, bounce: 0.15)) {
                    model.position = CGSize(width: min(max(end.width, b.x.lowerBound), b.x.upperBound),
                                            height: min(max(end.height, b.y.lowerBound), b.y.upperBound))
                    drag = .zero
                    nudge = 0
                }
                chooseSide()
                makeRoom()
            }
    }

    /// Pulls the bar back inside if the screen got smaller (or it opened on a smaller display).
    private func settle() {
        let b = bounds
        let p = model.position
        let clamped = CGSize(width: min(max(p.width, b.x.lowerBound), b.x.upperBound),
                             height: min(max(p.height, b.y.lowerBound), b.y.upperBound))
        if clamped != p { model.position = clamped }
    }

    private var pill: some View {
        HStack(alignment: .top, spacing: 0) {
            Group {
                if let app = model.inlineApp {
                    AppIcon(model: model, app: app, size: 22)
                        .id(app.id)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                } else if model.spotifyOpen {
                    Image(systemName: "music.note")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                } else if model.clipboardOpen && !model.browsing {
                    Image(systemName: "list.clipboard")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                } else if model.inChat && !model.browsing {
                    ClaudeMark(color: Color.white.opacity(0.7))
                        .frame(width: 17, height: 17)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                } else {
                    Image(systemName: model.browsing ? "square.grid.2x2" : "magnifyingglass")
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.6))
                }
            }
            .frame(width: 22, height: 28)
            .padding(.leading, 16)
            .padding(.trailing, 8)

            InputField(model: model, style: style, hug: false,
                       color: Color.white.opacity(0.9), placeholderColor: Color.white.opacity(0.42))
                .frame(minHeight: 28)
                .overlay(alignment: .leading) {
                    if !model.completion.isEmpty {
                        Text(model.completion)
                            .font(style.font)
                            .foregroundStyle(Color.white.opacity(0.38))
                            .fixedSize()
                            .offset(x: Input.natural(model.query, style, placeholderIfEmpty: false))
                            .allowsHitTesting(false)
                    }
                }
        }
        .padding(.trailing, 18)
        .padding(.vertical, 11)
        .frame(width: GlassDesign.pillWidth, alignment: .leading)
        // The whole pill is the search field: clicking anywhere on it puts the caret back, never closes.
        .contentShape(RoundedRectangle(cornerRadius: min(28, pillHeight / 2), style: .continuous))
        .onTapGesture { model.focusTick += 1 }
        .gesture(moveGesture) // drag the bar (anywhere but the text itself) to move it
        .pointerStyle(.grabIdle)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pillHeight = $0 }
        .overlay {
            // Moving border while Halo looks something up (weather, time somewhere).
            if model.thinking {
                BorderBeam(shape: RoundedRectangle(cornerRadius: min(28, pillHeight / 2), style: .continuous))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.thinking)
        .modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: min(28, pillHeight / 2), style: .continuous),
                               id: "pill", space: glassSpace))
        .animation(Motion.quick, value: model.inlineApp?.id)
        .animation(Motion.quick, value: pillHeight)
    }

    /// Glass circle with Claude's mark: sends whatever is in the bar to Claude (same as ⌘Return).
    private var claudeButton: some View {
        let working = model.claude?.isWorking == true
        return Button {
            model.focusTick += 1
            if model.browsing {
                closePanel()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { model.askClaude() }
            } else {
                model.askClaude()
            }
        } label: {
            ClaudeMark(color: Color.white.opacity(working ? 1 : 0.85))
                .frame(width: 19, height: 19)
                .frame(width: GlassDesign.buttonSize, height: GlassDesign.buttonSize)
                .background(Circle().fill(Color.white.opacity(working ? 0.18 : 0)))
                .contentShape(Circle())
                .modifier(GlassSurface(shape: Circle(), id: "claude", space: glassSpace))
        }
        .buttonStyle(PressStyle())
        .help("Ask Claude (\u{2318}Return)")
        .accessibilityLabel("Ask Claude")
        .animation(Motion.quick, value: working)
    }

    /// Grows out of the Claude button when Halo reopens after closing mid-conversation. A thin ring
    /// runs down over 12 seconds; tap to reopen the chat, ignore it and it melts back into Claude.
    private var historyButton: some View {
        Button {
            withAnimation(.spring(duration: 0.45, bounce: 0.1)) { showHistoryButton = false }
            model.restoreChat()
        } label: {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.85))
                .frame(width: GlassDesign.buttonSize, height: GlassDesign.buttonSize)
                .overlay { CountdownRing(seconds: GlassDesign.historyWindow) }
                .contentShape(Circle())
                .modifier(GlassSurface(shape: Circle(), id: "history", space: glassSpace))
        }
        .buttonStyle(PressStyle())
        .help("Back to your last chat with Claude")
        .accessibilityLabel("Back to your last chat with Claude")
    }

    /// Glass circle that shows what you copied recently; tap again to go back.
    private var clipButton: some View {
        Button {
            model.focusTick += 1
            if model.browsing {
                closePanel()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { model.clipboardOpen = true }
            } else if model.spotifyOpen {
                model.query = ""
                model.spotifyOpen = false
                DispatchQueue.main.asyncAfter(deadline: .now() + GlassDesign.playerFold + 0.02) { model.clipboardOpen = true }
            } else {
                model.clipboardOpen.toggle()
            }
        } label: {
            Image(systemName: "list.clipboard")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.white.opacity(model.clipboardOpen ? 1 : 0.75))
                .frame(width: GlassDesign.buttonSize, height: GlassDesign.buttonSize)
                .background(Circle().fill(Color.white.opacity(model.clipboardOpen ? 0.18 : 0)))
                .contentShape(Circle())
                .modifier(GlassSurface(shape: Circle(), id: "clipboard", space: glassSpace))
        }
        .buttonStyle(PressStyle())
        .help("Clipboard history")
        .accessibilityLabel(model.clipboardOpen ? "Hide clipboard history" : "Show clipboard history")
        .animation(Motion.quick, value: model.clipboardOpen)
    }

    /// Glass circle that lists every app; tap again to go back to suggestions.
    private var appsButton: some View {
        Button {
            toggleApps()
        } label: {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(model.browsing ? 1 : 0.75))
                .frame(width: GlassDesign.buttonSize, height: GlassDesign.buttonSize)
                .background(Circle().fill(Color.white.opacity(model.browsing ? 0.18 : 0)))
                .contentShape(Circle())
                .modifier(GlassSurface(shape: Circle(), id: "apps", space: glassSpace))
        }
        .buttonStyle(PressStyle())
        .help("All apps")
        .accessibilityLabel(model.browsing ? "Show suggestions" : "Show all apps")
        .animation(Motion.quick, value: model.browsing)
    }
}

/// Rounded rect that travels from one frame to another. Height and the drop downward lead, width
/// follows a beat later, so it reads as liquid pouring out rather than a box scaling up. The right
/// edge stays anchored under the Apps button. Springs overshooting past 1 give a slight jelly stretch.
struct MorphShape: Shape {
    var progress: CGFloat
    var from: CGRect
    var to: CGRect

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in _: CGRect) -> Path {
        let py = progress
        let px = max(0, (progress - 0.14) / 0.86)
        func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
        let width = max(2, lerp(from.width, to.width, px))
        let height = max(2, lerp(from.height, to.height, py))
        let rect = CGRect(x: lerp(from.maxX, to.maxX, px) - width, y: lerp(from.minY, to.minY, py),
                          width: width, height: height)
        let radius = min(lerp(from.width / 2, 32, py), rect.height / 2, rect.width / 2)
        return Path(roundedRect: rect, cornerRadius: max(radius, 0), style: .continuous)
    }
}

/// Thin ring that empties over `seconds`, so you can see the offer running out.
struct CountdownRing: View {
    let seconds: Double
    @State private var remaining: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .inset(by: 4)
            .trim(from: 0, to: remaining)
            .stroke(Color.white.opacity(0.4), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .opacity(reduceMotion ? 0 : 1)
            .allowsHitTesting(false)
            .onAppear {
                remaining = 1
                withAnimation(.linear(duration: seconds)) { remaining = 0 }
            }
    }
}

/// Lets nearby glass shapes melt into each other (macOS 26+), so the Apps button can morph out of the pill.
struct GlassGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26, *) {
            GlassEffectContainer(spacing: 9) { content }
        } else {
            content
        }
    }
}

/// Glass for views inside a GlassGroup. The glass is applied to the content itself (Apple's way), so the
/// text and icons draw on top of the glass; a glass layer in the background would be drawn over them
/// once the group merges its shapes. Dotlight's soft shadow sits outside the shape only.
struct GlassSurface<S: Shape>: ViewModifier {
    let shape: S
    let id: String
    let space: Namespace.ID
    /// Off for glass that animates its own shape (the Apps panel), so the system's morph doesn't
    /// fight it by pulling the glass from a neighbouring button.
    var systemMorph = true

    func body(content: Content) -> some View {
        Group {
            if #available(macOS 26, *) {
                content
                    .glassEffect(.regular.tint(GlassDesign.tint), in: shape)
                    .glassEffectID(id, in: space)
                    .glassEffectTransition(systemMorph ? .matchedGeometry : .identity)
            } else {
                content.background(.ultraThinMaterial, in: shape)
            }
        }
        .background(OuterShadow(shape: shape))
    }
}

/// A shadow that only shows outside the shape, so it never darkens the glass from underneath.
struct OuterShadow<S: Shape>: View {
    let shape: S

    var body: some View {
        shape.fill(Color.black)
            .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
            .mask {
                ZStack {
                    Rectangle().padding(-90)
                    shape.blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            .allowsHitTesting(false)
    }
}

/// Standalone glass (the suggestions tray), as Dotlight draws it: a clear view with Liquid Glass and a soft shadow.
struct GlassLayer<S: Shape>: View {
    let shape: S

    var body: some View {
        Group {
            if #available(macOS 26, *) {
                Color.clear.glassEffect(.regular.tint(GlassDesign.tint), in: shape)
            } else {
                Color.clear.background(.ultraThinMaterial, in: shape)
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
    }
}
