import PhotosUI
import StitchCore
import StitchWorkflow
import SwiftUI

/// Opening the app shows finished long images, newest first. Swipe between groups; the big
/// button saves the one on screen. Editing is a separate, optional step.
struct HomeView: View {
    @Environment(StitchLibrary.self) private var library
    @Environment(ResultActions.self) private var actions
    @State private var selectedID: String?
    @State private var editor: EditorTarget?
    @State private var viewer: StitchLibrary.Card?
    @State private var showingSettings = false
    /// Picked screenshots on their way from the + button into the new card.
    @State private var arrival: PageArrival?
    @State private var landings = 0
    @State private var pickerFrame: CGRect = .zero
    @State private var stageFrame: CGRect = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var current: StitchLibrary.Card? {
        library.cards.first { $0.id == selectedID } ?? library.cards.first
    }

    var body: some View {
        VStack(spacing: 0) {
            HomeTopBar(card: current, onPick: pick, onSettings: { showingSettings = true },
                       onPickerFrame: { pickerFrame = $0 })
            Group {
                if library.cards.isEmpty {
                    // Same frame as a result card, so finding hands over to the result in place.
                    EmptyStateCard(onPick: pick)
                        .padding(.horizontal, Self.cardMargin)
                        .transition(.opacity)
                } else {
                    pager
                        .transition(.opacity)
                }
            }
            .frame(maxHeight: .infinity)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { stageFrame = $0 }
            if library.cards.isEmpty {
                Spacer().frame(height: 24)
            } else {
                PageDots(count: library.cards.count, selected: library.cards.firstIndex { $0.id == current?.id } ?? 0)
                    .frame(height: 22)
                HomeBottomBar(card: current,
                              onEdit: { card in editor = EditorTarget(card: card, junction: nil) })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.35), value: library.cards.isEmpty)
        .background(Theme.canvas.ignoresSafeArea())
        .overlay {
            if let arrival { FlyingPages(arrival: arrival).id(arrival.id) }
        }
        .overlay(alignment: .bottom) { toast }
        .coordinateSpace(.named(Self.space))
        .sensoryFeedback(.impact(weight: .light, intensity: 0.8), trigger: landings)
        .onChange(of: selectedID) { _, id in library.focus(on: id) }
        .onChange(of: library.cards.map(\.id)) { previous, ids in
            if let selectedID, ids.contains(selectedID) {
                if selectedID == previous.first, ids.first != previous.first, editor == nil, viewer == nil {
                    // New screenshots were found while the newest card was on screen: glide to them.
                    withAnimation(Motion.settle) { self.selectedID = ids.first }
                } else { library.focus(on: selectedID) }
            } else { selectedID = ids.first }
        }
        .onAppear {
            if selectedID == nil { selectedID = library.cards.first?.id }
            library.focus(on: selectedID)
        }
        .fullScreenCover(item: $editor) { target in
            EditorView(card: target.card, initialJunction: target.junction)
        }
        .fullScreenCover(item: $viewer) { card in
            LongImageViewer(card: card)
        }
        .sheet(isPresented: $showingSettings) { SettingsView() }
        .sheet(item: Bindable(actions).cleanupCard) { card in
            CleanupSheet(card: card)
                .presentationDetents([.height(290)])
                .presentationCornerRadius(28)
        }
        .confirmationDialog("长图超出单张图片的上限", isPresented: sizeChoicePresented, titleVisibility: .visible,
                            presenting: actions.sizeChoice) { choice in
            if let suggested = choice.suggested {
                Button("缩小为 \(suggested.label)") { Task { await actions.choose(.scaledToFit, for: choice, library: library) } }
            }
            Button("保持清晰，分成几张") { Task { await actions.choose(.originalSegments, for: choice, library: library) } }
            Button("取消", role: .cancel) { actions.sizeChoice = nil }
        } message: { choice in
            Text("拼好的长图有 \(choice.size.label) 像素。")
        }
    }

    private var pager: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 10) {
                ForEach(library.cards) { card in
                    ResultCard(card: card,
                               onOpen: { viewer = card },
                               onAdjust: { junction in editor = EditorTarget(card: card, junction: junction) },
                               onHide: { hide(card) })
                        .contextMenu { cardMenu(for: card) }
                        .containerRelativeFrame(.horizontal)
                        .id(card.id)
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, Self.cardMargin, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $selectedID)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    @ViewBuilder private func cardMenu(for card: StitchLibrary.Card) -> some View {
        Button("不再显示这组", systemImage: "eye.slash") { hide(card) }
            .disabled(card.session.phase == .saving)
        if library.canDeleteOriginals(of: card) {
            Button("删除原截图", systemImage: "trash", role: .destructive) {
                Task { await library.deleteOriginals(of: card) }
            }
        }
    }

    @ViewBuilder private var toast: some View {
        if let toast = actions.toast {
            ToastView(toast: toast) { actions.runToastAction() }
                .padding(.bottom, library.cards.isEmpty ? 40 : 150)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var sizeChoicePresented: Binding<Bool> {
        Binding { actions.sizeChoice != nil } set: { if !$0 { actions.sizeChoice = nil } }
    }

    /// Where the flying pages are drawn and the + button and cards are measured.
    nonisolated fileprivate static let space = "home"
    private static let cardMargin: CGFloat = 34

    private func pick(_ items: [PhotosPickerItem]) {
        let card = withAnimation(Motion.settle) { library.addPicked(items) }
        withAnimation(Motion.settle) { selectedID = card.id }
        fly(items.count)
    }

    /// The picked screenshots drop out of the + button and land in their new card.
    private func fly(_ count: Int) {
        guard !reduceMotion, pickerFrame != .zero, stageFrame != .zero else { return }
        let flight = PageArrival(count: min(count, 4), from: CGPoint(x: pickerFrame.midX, y: pickerFrame.midY),
                                 to: CGPoint(x: stageFrame.midX, y: stageFrame.midY - 36))
        arrival = flight
        Task {
            try? await Task.sleep(for: .seconds(flight.firstLanding))
            landings += 1
            try? await Task.sleep(for: .seconds(flight.duration - flight.firstLanding + 0.05))
            if arrival?.id == flight.id { arrival = nil }
        }
    }

    private func hide(_ card: StitchLibrary.Card) {
        withAnimation(.snappy) { library.hide(card) }
        actions.show(Toast(message: "这组不会再显示", style: .info, actionTitle: "撤销"),
                     action: { withAnimation(.snappy) { library.undoHide() } },
                     onExpire: { library.finishHiding() })
    }
}

struct EditorTarget: Identifiable {
    let card: StitchLibrary.Card
    let junction: Int?
    var id: String { card.id }
}

// MARK: Bars

/// Looks for new screenshots on demand. Spins for at least a moment so a quick check still reads as one.
private struct RefreshButton: View {
    @Environment(StitchLibrary.self) private var library
    @State private var refreshing = false

    var body: some View {
        Button {
            guard !refreshing else { return }
            refreshing = true
            Task {
                async let minimum: Void = { try? await Task.sleep(for: .milliseconds(600)) }()
                await library.refresh(prepareFirst: library.cards.isEmpty)
                await minimum
                refreshing = false
            }
        } label: {
            Image(systemName: "arrow.clockwise")
                .symbolEffect(.rotate, options: .repeating, isActive: refreshing)
        }
        .buttonStyle(.circleIcon)
        .sensoryFeedback(.impact(weight: .light), trigger: refreshing) { _, new in new }
        .accessibilityLabel("刷新")
    }
}

private struct HomeTopBar: View {
    let card: StitchLibrary.Card?
    let onPick: ([PhotosPickerItem]) -> Void
    let onSettings: () -> Void
    let onPickerFrame: (CGRect) -> Void
    @Environment(StitchLibrary.self) private var library

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                title
                    .font(Theme.title(26))
                    .foregroundStyle(Theme.ink)
                Text(subtitle)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondaryInk)
            }
            // Times and sizes roll to the next card's instead of blinking.
            .contentTransition(.numericText())
            .animation(.snappy, value: card?.id)
            .animation(.snappy, value: card?.session.phase)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            RefreshButton()
            ScreenshotPicker(onPick: onPick) {
                Image(systemName: "plus")
            }
            .buttonStyle(.circleIcon)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(HomeView.space)) } action: { onPickerFrame($0) }
            .accessibilityLabel("选择截图")
            Button(action: onSettings) {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.circleIcon)
            .accessibilityLabel("设置")
        }
        .padding(.horizontal, 24)
        .padding(.top, 6)
        .padding(.bottom, 16)
    }

    private var title: Text {
        guard let card else { return Text(verbatim: "Kaka") }
        return card.date?.cardTitle ?? Text("长截图")
    }

    private var subtitle: LocalizedStringResource {
        guard let card else { return "长截图 · 无水印 · 本机处理" }
        let session = card.session
        let count = session.inputs.isEmpty ? card.screenshotCount : session.inputs.count
        if card.originalsDeleted { return "\(count) 张截图 · 原截图已删除" }
        if let plan = session.plan, session.phase == .ready || session.phase == .exporting || session.phase == .saving {
            return "\(count) 张截图 · \(plan.size.label)"
        }
        switch session.phase {
        case .needsAdjustment where session.analysis != nil:
            return "\(count) 张截图 · \(session.unresolvedPairs.count) 处需要调整"
        case .failed, .needsAdjustment: return "\(count) 张截图 · 没有拼成"
        default: return "\(count) 张截图 · 正在拼接"
        }
    }
}

private struct HomeBottomBar: View {
    let card: StitchLibrary.Card?
    let onEdit: (StitchLibrary.Card) -> Void
    @Environment(StitchLibrary.self) private var library
    @Environment(ResultActions.self) private var actions

    var body: some View {
        HStack(alignment: .top) {
            BarButton(title: "调整", systemImage: "slider.horizontal.3", enabled: canEdit) {
                if let card { onEdit(card) }
            }
            Spacer()
            SaveButton(state: saveState) {
                guard let card else { return }
                Task { await actions.perform(.save, on: card, library: library) }
            }
            Spacer()
            BarButton(title: "分享", systemImage: "square.and.arrow.up", enabled: canExport) {
                guard let card else { return }
                Task { await actions.perform(.share, on: card, library: library) }
            }
        }
        .padding(.horizontal, 44)
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private var canEdit: Bool {
        guard let session = card?.session else { return false }
        return session.analysis != nil && !session.phase.isBusy
    }

    private var canExport: Bool {
        guard let session = card?.session, actions.busyCardID == nil else { return false }
        return session.canExport || session.canSaveExport
    }

    private var saveState: SaveButton.Status {
        guard let card else { return .disabled }
        let session = card.session
        if actions.busyCardID == card.id || session.phase == .exporting || session.phase == .saving { return .busy }
        if session.savedFileCount > 0 && session.exportedFiles.isEmpty == false { return .saved }
        return canExport ? .ready : .disabled
    }
}

private struct BarButton: View {
    let title: LocalizedStringResource
    let systemImage: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 52, height: 52)
                    .background(Theme.raised, in: .circle)
                    .overlay { Circle().strokeBorder(Theme.hairline, lineWidth: 1) }
                    .frame(height: 74)
                Text(title).font(Theme.caption)
            }
            .foregroundStyle(Theme.ink)
        }
        .buttonStyle(PressScaleStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }
}

/// The main action: one tap saves the long image on screen to Photos.
struct SaveButton: View {
    enum Status { case ready, busy, saved, disabled }
    let state: Status
    let action: () -> Void
    /// The state before the latest change, read while the new state is first drawn.
    @State private var previous: Status
    @State private var ripples = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(state: Status, action: @escaping () -> Void) {
        self.state = state
        self.action = action
        _previous = State(initialValue: state)
    }

    var body: some View {
        let title: LocalizedStringResource = state == .saved ? "已保存" : "保存到相册"
        let accessibilityTitle: LocalizedStringResource = state == .saved ? "已保存到相册" : "保存到相册"
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    // A ring spreads out once when a save finishes.
                    Circle()
                        .stroke(Theme.success, lineWidth: 2)
                        .keyframeAnimator(initialValue: RippleValue(), trigger: ripples) { ring, value in
                            ring.scaleEffect(value.scale).opacity(value.opacity)
                        } keyframes: { _ in
                            KeyframeTrack(\.scale) {
                                MoveKeyframe(1)
                                CubicKeyframe(1.7, duration: 0.8)
                            }
                            KeyframeTrack(\.opacity) {
                                MoveKeyframe(0.6)
                                LinearKeyframe(0, duration: 0.8)
                            }
                        }
                    Circle().fill(state == .saved ? Theme.success : Theme.accent)
                    // One arrow throughout, so it eases between states instead of blinking.
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 26, weight: .bold))
                        .scaleEffect(state == .busy ? 0.84 : 1)
                        .opacity(state == .saved ? 0 : 1)
                    if state == .busy {
                        BusyRing().padding(6).transition(.opacity)
                    }
                    if state == .saved {
                        WrittenCheck(writes: previous == .busy).transition(.opacity)
                    }
                }
                .foregroundStyle(Theme.onAccent)
                .frame(width: 74, height: 74)
                .shadow(color: (state == .saved ? Theme.success : Theme.accent).opacity(state == .disabled ? 0 : 0.35),
                        radius: 14, y: 6)
                Text(title)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.ink)
                    .id(state == .saved)
                    .transition(.blurReplace)
            }
        }
        .buttonStyle(PressScaleStyle())
        .disabled(state == .disabled || state == .busy)
        .opacity(state == .disabled ? 0.4 : 1)
        .animation(.snappy, value: state)
        .sensoryFeedback(.success, trigger: state == .saved)
        .accessibilityLabel(Text(accessibilityTitle))
        .onChange(of: state) { old, new in
            previous = new
            if old == .busy, new == .saved, !reduceMotion { ripples += 1 }
        }
    }
}

/// The saved check mark. Right after a save it writes itself in; otherwise it is simply there.
private struct WrittenCheck: View {
    @State private var drawn: CGFloat

    init(writes: Bool) { _drawn = State(initialValue: writes ? 0 : 1) }

    var body: some View {
        CheckShape()
            .trim(from: 0, to: drawn)
            .stroke(Theme.onAccent, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            .frame(width: 25, height: 18)
            .onAppear {
                guard drawn < 1 else { return }
                withAnimation(.easeOut(duration: 0.38).delay(0.06)) { drawn = 1 }
            }
    }
}

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

private struct PageDots: View {
    let count: Int
    let selected: Int

    var body: some View {
        if count > 1 {
            HStack(spacing: 6) {
                ForEach(visible, id: \.self) { index in
                    Capsule()
                        .fill(index == selected ? Theme.ink : Theme.tertiaryInk.opacity(0.6))
                        .frame(width: index == selected ? 16 : 6, height: 6)
                }
            }
            .animation(.snappy, value: selected)
            .accessibilityElement()
            .accessibilityLabel("第 \(selected + 1) 组，共 \(count) 组")
        }
    }

    /// At most nine dots, keeping the selected one in view.
    private var visible: [Int] {
        guard count > 9 else { return Array(0..<count) }
        let start = min(max(0, selected - 4), count - 9)
        return Array(start..<(start + 9))
    }
}
