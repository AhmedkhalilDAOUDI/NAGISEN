import SwiftUI
import UIKit
import UserNotifications

enum Theme {
    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
    static let paper = adaptive(0xF9F7F2, 0x1C1B1E)
    static let surface = adaptive(0xFFFCF7, 0x2C2A2F)
    static let ink = adaptive(0x2F322C, 0xF5EDE1)
    static let muted = adaptive(0x686660, 0xC3BAB4)
    static let line = adaptive(0xE2D9CC, 0x403D43)
    static let red = adaptive(0x8B2B49, 0xC85E7C)
    static let accent = adaptive(0x8B2B49, 0x8B2B49)
    // The palette is grey, black and burgundy (macros keep their own colors). `accent` fills controls
    // under white text; `red` draws lines and icons and `accentText` writes words, both lifted in dark
    // mode so they stay readable on the dark paper (3:1 and 6:1).
    static let accentText = adaptive(0x8B2B49, 0xE9A0B2)
        /// Destructive actions: a muted rose instead of the system's alarm red.
    static let danger = adaptive(0xA3364F, 0xD88498)
    static let protein = adaptive(0x377F77, 0x80C9BC)
    static let carbs = adaptive(0xB57726, 0xE1B76E)
    static let fat = adaptive(0x7E6394, 0xBCA2D1)
}

private extension Meal {
    var highlight: Color {
        Theme.red
    }
}

extension Text {
    /// Interface text passed around as a String (titles given to NAGISEN's own components, enum
    /// names): looked up in the String Catalog, shown as it is when there's no translation. Never use
    /// it for what members write, since the lookup also reads Markdown.
    init(ui string: String) { self.init(LocalizedStringKey(string)) }
}

/// Letter spacing for small capitals; none in right-to-left layouts, where Arabic letters must join.
private struct NagisenTracking: ViewModifier {
    let amount: CGFloat
    @Environment(\.layoutDirection) private var direction
    func body(content: Content) -> some View { content.tracking(direction == .rightToLeft ? 0 : amount) }
}

extension View {
    func nagisenTracking(_ amount: CGFloat) -> some View { modifier(NagisenTracking(amount: amount)) }
}

/// The translated form of interface text held in a String, for building other strings with it.
func ui(_ string: String) -> String { String(localized: String.LocalizationValue(string)) }

/// The paper behind every page, with the filament that runs through all of them.
struct NagisenBackdrop: View {
    /// The one sheet all sections share, which rests while a pushed page lies over it with a ribbon of its own.
    var under = false
    var body: some View {
        Theme.paper.overlay { SectionFilament(under: under) }.ignoresSafeArea().allowsHitTesting(false)
            .modifier(BareNavigation())
    }
}

/// A navigation stack lays its own black behind every page, which would dim the filament as pages fade.
private struct BareNavigation: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.containerBackground(.clear, for: .navigation) } else { content }
    }
}

private enum CalorieBalanceStyle {
    static func overage(_ eaten: Int, goal: Int) -> Int { max(0, eaten - goal) }

    static func overflowFraction(_ eaten: Int, goal: Int) -> CGFloat {
        min(CGFloat(overage(eaten, goal: goal)) / CGFloat(max(goal, 1)), 1)
    }

    static func color(_ eaten: Int, goal: Int) -> Color {
        let fraction = Double(overage(eaten, goal: goal)) / Double(max(goal, 1))
        // Under the goal the ring is grey; over it, burgundy that deepens the further it goes.
        if fraction <= 0 { return Theme.muted }
        if fraction < 0.10 { return Theme.accentText }
        if fraction < 0.25 { return Theme.danger }
        return Theme.red
    }
}

extension AppearanceMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

private struct AddContext: Identifiable {
    let id = UUID()
    let date: Date
    let meal: Meal
}

struct ContentView: View {
    @EnvironmentObject private var store: NutritionStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var addContext: AddContext?
    @State private var selectedDate = Date.now
    @StateObject private var navigation = SectionNavigation()
    private var section: MainSection { navigation.selection }
    @State private var showingCoach = MainSection.launchOpensCoach
    @State private var showingIntro = true
    @AppStorage("nagisen.stillArtwork") private var stillArtwork = false
    @AppStorage(OnboardingPlan.doneKey) private var onboarded = false
    @State private var keyboardVisible = false

    var body: some View {
        ZStack {
            NagisenBackdrop(under: true)
            SectionPager(selection: section, drag: navigation.drag) { item in
                selectedSectionView(item)
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .environmentObject(navigation)
            // Keeps the clock readable over a page that scrolls up behind it.
            Color.clear.frame(height: 12)
                .background {
                    LinearGradient(stops: [.init(color: Theme.paper.opacity(0.94), location: 0), .init(color: Theme.paper.opacity(0.86), location: 0.7),
                                           .init(color: Theme.paper.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea(edges: .top)
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .softTopScrollEdgeEffect()
        .overlay(alignment: .bottom) {
            if !keyboardVisible {
                ZStack(alignment: .bottom) {
                    LinearGradient(stops: [.init(color: Theme.paper.opacity(0), location: 0),
                                           .init(color: Theme.paper.opacity(0.53), location: 0.50),
                                           .init(color: Theme.paper.opacity(0.65), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 130)
                        .ignoresSafeArea(edges: .bottom)
                        .allowsHitTesting(false)
                    BottomGlassMenu(section: section, onSelect: selectSection, onOpenCoach: { showingCoach = true })
                }
            }
        }
        .overlay {
            if !onboarded { OnboardingView { withAnimation(.smooth(duration: 0.5)) { onboarded = true } } }
        }
        .overlay {
            if showingIntro && !reduceMotion && !stillArtwork { LaunchIntroView { showingIntro = false }.ignoresSafeArea() }
        }
        // Someone who already has history (an update, or a restored backup) never sees setup.
        .onAppear {
            if stillArtwork || reduceMotion { showingIntro = false }
            ParticleField.shared.travel(to: place, animated: false)
            if !onboarded && OnboardingPlan.hasHistory(store) { onboarded = true }
        }
        .onChange(of: showingCoach) { ParticleField.shared.travel(to: place, animated: !reduceMotion) }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            navigation.keyboardVisible = true
            keyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            navigation.keyboardVisible = false
            keyboardVisible = false
        }
        .background { Theme.paper.ignoresSafeArea() }
        .toolbarBackground(.hidden, for: .navigationBar)
        .tint(Theme.accentText)
        .preferredColorScheme(store.appearance.colorScheme)
        .sheet(isPresented: $showingCoach) {
            DeepSeekChatView(bottomMenuVisible: false, onClose: { showingCoach = false })
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $addContext) { context in
            NavigationStack {
                FoodSearchView(date: context.date, initialMeal: context.meal)
            }
        }
    }

    /// Where the filament belongs: the sections in the menu's order, then the coach.
    private var place: Int {
        showingCoach ? MainSection.allCases.count : MainSection.allCases.firstIndex(of: section) ?? 0
    }

    @ViewBuilder private func selectedSectionView(_ section: MainSection) -> some View {
        switch section {
        case .dashboard:
            HomeView(date: $selectedDate) { meal in
                addContext = AddContext(date: selectedDate, meal: meal)
            }
        case .grocery:
            NavigationStack { GroceryPlannerView(showBackButton: false) }
        case .workouts:
            WorkoutMusicView { selectSection(.hyrox) }
        case .hyrox:
            HybridTrainingView()
        case .feed:
            SocialFeedView()
        }
    }

    private func selectSection(_ next: MainSection) {
        navigation.select(next, reduceMotion: reduceMotion)
    }
}

/// Only root scroll surfaces opt in. A pushed chart, map, editor or sheet
/// owns its gestures independently of the section pager.
struct SectionSwipe {
    static func destination(from page: MainSection, movement: CGSize, rtl: Bool) -> MainSection? {
        guard abs(movement.width) >= 16, abs(movement.width) > abs(movement.height) * 1.6 else { return nil }
        let delta = (movement.width < 0) != rtl ? 1 : -1
        let index = page.index + delta
        return MainSection.allCases.indices.contains(index) ? MainSection.allCases[index] : nil
    }

    static func commits(distance: CGFloat, predicted: CGFloat, width: CGFloat) -> Bool {
        // A decisive flick back toward the origin cancels even after crossing
        // the normal threshold. Ignore small changes in the velocity estimate.
        guard width > 0, distance > 0,
              !(predicted < distance - width * 0.18 && predicted < width * 0.16) else { return false }
        return distance > width * 0.29 || (distance > 36 && predicted > width * 0.48)
    }
}

private struct ReservedGestures: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value += nextValue() }
}

extension View {
    /// Reserve the initial touch for local editing or horizontal scrolling.
    func reservesSectionDrag() -> some View {
        background(GeometryReader { proxy in
            Color.clear.preference(key: ReservedGestures.self, value: [proxy.frame(in: .global)])
        })
    }

    func sectionSurface() -> some View { modifier(SectionSurface()) }
}

private struct SectionSurface: ViewModifier {
    @EnvironmentObject private var navigation: SectionNavigation
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var excluded: [CGRect] = []
    @State private var width: CGFloat = 0
    @State private var rejected = false
    @State private var paging = false
    @State private var releasing = false
    @GestureState private var dragging = false

    func body(content: Content) -> some View {
        content
            // Disabling the page is what lets go of a pressed button. One frame is enough;
            // for the length of the swipe it would grey the page out.
            .disabled(releasing)
            .background(Color.clear.modifier(BareNavigation()))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onPreferenceChange(ReservedGestures.self) { excluded = $0 }
            .simultaneousGesture(DragGesture(minimumDistance: 18, coordinateSpace: .global)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { drag in
                    guard !rejected, width > 0 else { return }
                    if !paging {
                        let point = drag.startLocation
                        guard !excluded.contains(where: { $0.insetBy(dx: -6, dy: -6).contains(point) }),
                              let next = SectionSwipe.destination(from: navigation.selection, movement: drag.translation,
                                                                  rtl: direction == .rightToLeft) else {
                            rejected = true
                            return
                        }
                        paging = navigation.begin(next, sign: drag.translation.width < 0 ? -1 : 1)
                        releasing = paging
                    }
                    guard paging else { return }
                    navigation.move(drag.translation.width / width, reduceMotion: reduceMotion)
                }
                .onEnded { drag in
                    defer { rejected = false }
                    guard paging else { return }
                    navigation.finish(commit: SectionSwipe.commits(distance: drag.translation.width * navigation.sign,
                        predicted: drag.predictedEndTranslation.width * navigation.sign, width: width), reduceMotion: reduceMotion)
                })
            .task(id: releasing) {
                guard releasing else { return }
                try? await Task.sleep(for: .milliseconds(16))
                releasing = false
            }
            .onChange(of: dragging) { _, active in
                if !active {
                    // Still being dragged: the system took the touch away.
                    if paging { navigation.finish(commit: false, reduceMotion: reduceMotion) }
                    paging = false
                    rejected = false
                }
            }
    }
}

/// Only the pager observes the fraction. The content and particle clock don't
/// subscribe to drag samples and the adjacent page exists only during a swipe.
@MainActor final class SectionNavigation: ObservableObject {
    @Published private(set) var selection = MainSection.launchSection
    // Keep the high frequency state separate from selection.
    let drag = SectionDrag()
    var neighbor: MainSection? { drag.neighbor }
    var sign: CGFloat { drag.sign }
    /// The finger has let go and the pages are gliding into place.
    private(set) var settling = false
    var keyboardVisible = false
    private var generation = 0

    /// A new swipe may start before the last one has settled.
    @discardableResult func begin(_ next: MainSection, sign: CGFloat) -> Bool {
        guard !keyboardVisible, neighbor == nil || settling else { return false }
        generation += 1
        settling = false
        drag.sign = sign
        drag.fraction = 0
        drag.neighbor = next
        return true
    }

    func move(_ amount: CGFloat, reduceMotion: Bool) {
        guard var neighbor, !settling else { return }
        // A drag can cross its starting point without lifting. Swap only the
        // adjacent page, keeping the selected view and the shared ribbon alive.
        if amount * sign < -0.04 {
            let opposite = 2 * selection.index - neighbor.index
            if MainSection.allCases.indices.contains(opposite) {
                neighbor = MainSection.allCases[opposite]
                drag.neighbor = neighbor
                drag.sign = -sign
            }
        }
        let progress = min(1, max(0, amount * sign))
        drag.fraction = progress
        if !reduceMotion {
            ParticleField.shared.follow(Double(selection.index) + Double(neighbor.index - selection.index) * progress)
        }
    }

    func finish(commit: Bool, reduceMotion: Bool) {
        guard !settling, let neighbor else { return }
        settling = true
        if commit {
            // The new page is the selected one from here on, so it answers touches while it glides in.
            // Seen from there, the page it replaces is the neighbour, just as far away on the other side.
            drag.neighbor = selection
            drag.sign = -drag.sign
            drag.fraction = 1 - drag.fraction
            selection = neighbor
        }
        ParticleField.shared.travel(to: selection.index, animated: !reduceMotion)
        let current = generation
        // A short correction should settle sooner than a full page.
        let duration = reduceMotion ? 0.12 : 0.13 + 0.105 * Double(drag.fraction)
        withAnimation(.timingCurve(0.22, 0.72, 0.32, 1, duration: duration), completionCriteria: .logicallyComplete) {
            drag.fraction = 0
        } completion: {
            guard self.generation == current else { return }
            self.drag.neighbor = nil
            self.settling = false
        }
    }

    func select(_ next: MainSection, reduceMotion: Bool) {
        guard next != selection || neighbor != nil else { return }
        generation += 1
        settling = false
        drag.neighbor = nil
        drag.fraction = 0
        ParticleField.shared.travel(to: next.index, animated: !reduceMotion)
        withAnimation(.easeInOut(duration: reduceMotion ? 0.12 : 0.23)) { selection = next }
    }
}

@MainActor final class SectionDrag: ObservableObject {
    @Published var neighbor: MainSection?
    @Published var fraction: CGFloat = 0
    var sign: CGFloat = 1
}

struct SectionPager<Page: View>: View {
    let selection: MainSection
    @ObservedObject var drag: SectionDrag
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewBuilder let page: (MainSection) -> Page

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                ForEach([selection, drag.neighbor].compactMap { $0 }) { item in
                    let active = item == selection
                    let position = active ? drag.fraction : drag.fraction - 1
                    page(item)
                        .environment(\.sectionIsSelected, active)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .allowsHitTesting(active)
                        .accessibilityHidden(!active)
                        .offset(x: reduceMotion ? 0 : position * drag.sign * proxy.size.width)
                        .opacity(reduceMotion ? 1 - abs(position) : 1)
                        .transition(.opacity)
                }
            }
        }
    }
}

private struct SectionSelection: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var sectionIsSelected: Bool {
        get { self[SectionSelection.self] }
        set { self[SectionSelection.self] = newValue }
    }
}

private struct ClearSurface<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color
    var panel = false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    @ViewBuilder func body(content: Content) -> some View {
        if opaque || contrast == .increased {
            content.background(Theme.surface, in: shape)
                .overlay(shape.stroke(Theme.ink.opacity(0.62), lineWidth: 1).allowsHitTesting(false))
        } else if panel {
            // Static content groups stay clear without stacking multiple glass layers.
            content.background(Theme.ink.opacity(0.035), in: shape)
                .background(tint, in: shape)
                .overlay(shape.stroke(Theme.ink.opacity(0.10), lineWidth: 0.5).allowsHitTesting(false))
        } else if #available(iOS 26, *) {
            content.glassEffect(.clear.tint(tint), in: shape)
        } else {
            content.background(Theme.paper.opacity(0.16), in: shape)
                .background(tint, in: shape)
                .overlay(shape.stroke(Theme.ink.opacity(0.20), lineWidth: 0.7).allowsHitTesting(false))
        }
    }
}

/// A few soft reflections confined to the existing glass edge. The containing
/// control never participates in the timeline or changes its hit rectangle.
struct GlassReflection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var phase
    @Environment(\.sectionIsSelected) private var selected
    @Environment(\.exportsStill) private var exporting
    @AppStorage("nagisen.stillArtwork") private var still = false
    @State private var visible = false
    var tint = Theme.accentText
    var offset = 0.0

    struct Glint {
        let position: Double
        let opacity: Double
        let width: Double
    }

    static func sample(_ index: Int, time: Double) -> Glint {
        let i = Double(index)
        let angle = time * (0.52 + i * 0.07) + i * 2.3
        return Glint(position: 0.32 + i * 0.18 + 0.065 * sin(angle),
                     opacity: 0.095 + 0.052 * sin(1.23 * angle + i),
                     width: 0.13 + 0.025 * cos(angle * 0.81))
    }

    var body: some View {
        if !reduceMotion && !still && !opaque && !exporting && selected && contrast == .standard {
            if #available(iOS 18, *) {
                light.onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
            } else {
                light
            }
        }
    }

    private var light: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 10, paused: phase != .active || !visible)) { _ in
            let time = CACurrentMediaTime() + offset
            Canvas { context, size in
                for i in 0..<3 {
                    let glint = Self.sample(i, time: time)
                    let x = size.width * glint.position
                    let radius = size.width * glint.width
                    let gradient = Gradient(colors: [.clear, tint.opacity(glint.opacity), .clear])
                    context.fill(Path(CGRect(origin: .zero, size: size)),
                                 with: .linearGradient(gradient, startPoint: CGPoint(x: x - radius, y: 0),
                                                       endPoint: CGPoint(x: x + radius, y: 0)))
                }
            }
        }
        .frame(maxWidth: 108).frame(height: 1.25)
        .allowsHitTesting(false).accessibilityHidden(true)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

private struct BottomGlassMenu: View {
    let section: MainSection
    let onSelect: (MainSection) -> Void
    let onOpenCoach: () -> Void
    @Namespace private var selectionAnimation

    private func isCurrent(_ item: MainSection) -> Bool { section == item }

    var body: some View {
        HStack(spacing: 8) {
            tabs
            coachButton
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    /// The AI coach, one tap away from every screen; it opens over whatever you're doing.
    private var coachButton: some View {
        Button(action: onOpenCoach) {
            Image(systemName: "sparkles")
                .font(.system(size: 21, weight: .regular))
                .foregroundStyle(Theme.accentText)
                .frame(width: 58, height: 58)
                .background { glass(Circle()) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("NAGISEN AI coach")
    }

    @ViewBuilder
    private func glass<S: InsettableShape>(_ shape: S) -> some View {
        Color.clear.nagisenGlass(in: shape)
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(MainSection.bottomSections) { item in
                Button {
                    onSelect(item)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 21, weight: isCurrent(item) ? .semibold : .regular))
                            .frame(height: 24)
                        Text(item.name)
                            .font(.system(size: 10, weight: isCurrent(item) ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .foregroundStyle(isCurrent(item) ? Theme.accentText : Theme.ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: 53)
                    .background {
                        if isCurrent(item) {
                            Capsule()
                                .fill(Theme.accent.opacity(0.13))
                                .overlay(Capsule().strokeBorder(Theme.accentText.opacity(0.28), lineWidth: 0.7))
                                .overlay(alignment: .top) { GlassReflection().padding(.top, 1) }
                                .matchedGeometryEffect(id: "selectedSection", in: selectionAnimation)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.name)
                .accessibilityIdentifier("section." + item.rawValue)
                .accessibilityAddTraits(isCurrent(item) ? .isSelected : [])
            }
        }
        .padding(.horizontal, 5)
        .padding(.top, 5)
        .padding(.bottom, 5)
        .background { glass(Capsule()) }
    }
}

enum MainSection: String, CaseIterable, Identifiable {
    case dashboard, grocery, workouts, hyrox, feed
    var id: Self { self }
    static let bottomSections = allCases
    var index: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    /// Dashboard. Debug builds launched with `-NAGISENSection feed` (or grocery, workouts, hyrox)
    /// open on that tab instead, so screens can be captured without tapping; `ai` opens the coach.
    static var launchSection: MainSection {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-NAGISENSection"), index + 1 < arguments.count,
           let section = MainSection(rawValue: arguments[index + 1]) {
            return section
        }
        #endif
        return .dashboard
    }

    static var launchOpensCoach: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-NAGISENSection"), index + 1 < arguments.count {
            return arguments[index + 1] == "ai"
        }
        #endif
        return false
    }
    var name: String {
        switch self {
        case .dashboard: String(localized: "Dashboard")
        case .grocery: String(localized: "Lab")
        case .workouts: String(localized: "Workouts")
        case .hyrox: "HYROX"
        case .feed: String(localized: "Feed")
        }
    }
    var symbol: String {
        switch self {
        case .dashboard: "square.grid.2x2"
        case .grocery: "basket"
        case .workouts: "figure.run"
        case .hyrox: "stopwatch"
        case .feed: "person.2"
        }
    }
}

private struct HomeView: View {
    @EnvironmentObject private var store: NutritionStore
    @AppStorage(OnboardingPlan.tracksCreatineKey) private var tracksCreatine = true
    @EnvironmentObject private var health: HealthManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingCalendar = false
    @State private var showingProfile = false
    @State private var showingDojo = false
    @State private var diary = false
    @State private var diaryFood: AddContext?
    @Binding var date: Date
    let onAdd: (Meal) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(spacing: 5) {
                        HStack(spacing: 8) {
                            Circle().fill(Theme.red).frame(width: 10, height: 10)
                            Text("NAGISEN").font(.caption.weight(.semibold)).nagisenTracking(3)
                            Spacer()
                            HStack(spacing: -5) {
                                Familiar.whenEnabled {
                                    Button { showingDojo = true } label: {
                                        DojoIcon()
                                            .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                                            .frame(width: 18, height: 16)
                                            .frame(width: 34, height: 34)
                                            .frame(width: 44, height: 44)
                                            .contentShape(Circle())
                                    }
                                    .accessibilityLabel("Kuro’s dojo")
                                }
                                Button {
                                    store.appearance = colorScheme == .dark ? .light : .dark
                                } label: {
                                    Image(systemName: colorScheme == .dark ? "moon.fill" : "sun.max.fill")
                                        .font(.system(size: 17, weight: .regular))
                                        .frame(width: 34, height: 34)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Circle())
                                }
                                .accessibilityLabel(colorScheme == .dark ? "Turn off dark mode" : "Turn on dark mode")
                                Button { showingProfile = true } label: {
                                    Image(systemName: "person.crop.circle")
                                        .font(.system(size: 16, weight: .medium))
                                        .frame(width: 34, height: 34)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Circle())
                                }
                                .accessibilityLabel("You")
                            }
                        }.buttonStyle(.plain)
                        Button { showingCalendar = true } label: {
                            HStack {
                                Text(Calendar.current.isDateInToday(date) ? String(localized: "Today") : date.formatted(.dateTime.month(.abbreviated).day()))
                                    .font(.system(size: 39, design: .serif))
                                Image(systemName: "chevron.down").font(.caption)
                                Spacer()
                                Text(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                                    .font(.subheadline.weight(.medium)).foregroundStyle(Theme.accentText)
                            }.frame(minHeight: 44)
                        }.buttonStyle(.plain)
                        .accessibilityLabel("Choose calendar day")
                        .accessibilityValue(date.formatted(date: .complete, time: .omitted))
                        .accessibilityAdjustableAction { direction in shiftDate(direction == .increment ? 1 : -1) }
                    }.padding(.horizontal, 23)
                    VStack(spacing: 12) {
                        CalorieCard(date: date)
                        MacroCard(date: date).padding(.bottom, 6)
                        Divider()
                        WaterCard(date: date)
                        Divider()
                        DayCompletion(date: date)
                        HStack(spacing: 10) {
                            Button { diary = true } label: { Label("Diary", systemImage: "book") }
                                .buttonStyle(GlowButton())
                            Button {
                                let hour = Calendar.current.component(.hour, from: Date.now)
                                onAdd(hour < 11 ? .breakfast : hour < 16 ? .lunch : hour < 21 ? .dinner : .snacks)
                            } label: { Label("Log food", systemImage: "plus") }
                                .buttonStyle(GlowButton(primary: true))
                        }
                    }.padding(.horizontal, 23)
                    HStack {
                        Button { shiftDate(-1) } label: { Image(systemName: "chevron.backward").frame(width: 44, height: 44) }
                            .accessibilityLabel("Previous day")
                        NavigationLink { HealthView() } label: {
                            Label(health.steps.map { "\($0.formatted()) steps" } ?? String(localized: "Connect steps"), systemImage: "figure.walk")
                                .font(.subheadline).frame(minHeight: 44)
                        }
                        Spacer()
                        if store.streakSnapshot(asOf: date).activeStreak > 0 {
                            ShareCardButton {
                                let s = store.streakSnapshot(asOf: date)
                                return ShareCards.streak(days: s.activeStreak, longest: s.longestStreak)
                            }
                        }
                        ShareCardButton { ShareCards.day(store, on: date) }
                        Button { shiftDate(1) } label: { Image(systemName: "chevron.forward").frame(width: 44, height: 44) }
                            .disabled(Calendar.current.isDateInToday(date)).accessibilityLabel("Next day")
                    }.padding(.horizontal, 14).padding(.top, 122)
                    Familiar.whenEnabled { FamiliarCard().padding(.horizontal, 18) }
                    if tracksCreatine {
                        SupplementsCard(date: date)
                            .padding(.horizontal, 18)
                    }
                    CaffeineCard(date: date)
                        .padding(.horizontal, 18)
                    CostCard(date: date)
                        .padding(.horizontal, 18)
                    HStack {
                        Text("Meals").font(.system(size: 25, design: .serif))
                        Spacer()
                        Text(date.formatted(.dateTime.month(.abbreviated).day()).uppercased())
                            .font(.caption2.weight(.semibold)).nagisenTracking(2).foregroundStyle(Theme.muted)
                    }
                    .padding(.horizontal, 18)
                    ForEach(Meal.allCases) { meal in
                        MealCard(meal: meal, date: date) { onAdd(meal) }
                            .padding(.horizontal, 18)
                    }
                }
                .foregroundStyle(Theme.ink)
                .padding(.top, 2)
                .padding(.bottom, 130)
            }
            .sectionSurface()
            .scrollClipDisabled()
            .softTopScrollEdgeEffect()
            .scrollIndicators(.hidden)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showingCalendar) {
                CalendarLogView(date: $date)
            }
            .sheet(isPresented: $diary) {
                DiaryView(date: $date) { day, meal in diaryFood = AddContext(date: day, meal: meal) }
                    .presentationDragIndicator(.visible)
                    .sheet(item: $diaryFood) { context in
                        NavigationStack { FoodSearchView(date: context.date, initialMeal: context.meal) }
                    }
            }
            .fullScreenCover(isPresented: $showingDojo) { Familiar.whenEnabled { DojoView() } }
            .sheet(isPresented: $showingProfile) {
                ProfileView()
            }
        }
    }

    private func shiftDate(_ days: Int) {
        let calendar = Calendar.current
        guard let next = calendar.date(byAdding: .day, value: days, to: date),
              calendar.startOfDay(for: next) <= calendar.startOfDay(for: .now) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
            date = next
        }
    }
}

struct DailyGuidanceCard: View {
    @EnvironmentObject private var store: NutritionStore
    @EnvironmentObject private var health: HealthManager

    private struct Cue: Identifiable {
        let title: String
        let detail: String
        let symbol: String
        var id: String { title }
    }

    private var cues: [Cue] {
        let today = Date.now
        let totals = store.totals(on: today)
        let remaining = store.goals(on: today).calories - totals.calories
        let proteinLeft = max(0, store.goals(on: today).protein - Int(totals.protein.rounded()))
        var result: [Cue] = []

        if totals.calories > 0 && proteinLeft >= 20 && remaining >= 150 {
            let eatenNames = Set(store.entries(on: today).map { $0.food.name.lowercased() })
            let candidates = store.recentFoods().filter {
                $0.protein >= 15 && $0.calories <= remaining && $0.calories > 0 &&
                !eatenNames.contains($0.name.lowercased())
            }
            if let food = candidates.first {
                result.append(Cue(title: String(localized: "A familiar protein pick"),
                                  detail: String(localized: "\(food.name) gives about \(Int(food.protein.rounded())) g protein for \(food.calories) kcal per serving."),
                                  symbol: "fork.knife"))
            } else {
                result.append(Cue(title: String(localized: "Room for protein"),
                                  detail: String(localized: "About \(proteinLeft) g remains toward your protein goal today."),
                                  symbol: "circle.dotted"))
            }
        }

        let calendar = Calendar.current
        let weekStart = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: today)) ?? today
        let trainedDays = Set(store.workouts.filter { $0.date >= weekStart }.map { store.dayKey($0.date) }).count
        if trainedDays >= 2 {
            result.append(Cue(title: String(localized: "Your training rhythm"),
                              detail: String(localized: "You logged workouts on \(trainedDays) of the last 7 days. Keep the streak yours."),
                              symbol: "figure.run"))
        } else if let steps = health.steps, steps > 0 {
            result.append(Cue(title: String(localized: "Movement is adding up"),
                              detail: String(localized: "\(steps.formatted()) steps so far today, from Apple Health."),
                              symbol: "figure.walk"))
        }

        if UserDefaults.standard.object(forKey: OnboardingPlan.tracksCreatineKey) as? Bool ?? true,
           calendar.component(.hour, from: today) >= 18,
           case let left = store.supplements.filter({ !store.supplementTaken($0, on: today) }).compactMap(Supplement.find),
           !left.isEmpty {
            result.append(Cue(title: String(localized: "Evening check-in"),
                              detail: String(localized: "Not checked off yet today: \(left.map(\.name).formatted(.list(type: .and)))."),
                              symbol: "checkmark.circle"))
        }

        if result.isEmpty {
            let pastDays = Set(store.entries.filter { $0.date < calendar.startOfDay(for: today) }
                .map { store.dayKey($0.date) }).count
            if pastDays > 0 && totals.calories == 0 {
                result.append(Cue(title: String(localized: "Start with what you know"),
                                  detail: String(localized: "Your recent foods are ready on Dashboard for a quick first entry today."),
                                  symbol: "clock.arrow.circlepath"))
            } else {
                result.append(Cue(title: String(localized: "Your day, in focus"),
                                  detail: String(localized: "Log a meal or workout and NAGISEN will spot useful patterns here."),
                                  symbol: "sparkle.magnifyingglass"))
            }
        }
        return Array(result.prefix(2))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("TODAY'S INSIGHTS")
                    .font(.caption2.weight(.semibold)).nagisenTracking(2)
                    .foregroundStyle(Theme.muted)
                Spacer()
                Image(systemName: "sparkles").foregroundStyle(Theme.accentText)
            }
            ForEach(cues) { cue in
                HStack(alignment: .top, spacing: 11) {
                    Image(systemName: cue.symbol)
                        .font(.subheadline)
                        .foregroundStyle(Theme.accentText)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ui: cue.title).font(.subheadline.weight(.semibold))
                        Text(ui: cue.detail).font(.caption).foregroundStyle(Theme.muted)
                    }
                }
            }
            Text("Based on your NAGISEN logs and permitted Health data · on this iPhone")
                .font(.system(size: 10)).foregroundStyle(Theme.muted)
        }
        .cardStyle()
    }
}

private struct CalendarLogView: View {
    @EnvironmentObject private var store: NutritionStore
    @Environment(\.dismiss) private var dismiss
    @Binding var date: Date
    @State private var displayedMonth: Date

    init(date: Binding<Date>) {
        self._date = date
        let selected = date.wrappedValue
        self._displayedMonth = State(initialValue: Calendar.current.date(
            from: Calendar.current.dateComponents([.year, .month], from: selected)) ?? selected)
    }

    private var monthDays: [Date?] {
        let calendar = Calendar.current
        guard let range = calendar.range(of: .day, in: .month, for: displayedMonth) else { return [] }
        let leading = (calendar.component(.weekday, from: displayedMonth) + 5) % 7
        let dates = range.compactMap { calendar.date(byAdding: .day, value: $0 - 1, to: displayedMonth) }
        return Array(repeating: nil, count: leading) + dates.map(Optional.some)
    }

    private var canGoForward: Bool {
        Calendar.current.compare(displayedMonth, to: .now, toGranularity: .month) == .orderedAscending
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    NagisenHeader("Calendar & logs", subtitle: String(localized: "Your days, in view."), symbol: "xmark", onBack: { dismiss() })
                    VStack(spacing: 17) {
                        HStack {
                            Button { shiftMonth(-1) } label: { Image(systemName: "chevron.left") }
                                .accessibilityLabel("Previous month")
                            Spacer()
                            Text(displayedMonth.formatted(.dateTime.month(.wide).year()))
                                .font(.system(size: 21, design: .serif))
                            Spacer()
                            Button { shiftMonth(1) } label: { Image(systemName: "chevron.right") }
                                .disabled(!canGoForward)
                                .accessibilityLabel("Next month")
                        }
                        HStack {
                            ForEach(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], id: \.self) { day in
                                Text(ui: day).font(.caption2.weight(.medium)).foregroundStyle(Theme.muted)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 10) {
                            ForEach(0..<monthDays.count, id: \.self) { index in
                                if let day = monthDays[index] {
                                    Button { date = day } label: {
                                        CalendarDayCell(day: day, selected: Calendar.current.isDate(day, inSameDayAs: date))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(day > .now)
                                } else {
                                    Color.clear.frame(height: 69)
                                }
                            }
                        }
                        HStack {
                            Text("Rings show calorie goal progress. Checks mark finished days.")
                                .font(.caption).foregroundStyle(Theme.muted)
                            Spacer()
                            Button("Today") {
                                date = .now
                                displayedMonth = Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: .now)) ?? .now
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                    .tint(Theme.accentText)
                    .padding(16)
                    .nagisenPanel(cornerRadius: 18)
                    let entries = store.entries(on: date)
                    Text("\(date.formatted(.dateTime.weekday(.wide).month(.wide).day())) · \(store.totals(on: date).calories) kcal")
                        .font(.system(size: 20, design: .serif))
                    if entries.isEmpty {
                        Text("No food logged for this day")
                            .foregroundStyle(Theme.muted)
                            .cardStyle()
                    } else {
                        ForEach(Meal.allCases) { meal in
                            let items = entries.filter { $0.meal == meal }
                            if !items.isEmpty {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(ui: meal.rawValue).font(.system(size: 18, design: .serif))
                                    ForEach(items) { item in
                                        HStack {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(item.food.name)
                                                Text(item.portionDescription).font(.caption).foregroundStyle(Theme.muted)
                                            }
                                            Spacer()
                                            Text("\(item.calories) kcal").foregroundStyle(Theme.muted)
                                        }
                                    }
                                }
                                .cardStyle()
                            }
                        }
                    }
                    let workouts = store.workouts.filter { Calendar.current.isDate($0.date, inSameDayAs: date) }
                    if !workouts.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Workouts").font(.system(size: 18, design: .serif))
                            ForEach(workouts) { workout in
                                HStack {
                                    Text(ui: workout.activity)
                                    Spacer()
                                    Text("\(workout.minutes) min").foregroundStyle(Theme.muted)
                                    ShareCardButton { ShareCards.workout(workout) }
                                }
                            }
                        }
                        .cardStyle()
                    }
                }
                .foregroundStyle(Theme.ink)
                .padding(20)
            }
            .background(NagisenBackdrop())
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func shiftMonth(_ value: Int) {
        if let next = Calendar.current.date(byAdding: .month, value: value, to: displayedMonth) {
            displayedMonth = next
        }
    }
}

private struct CalendarDayCell: View {
    @EnvironmentObject private var store: NutritionStore
    let day: Date
    let selected: Bool

    var body: some View {
        let eaten = store.totals(on: day).calories
        let available = store.goals(on: day).calories
        let hasLogs = !store.entries(on: day).isEmpty
        // A tick means the day is finished, which is what the streak counts — not merely that
        // food was entered. Migrated days carry the tick with no food, and they belong here too.
        let finished = store.isLoggingComplete(on: day)
        let progress = min(CGFloat(eaten) / CGFloat(max(available, 1)), 1)
        let overage = CalorieBalanceStyle.overage(eaten, goal: available)
        VStack(spacing: 4) {
            Text("\(Calendar.current.component(.day, from: day))")
                .font(.caption.weight(selected ? .bold : .medium))
                .foregroundStyle(selected ? Theme.accentText : Theme.ink)
            ZStack {
                Circle().stroke(Theme.line, lineWidth: 4)
                Circle().trim(from: 0, to: progress)
                    .stroke(overage > 0 ? CalorieBalanceStyle.color(eaten, goal: available).opacity(0.45) : Theme.red,
                            style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if overage > 0 {
                    Circle().trim(from: 0, to: CalorieBalanceStyle.overflowFraction(eaten, goal: available))
                        .stroke(CalorieBalanceStyle.color(eaten, goal: available),
                                style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(6)
                }
                if overage > 0 {
                    Image(systemName: "plus")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(CalorieBalanceStyle.color(eaten, goal: available))
                } else if finished {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Theme.accentText)
                }
            }
            .frame(width: 36, height: 36)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 65)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Theme.red : .clear, lineWidth: 1.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(day.formatted(date: .abbreviated, time: .omitted)), \(eaten) calories\(overage > 0 ? ", \(overage) calories over goal" : (finished ? ", finished logging" : (hasLogs ? ", food logged" : "")))")
    }
}

private struct CalorieCard: View {
    @EnvironmentObject private var store: NutritionStore
    let date: Date
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let eaten = store.totals(on: date).calories
        let goal = store.goals(on: date).calories
        let bonus = store.weeklyCalorieBonus(on: date)
        let progress = min(1, max(0, CGFloat(eaten) / CGFloat(max(goal, 1))))
        let size: CGFloat = typeSize.isAccessibilitySize ? 196 : 250
        VStack(spacing: 6) {
            ZStack {
                Afterglow(.ring)
                Circle().stroke(Theme.line, lineWidth: 1.6)
                Circle().trim(from: 0, to: progress)
                    .stroke(Theme.accentText, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if eaten > goal {
                    Circle().trim(from: 0, to: CalorieBalanceStyle.overflowFraction(eaten, goal: goal))
                        .stroke(Theme.danger, lineWidth: 3).rotationEffect(.degrees(-90)).padding(5)
                }
                Circle().fill(Theme.ink).frame(width: 7, height: 7)
                    .offset(y: -size/2).rotationEffect(.degrees(Double(progress)*360))
                if !typeSize.isAccessibilitySize { balance(eaten, goal).frame(width: 175) }
            }.frame(width: size, height: size)
            if typeSize.isAccessibilitySize { balance(eaten, goal) }
            if bonus > 0 { Text("Bonus calories · \(bonus) kcal").font(.caption).foregroundStyle(Theme.muted) }
        }.frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func balance(_ eaten: Int, _ goal: Int) -> some View {
        VStack(spacing: 3) {
            Image(systemName: "flame.fill").foregroundStyle(Theme.accentText).font(.title3).accessibilityHidden(true)
            Text(abs(goal - eaten).formatted())
                .font(.system(size: 61, design: .serif)).minimumScaleFactor(0.55).lineLimit(1)
            Text(eaten > goal ? "kcal over goal" : "kcal remaining").font(.subheadline)
            Text("\(eaten.formatted()) of \(goal.formatted()) eaten")
                .font(.caption).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
    }
}

private struct DayCompletion: View {
    @EnvironmentObject private var store: NutritionStore
    @Environment(\.dynamicTypeSize) private var typeSize
    let date: Date
    @State private var showingStreakAudit = false
    @State private var celebrating = false

    var body: some View {
        let streak = store.streakSnapshot(asOf: date)
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            Button { showingStreakAudit = true } label: {
                HStack {
                    Image(systemName: "flame").foregroundStyle(Theme.accentText)
                    Text("\(streak.activeStreak)-day streak")
                }.font(.subheadline).frame(minHeight: 44)
            }.buttonStyle(.plain).accessibilityHint("Verify streak")
            Spacer(minLength: 0)
            Toggle(isOn: Binding(
                get: { store.isLoggingComplete(on: date) },
                set: { done in
                    store.setLoggingComplete(done, on: date)
                    if done && Calendar.current.isDateInToday(date) { celebrating = true }
                }
            )) { Text("Done Logging").font(.caption).foregroundStyle(Theme.muted) }
                .reservesSectionDrag()
                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
                .tint(Theme.accentText)
                .disabled(Calendar.current.startOfDay(for: date) > Calendar.current.startOfDay(for: .now))
        }
        .sensoryFeedback(.success, trigger: streak.activeStreak) { old, new in new > old }
        .sheet(isPresented: $showingStreakAudit) {
            StreakAuditView().environmentObject(store)
        }
        .fullScreenCover(isPresented: $celebrating) {
            StreakCelebrationView(streak: store.streakSnapshot(asOf: date).activeStreak, date: date)
                .environmentObject(store)
                .presentationBackground(.black.opacity(0.5))
        }
        #if DEBUG
        .onAppear {
            // Test-only: lets the audit be captured without tapping through the UI.
            if ProcessInfo.processInfo.arguments.contains("-NAGISENOpenAudit") {
                showingStreakAudit = true
            }
            if ProcessInfo.processInfo.arguments.contains("-NAGISENCelebrate") { celebrating = true }
        }
        #endif
    }
}

private struct MacroCard: View {
    @EnvironmentObject private var store: NutritionStore
    @Environment(\.dynamicTypeSize) private var typeSize
    let date: Date

    var body: some View {
        let totals = store.totals(on: date)
        VStack(alignment: .leading, spacing: 17) {
            // Side by side normally; stacked at accessibility text sizes so the columns never collide.
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
            layout {
                MacroRow(name: "Protein", amount: totals.protein, goal: store.goals(on: date).protein, color: Theme.protein)
                MacroRow(name: "Carbs", amount: totals.carbs, goal: store.goals(on: date).carbs, color: Theme.carbs)
                MacroRow(name: "Fat", amount: totals.fat, goal: store.goals(on: date).fat, color: Theme.fat)
            }
            if totals.incompleteMacroEntries > 0 {
                Text("\(totals.incompleteMacroEntries) food entry has missing macro data; these totals may be low.")
                    .font(.caption2).foregroundStyle(Theme.accentText)
            }
        }
    }
}

private struct WaterCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var store: NutritionStore
    @State private var showingDetails = false
    let date: Date

    var body: some View {
        let total = store.waterTotal(on: date)
        let goal = max(store.waterGoalML, 1)
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            Button { showingDetails = true } label: {
                HStack(spacing: 7) {
                    Image(systemName: "drop.fill").foregroundStyle(Theme.accentText)
                    Text("Water")
                    Text("\(total.formatted()) / \(goal.formatted()) ml").foregroundStyle(Theme.muted)
                }.font(.subheadline).frame(minHeight: 44)
            }.buttonStyle(.plain).accessibilityHint("Open hydration history and goals")
            Spacer(minLength: 0)
            Button("+ 250 ml") { store.addWater(250, on: date) }
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accentText)
                .frame(minHeight: 44)
        }
        .sheet(isPresented: $showingDetails) {
            NavigationStack { WaterDetailView(date: date) }
        }
    }
}

private struct WaterDetailView: View {
    @EnvironmentObject private var store: NutritionStore
    @Environment(\.dismiss) private var dismiss
    let date: Date
    @State private var amount = ""
    @State private var goal = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                NagisenHeader("Water", subtitle: date.formatted(date: .complete, time: .omitted), symbol: "xmark", onBack: { dismiss() })
                Text("Hydration").font(.system(.largeTitle, design: .serif))
                Text("\(store.waterTotal(on: date).formatted()) ml").font(.system(size: 54, design: .serif))
                Text("of \(store.waterGoalML.formatted()) ml").foregroundStyle(Theme.muted)
                Afterglow(.sea).frame(height: 135).padding(.horizontal, -18)
                ProgressView(value: Double(min(store.waterTotal(on: date), store.waterGoalML)),
                             total: Double(max(store.waterGoalML, 1))).tint(Theme.protein)
                HStack {
                    Button("+ 500 ml") { store.addWater(500, on: date) }.buttonStyle(GlowButton())
                    Button("+ 250 ml") { store.addWater(250, on: date) }.buttonStyle(GlowButton(primary: true))
                }
                NagisenSection("Add water") {
                HStack {
                    TextField("Amount in mL", text: $amount).keyboardType(.numberPad)
                    Button("Add") {
                        if let value = Int(amount) { store.addWater(value, on: date); amount = "" }
                    }
                    .disabled(!(1...5000).contains(Int(amount) ?? 0))
                }
                .frame(minHeight: 54)
                }
                NagisenSection("Daily target") {
                HStack {
                    TextField("Target in mL", text: $goal).keyboardType(.numberPad)
                    Button("Save") {
                        if let value = Int(goal), (250...10000).contains(value) {
                            store.waterGoalML = value
                        }
                    }
                    .disabled(!(250...10000).contains(Int(goal) ?? 0))
                }
                .frame(minHeight: 54)
                Text("Set a target that fits your own needs.")
                    .font(.footnote).foregroundStyle(Theme.muted).padding(.bottom, 14)
                }
                NagisenSection("History") {
                let entries = store.waterEntries.filter { Calendar.current.isDate($0.date, inSameDayAs: date) }
                    .sorted { $0.date > $1.date }
                if entries.isEmpty {
                    Text("No water logged on this day.").foregroundStyle(Theme.muted)
                } else {
                    ForEach(entries) { entry in
                        HStack {
                            Text(entry.date.formatted(.dateTime.hour().minute()))
                            Spacer()
                            Text("\(entry.milliliters) mL").foregroundStyle(Theme.accentText)
                            Button { store.deleteWater(entry) } label: {
                                Image(systemName: "trash").foregroundStyle(Theme.muted)
                                    .frame(width: 36, height: 44)
                            }
                            .accessibilityLabel("Delete water entry")
                        }
                        .frame(minHeight: 54)
                    }
                }
                }
            }
            .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(NagisenBackdrop())
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { goal = String(store.waterGoalML) }
    }
}

enum WaterReminders {
    private static let hours = [9, 11, 13, 15, 17, 19, 21]
    private static let ids = hours.map { "nagisen.water.\($0)" }

    static func reconcile() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        guard UserDefaults.standard.bool(forKey: "nagisen.water.reminders") else { return }
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            schedule()
        }
    }

    static func enable(completion: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async {
                guard granted else { completion(false); return }
                disable()
                schedule()
                completion(true)
            }
        }
    }

    static func disable() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    private static func schedule() {
        for hour in hours {
            let content = UNMutableNotificationContent()
            content.title = "NAGISEN water check-in"
            content.body = String(localized: "Take a moment to log any water you have had.")
            content.sound = .default
            let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: hour, minute: 0), repeats: true)
            let request = UNNotificationRequest(identifier: "nagisen.water.\(hour)", content: content, trigger: trigger)
            UNUserNotificationCenter.current().add(request)
        }
    }
}

private struct MacroRow: View {
    let name: String
    let amount: Double
    let goal: Int
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(ui: name).font(.caption)
            }
            Text("\(Int(amount.rounded())) g").font(.system(.title2, design: .serif))
            Text("of \(goal) g").font(.caption).foregroundStyle(Theme.muted)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.line)
                    Capsule().fill(color)
                        .frame(width: geometry.size.width * min(CGFloat(amount) / CGFloat(max(goal, 1)), 1))
                }
            }
            .frame(height: 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MealCard: View {
    @EnvironmentObject private var store: NutritionStore
    @State private var showingDeleteMeal = false
    @State private var editing: DiaryEntry?
    let meal: Meal
    let date: Date
    let onAdd: () -> Void

    var body: some View {
        let items = store.entries(on: date, meal: meal)
        let calories = items.reduce(0) { $0 + $1.calories }
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 12) {
                Image(systemName: meal.symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(meal.highlight)
                    .frame(width: 43, height: 43)
                    .background(meal.highlight.opacity(0.14), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 2) {
                    Text(ui: meal.rawValue).font(.system(size: 22, design: .serif))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    Text(items.isEmpty ? "Ready when you are" : "\(items.count) \(items.count == 1 ? "food" : "foods") logged")
                        .font(.caption).foregroundStyle(Theme.muted)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                .layoutPriority(1)
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(calories.formatted())
                        .font(.system(size: 22, weight: .medium, design: .rounded))
                        .foregroundStyle(items.isEmpty ? Theme.muted : meal.highlight)
                    Text("kcal").font(.caption2).foregroundStyle(Theme.muted)
                }
                .fixedSize()
                if !items.isEmpty {
                    // The two buttons sit together so the meal's name keeps its line.
                    HStack(spacing: 0) {
                        ShareCardButton { ShareCards.meal(meal, items) }
                        Button { showingDeleteMeal = true } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Theme.muted)
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Delete all foods from \(meal.rawValue)")
                    }
                    .padding(.trailing, -10)
                }
            }
            if items.isEmpty {
                Text("Start with a food or a meal you love.")
                    .font(.subheadline).foregroundStyle(Theme.muted)
                    .padding(.vertical, 8)
            } else {
                Rectangle().fill(Theme.line.opacity(0.7)).frame(height: 1)
                ForEach(items) { item in
                    HStack(alignment: .center, spacing: 11) {
                        Button { editing = item } label: {
                            HStack(alignment: .center, spacing: 11) {
                                RoundedRectangle(cornerRadius: 2).fill(meal.highlight.opacity(0.8))
                                    .frame(width: 3, height: 30)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.food.name).font(.subheadline.weight(.medium))
                                    Text(item.portionDescription)
                                        .font(.caption).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                                Text("\(item.calories)").font(.subheadline.weight(.medium)).foregroundStyle(Theme.muted)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(String(localized: "Edit amount or meal"))
                        Button(role: .destructive) { store.delete(item) } label: {
                            Image(systemName: "minus.circle")
                                .font(.body).foregroundStyle(Theme.muted)
                                .frame(width: 34, height: 34)
                        }
                        .accessibilityLabel("Delete \(item.food.name)")
                    }
                    .padding(.vertical, 2)
                }
                HStack(spacing: 13) {
                    mealMacro("P", grams: items.reduce(0) { $0 + $1.protein }, color: Theme.protein)
                    mealMacro("C", grams: items.reduce(0) { $0 + $1.carbs }, color: Theme.carbs)
                    mealMacro("F", grams: items.reduce(0) { $0 + $1.fat }, color: Theme.fat)
                }
                .padding(.top, 3)
            }
            Button(action: onAdd) {
                HStack {
                    Image(systemName: "plus.circle.fill").font(.title3)
                    Text("Add to \(ui(meal.rawValue))").font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.caption.weight(.semibold))
                }
                .foregroundStyle(meal.highlight)
                .padding(.horizontal, 14).frame(height: 46)
                .background(meal.highlight.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
            }
            .buttonStyle(.plain)
        }
        .padding(19)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nagisenPanel(cornerRadius: 21, tint: meal.highlight.opacity(0.08))
        .nagisenDialog("Clear \(meal.rawValue)?", isPresented: $showingDeleteMeal,
                       message: String(localized: "This removes every food logged for \(meal.rawValue) on this day.")) {
            [NagisenAction(title: String(localized: "Delete whole meal"), destructive: true) { store.deleteMeal(meal, on: date) }]
        }
        .sheet(item: $editing) { entry in
            NavigationStack {
                LogFoodView(food: entry.food, date: entry.date, initialMeal: entry.meal, editing: entry) { _ in }
            }
        }
    }

    private func mealMacro(_ name: String, grams: Double, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text("\(name) \(Int(grams.rounded()))g")
                .font(.caption2.weight(.medium))
                .foregroundStyle(Theme.muted)
        }
    }
}

private struct DiaryView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: NutritionStore
    @Binding var date: Date
    let onAdd: (Date, Meal) -> Void
    @State private var showingCalendar = false
    @State private var showingQuickAdd = false
    @State private var showingCopyConfirmation = false

    private var previousDay: Date { Calendar.current.date(byAdding: .day, value: -1, to: date) ?? date }

    var body: some View {
        let totals = store.totals(on: date)
        let available = store.goals(on: date).calories
        let bonus = store.weeklyCalorieBonus(on: date)
        let remaining = available - totals.calories
        let overage = CalorieBalanceStyle.overage(totals.calories, goal: available)
        let balanceColor = CalorieBalanceStyle.color(totals.calories, goal: available)
        let overPercent = Int(Double(overage) / Double(max(available, 1)) * 100)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 23) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text("YOUR DIARY")
                                .font(.caption2.weight(.semibold)).nagisenTracking(2).foregroundStyle(Theme.accentText)
                            Spacer()
                            Button { dismiss() } label: {
                                Image(systemName: "xmark").frame(width: 44, height: 44)
                            }.accessibilityLabel("Close")
                        }
                        Text("Food diary")
                            .font(.system(size: 30, design: .serif))
                    }
                    HStack(spacing: 14) {
                        Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                            .accessibilityLabel("Previous day")
                        Spacer()
                        Button { showingCalendar = true } label: {
                            VStack(spacing: 3) {
                                Text(Calendar.current.isDateInToday(date) ? String(localized: "Today") : date.formatted(.dateTime.month(.abbreviated).day()))
                                    .font(.system(size: 22, design: .serif))
                                Text(date.formatted(date: .long, time: .omitted))
                                    .font(.caption).foregroundStyle(Theme.muted)
                            }
                        }
                        Spacer()
                        Button { shift(1) } label: { Image(systemName: "chevron.right") }
                            .disabled(Calendar.current.isDateInToday(date))
                            .accessibilityLabel("Next day")
                    }
                    .padding(14)
                    .nagisenPanel(cornerRadius: 16)

                    VStack(alignment: .leading, spacing: 16) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("EATEN").font(.caption2.weight(.semibold)).nagisenTracking(1.4).foregroundStyle(Theme.muted)
                                Text("\(totals.calories)").font(.system(size: 37, design: .serif))
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(overage > 0 ? "OVER GOAL" : "REMAINING")
                                    .font(.caption2.weight(.semibold)).nagisenTracking(1.4).foregroundStyle(Theme.muted)
                                Text(abs(remaining).formatted())
                                    .font(.system(size: 37, design: .serif)).foregroundStyle(balanceColor)
                            }
                        }
                        ProgressView(value: Double(min(max(totals.calories, 0), available)),
                                     total: Double(max(available, 1)))
                            .tint(overage > 0 ? balanceColor : Theme.red)
                        if overage > 0 {
                            Text("+\(overage.formatted()) kcal · \(overPercent)% over your target")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(balanceColor)
                        }
                        Text("\(available) kcal goal")
                            .font(.caption).foregroundStyle(Theme.muted)
                        Text("Bonus calories: \(bonus.formatted())")
                            .font(.caption.weight(.medium)).foregroundStyle(Theme.accentText)
                        HStack(spacing: 15) {
                            diaryMacro("Protein", value: totals.protein, color: Theme.protein)
                            diaryMacro("Carbs", value: totals.carbs, color: Theme.carbs)
                            diaryMacro("Fat", value: totals.fat, color: Theme.fat)
                        }
                    }
                    .cardStyle()

                    WaterCard(date: date)
                    DayCompletion(date: date)

                    VStack(alignment: .leading, spacing: 13) {
                        Text("QUICK ADD")
                            .font(.caption2.weight(.semibold)).nagisenTracking(2).foregroundStyle(Theme.muted)
                        HStack(spacing: 8) {
                            ForEach(Meal.allCases) { meal in
                                Button { onAdd(date, meal) } label: {
                                    VStack(spacing: 7) {
                                        Image(systemName: meal.symbol).font(.title3)
                                            .frame(height: 25)
                                        Text(ui: meal.rawValue).font(.caption2.weight(.medium)).lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity).frame(height: 66)
                                    .background(Theme.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                                }
                            }
                        }
                        HStack(spacing: 18) {
                            Button { showingQuickAdd = true } label: {
                                Label("Calories & macros", systemImage: "bolt.fill")
                            }
                            if !store.entries(on: previousDay).isEmpty {
                                Button { showingCopyConfirmation = true } label: {
                                    Label("Copy yesterday", systemImage: "doc.on.doc")
                                }
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.accentText)
                    }

                    Text("Meals").font(.system(size: 25, design: .serif))
                    ForEach(Meal.allCases) { meal in
                        DiaryMealCard(meal: meal, date: date) { onAdd(date, meal) }
                    }
                }
                .foregroundStyle(Theme.ink)
                .padding(24)
            }
            .background(NagisenBackdrop())
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showingCalendar) { CalendarLogView(date: $date) }
            #if DEBUG
            .onAppear {
                // Test-only: opens the month view so the marks can be captured.
                if ProcessInfo.processInfo.arguments.contains("-NAGISENOpenCalendar") {
                    showingCalendar = true
                }
            }
            #endif
            .sheet(isPresented: $showingQuickAdd) { NavigationStack { QuickAddView(date: date) } }
            .nagisenDialog("Copy yesterday's food?", isPresented: $showingCopyConfirmation,
                           message: String(localized: "This adds yesterday's foods to the selected day. You can edit or remove entries afterwards.")) {
                [NagisenAction(title: String(localized: "Add \(store.entries(on: previousDay).count) foods")) {
                    store.copyDay(from: previousDay, to: date)
                }]
            }
        }
    }

    private func shift(_ days: Int) {
        if let next = Calendar.current.date(byAdding: .day, value: days, to: date) { date = next }
    }

    private func diaryMacro(_ name: String, value: Double, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text("\(name) \(Int(value.rounded()))g")
                .font(.caption2.weight(.medium)).foregroundStyle(Theme.muted)
        }
    }
}

private struct DiaryMealCard: View {
    let meal: Meal
    let date: Date
    let onAdd: () -> Void

    var body: some View {
        MealCard(meal: meal, date: date, onAdd: onAdd)
    }
}

extension View {
    @ViewBuilder
    func softTopScrollEdgeEffect() -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    @ViewBuilder
    func nagisenGlass<S: Shape>(in shape: S, tint: Color = .clear) -> some View {
        modifier(ClearSurface(shape: shape, tint: tint))
    }

    func cardStyle() -> some View {
        self.padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { Divider() }
    }

    func softCardStyle() -> some View {
        self.padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nagisenPanel()
    }

    /// The quiet panel behind grouped settings and forms: a breath of ink and a hairline edge,
    /// so the paper shows through instead of a grey glass slab.
    func nagisenPanel(cornerRadius: CGFloat = 22, tint: Color = .clear) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return modifier(ClearSurface(shape: shape, tint: tint, panel: true))
    }

    /// Replaces a sheet's system navigation bar with NAGISEN's own: serif title, quiet close mark, one action.
    func nagisenSheetBar(_ title: String, closeSymbol: String = "xmark", onClose: @escaping () -> Void,
                         actionTitle: String? = nil, actionEnabled: Bool = true, busy: Bool = false,
                         onAction: (() -> Void)? = nil) -> some View {
        toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                NagisenSheetBar(title: title, closeSymbol: closeSymbol, onClose: onClose, actionTitle: actionTitle,
                                actionEnabled: actionEnabled, busy: busy, onAction: onAction)
                    .background(Theme.paper)
            }
    }

    func accentCardStyle(_ accent: Color) -> some View {
        self.padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nagisenPanel(cornerRadius: 20, tint: accent.opacity(0.12))
    }
}

struct NagisenHeader: View {
    let title: String
    let subtitle: String?
    let symbol: String
    let onBack: () -> Void
    let actionTitle: String?
    let actionEnabled: Bool
    let onAction: (() -> Void)?

    init(_ title: String, subtitle: String? = nil, symbol: String = "chevron.left",
         onBack: @escaping () -> Void, actionTitle: String? = nil,
         actionEnabled: Bool = true, onAction: (() -> Void)? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.onBack = onBack
        self.actionTitle = actionTitle
        self.actionEnabled = actionEnabled
        self.onAction = onAction
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Button(action: onBack) {
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(symbol == "xmark" ? "Close" : "Back")
                Spacer()
                if let actionTitle, let onAction {
                    Button(actionTitle, action: onAction)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(actionEnabled ? Theme.accentText : Theme.muted)
                        .disabled(!actionEnabled)
                }
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 5) {
                Text(ui: title)
                    .font(.system(size: 32, weight: .regular, design: .serif))
                    .foregroundStyle(Theme.ink)
                if let subtitle {
                    Text(ui: subtitle).font(.subheadline).foregroundStyle(Theme.muted)
                }
            }
        }
        .padding(.bottom, 8)
    }
}

/// One choice in a NAGISEN action sheet.
struct NagisenAction: Identifiable {
    let id = UUID()
    let title: String
    var symbol: String? = nil
    var destructive = false
    var selected = false
    let run: () -> Void
}

/// NAGISEN's own action menu, opened beside the button that asked for it: paper, hairlines, quiet icons.
struct NagisenActionSheet: View {
    let title: String
    let actions: [NagisenAction]
    let choose: (NagisenAction) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(ui: title).textCase(.uppercase)
                .font(.caption2.weight(.semibold)).nagisenTracking(2.2)
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .padding(.bottom, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                            if index > 0 {
                                Rectangle().fill(Theme.ink.opacity(0.08)).frame(height: 0.5)
                                    .padding(.leading, action.symbol == nil ? 0 : 52)
                            }
                            row(action).id(action.id)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                // Long lists (countries, exercises) open on the current choice.
                .onAppear { if let chosen = actions.first(where: \.selected) { proxy.scrollTo(chosen.id, anchor: .center) } }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 6)
        .frame(width: 290, height: min(CGFloat(48 + actions.count * 57), 440))
        .overlay(alignment: .top) { GlassReflection(offset: 2.6).padding(.top, 2) }
        .accessibilityAction(.escape) { dismiss() }
        .presentationCompactAdaptation(.popover)
        .presentationBackground(Theme.surface)
    }

    private func row(_ action: NagisenAction) -> some View {
        let tint = action.destructive ? Theme.danger : Theme.ink
        return Button { choose(action) } label: {
            HStack(spacing: 16) {
                if let symbol = action.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .regular))
                        .frame(width: 32, height: 32)
                        .overlay(Circle().strokeBorder(tint.opacity(0.3), lineWidth: 0.5))
                }
                Text(ui: action.title).font(.body).lineLimit(2)
                Spacer(minLength: 8)
                if action.selected {
                    Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accentText)
                }
            }
            .foregroundStyle(tint)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(action.selected ? .isSelected : [])
    }
}

private struct NagisenActionsModifier: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let actions: () -> [NagisenAction]
    /// Runs after the sheet has gone, so an action can open another sheet or dialog.
    @State private var pending: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .popover(isPresented: $isPresented, arrowEdge: .top) {
                NagisenActionSheet(title: title, actions: actions()) { action in
                    pending = action.run
                    isPresented = false
                }
            }
            .onChange(of: isPresented) { _, open in
                guard !open, let run = pending else { return }
                pending = nil
                // Wait for the popover to leave, so the action can present a dialog or sheet.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { run() }
            }
    }
}

extension View {
    func nagisenActions(isPresented: Binding<Bool>, title: String,
                        actions: @escaping () -> [NagisenAction]) -> some View {
        modifier(NagisenActionsModifier(isPresented: isPresented, title: title, actions: actions))
    }
}

/// NAGISEN's own confirmation: a centered card that fades in over a dim backdrop, used instead of
/// the system's confirmation dialogs and alerts. Cancel (or OK, when there is nothing else) is added.
private struct NagisenDialogModifier: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let message: String?
    let cancelTitle: String
    let actions: () -> [NagisenAction]
    @State private var shown = false
    @State private var visible = false
    @State private var pending: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { _, open in
                if open { withoutAnimation { shown = true } } else if shown { close() }
            }
            .fullScreenCover(isPresented: $shown, onDismiss: { pending?(); pending = nil }) {
                card
                    .presentationBackground(.clear)
                    .onAppear { withAnimation(.smooth(duration: 0.25)) { visible = true } }
            }
    }

    private var card: some View {
        ZStack {
            Color.black.opacity(visible ? 0.5 : 0)
                .ignoresSafeArea()
                .onTapGesture { close() }
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Text(ui: title)
                        .font(.system(size: 21, weight: .regular, design: .serif))
                        .foregroundStyle(Theme.ink)
                    if let message {
                        Text(ui: message).font(.footnote).foregroundStyle(Theme.muted)
                    }
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24).padding(.top, 26).padding(.bottom, 20)
                ForEach(actions()) { action in
                    divider
                    button(action.title, color: action.destructive ? Theme.danger : Theme.accentText) {
                        pending = action.run
                        close()
                    }
                }
                divider
                button(cancelTitle, color: Theme.muted) { close() }
            }
            .frame(width: 300)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Theme.ink.opacity(0.10), lineWidth: 0.5))
            .overlay(alignment: .top) { GlassReflection(offset: 4).padding(.top, 2) }
            .opacity(visible ? 1 : 0)
            .accessibilityAddTraits(.isModal)
        }
    }

    private var divider: some View {
        Rectangle().fill(Theme.ink.opacity(0.08)).frame(height: 0.5)
    }

    private func button(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(ui: title).font(.body).foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: 52)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func close() {
        withAnimation(.smooth(duration: 0.2)) { visible = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            withoutAnimation { shown = false }
            isPresented = false
        }
    }

    /// The cover itself appears and leaves without sliding; only the card fades.
    private func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }
}

extension View {
    func nagisenDialog(_ title: String, isPresented: Binding<Bool>, message: String? = nil,
                       cancelTitle: String = "Cancel",
                       actions: @escaping () -> [NagisenAction] = { [] }) -> some View {
        modifier(NagisenDialogModifier(isPresented: isPresented, title: title, message: message,
                                       cancelTitle: cancelTitle, actions: actions))
    }
}

/// A labelled choice that opens the NAGISEN action sheet, in place of a menu-style Picker.
struct NagisenPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    @State private var choosing = false

    init(_ title: String, selection: Binding<Value>, options: [(value: Value, label: String)]) {
        self.title = title
        _selection = selection
        self.options = options
    }

    var body: some View {
        Button { choosing = true } label: {
            HStack(spacing: 8) {
                Text(ui: title).foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                Text(ui: options.first { $0.value == selection }?.label ?? "")
                    .foregroundStyle(Theme.accentText)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(ui: title))
        .accessibilityValue(options.first { $0.value == selection }?.label ?? "")
        .nagisenActions(isPresented: $choosing, title: title) {
            options.map { option in
                NagisenAction(title: option.label, selected: option.value == selection) { selection = option.value }
            }
        }
    }
}

/// A text field on the quiet panel instead of the system's rounded box.
struct NagisenFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .font(.subheadline)
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
            .nagisenPanel(cornerRadius: 12)
    }
}

extension TextFieldStyle where Self == NagisenFieldStyle {
    static var nagisen: NagisenFieldStyle { NagisenFieldStyle() }
}

/// The top of a sheet. The title sits centered in serif; the close mark and the action stay light.
struct NagisenSheetBar: View {
    let title: String
    var closeSymbol = "xmark"
    let onClose: () -> Void
    var actionTitle: String?
    var actionEnabled = true
    var busy = false
    var onAction: (() -> Void)?

    var body: some View {
        ZStack {
            Text(ui: title)
                .font(.system(size: 18, weight: .regular, design: .serif))
                .lineLimit(1)
                .padding(.horizontal, 96)
            HStack {
                Button(action: onClose) {
                    Image(systemName: closeSymbol)
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .overlay(Circle().strokeBorder(Theme.ink.opacity(0.16), lineWidth: 0.5))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(closeSymbol == "xmark" ? "Close" : "Back")
                Spacer()
                if let actionTitle, let onAction {
                    if busy {
                        ProgressView().frame(width: 44, height: 44)
                    } else {
                        Button(action: onAction) {
                            Text(ui: actionTitle)
                                .font(.footnote.weight(.semibold)).nagisenTracking(0.4)
                                .foregroundStyle(actionEnabled ? Color.white : Theme.muted)
                                .padding(.horizontal, 16).frame(height: 32)
                                .background(actionEnabled ? Theme.accent : Color.clear, in: Capsule())
                                .overlay(Capsule().strokeBorder(Theme.ink.opacity(actionEnabled ? 0 : 0.16), lineWidth: 0.5))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .disabled(!actionEnabled)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }
}

struct NagisenPageHeading: View {
    let kicker: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                // One brand color for every section, matching the dot beside NAGISEN on Dashboard.
                Circle().fill(Theme.red).frame(width: 9, height: 9)
                Text(ui: kicker).textCase(.uppercase)
                    .font(.caption2.weight(.semibold)).nagisenTracking(2.5)
                    .foregroundStyle(Theme.muted)
            }
            Text(ui: title)
                .font(.system(size: 34, weight: .regular, design: .serif))
                .foregroundStyle(Theme.ink)
                .minimumScaleFactor(0.8)
                .lineLimit(1)
            if !subtitle.isEmpty { Text(ui: subtitle).font(.subheadline).foregroundStyle(Theme.muted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct NagisenSection<Content: View>: View {
    let title: String
    let content: Content
    var edgeToEdge = false

    init(_ title: String, edgeToEdge: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
        self.edgeToEdge = edgeToEdge
    }

    var body: some View {
        if edgeToEdge {
            VStack(alignment: .leading, spacing: 12) {
                Text(ui: title).textCase(.uppercase)
                    .font(.caption2.weight(.semibold)).nagisenTracking(2.2)
                    .foregroundStyle(Theme.muted)
                VStack(alignment: .leading, spacing: 0) { content }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.ink.opacity(0.035))
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(ui: title).textCase(.uppercase)
                    .font(.caption2.weight(.semibold)).nagisenTracking(2.2)
                    .foregroundStyle(Theme.muted)
                    .padding(.leading, 2)
                VStack(alignment: .leading, spacing: 0) { content }
                    .padding(.horizontal, 19)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .nagisenPanel()
            }
        }
    }
}

struct NagisenTextRow: View {
    let title: String
    let placeholder: String
    let unit: String?
    let color: Color?
    @Binding var text: String
    let keyboard: UIKeyboardType

    init(_ title: String, placeholder: String, unit: String? = nil,
         text: Binding<String>, keyboard: UIKeyboardType = .numberPad, color: Color? = nil) {
        self.title = title
        self.placeholder = placeholder
        self.unit = unit
        self._text = text
        self.keyboard = keyboard
        self.color = color
    }

    var body: some View {
        HStack(spacing: 10) {
            if let color { Circle().fill(color).frame(width: 7, height: 7) }
            Text(ui: title).foregroundStyle(color ?? Theme.ink)
            Spacer()
            TextField(LocalizedStringKey(placeholder), text: $text)
                .keyboardType(keyboard)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: 130)
            if let unit { Text(unit).foregroundStyle(Theme.muted) }
        }
        .font(.body)
        .frame(minHeight: 54)
    }
}

struct NagisenPrimaryButton: View {
    let title: String
    let enabled: Bool
    let action: () -> Void

    init(_ title: String, enabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(ui: title)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .foregroundStyle(.white)
                .background(enabled ? Theme.accent : Theme.muted.opacity(0.45),
                            in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// The logo drawing itself each time the app opens: the horizon spreads, the sun rises behind it,
/// then the name appears and everything fades into the app. Built on Core Animation so it plays
/// in the render server at up to 120 fps, unaffected by launch work on the main thread.
private struct LaunchIntroView: UIViewRepresentable {
    let onFinish: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> IntroView { IntroView(reduceMotion: reduceMotion, onFinish: onFinish) }
    func updateUIView(_ view: IntroView, context: Context) {}

    final class IntroView: UIView {
        private let reduceMotion: Bool
        private let onFinish: () -> Void
        private var started = false
        private let sunClip = CALayer()
        private let sun = CAShapeLayer()
        private let longLine = CALayer()
        private let shortLine = CALayer()
        private let name = CATextLayer()
        /// The sun's burgundy from the app icon.
        private let sunColor = UIColor(red: 0x8B / 255, green: 0x2B / 255, blue: 0x49 / 255, alpha: 1)

        init(reduceMotion: Bool, onFinish: @escaping () -> Void) {
            self.reduceMotion = reduceMotion
            self.onFinish = onFinish
            super.init(frame: .zero)
            sunClip.masksToBounds = true
            sunClip.addSublayer(sun)
            [sunClip, longLine, shortLine, name].forEach(layer.addSublayer)
            isAccessibilityElement = true
            accessibilityLabel = "NAGISEN"
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            let ink = UIColor(Theme.ink).resolvedColor(with: traitCollection).cgColor
            backgroundColor = UIColor(Theme.paper).resolvedColor(with: traitCollection)
            let center = CGPoint(x: bounds.midX, y: bounds.midY - 24)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Only the part above the horizon shows, so the sun comes up from behind it.
            sunClip.frame = CGRect(x: center.x - 80, y: center.y - 80, width: 160, height: 128)
            sun.path = UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 84, height: 84)).cgPath
            sun.fillColor = sunColor.cgColor
            sun.bounds = CGRect(x: 0, y: 0, width: 84, height: 84)
            sun.position = CGPoint(x: 80, y: 62)
            for (line, width, height, dy) in [(longLine, 128.0, 2.5, 44.5), (shortLine, 76.0, 1.5, 55.5)] {
                line.backgroundColor = ink
                line.bounds = CGRect(x: 0, y: 0, width: width, height: height)
                line.cornerRadius = height / 2
                line.position = CGPoint(x: center.x, y: center.y + dy)
            }
            name.string = NSAttributedString(string: "NAGISEN", attributes: [
                .font: UIFont.systemFont(ofSize: 15, weight: .semibold), .kern: 7,
                .foregroundColor: UIColor(cgColor: ink)])
            name.alignmentMode = .center
            name.contentsScale = traitCollection.displayScale
            name.frame = CGRect(x: 0, y: center.y + 110, width: bounds.width, height: 22)
            CATransaction.commit()
            if !started, bounds.width > 0 {
                started = true
                play()
            }
        }

        private func play() {
            let now = CACurrentMediaTime()
            let fadeAt = reduceMotion ? 1.2 : 2.9
            if !reduceMotion {
                for line in [longLine, shortLine] {
                    line.add(animation("transform.scale.x", from: 0, to: 1, at: now, duration: 0.7), forKey: "spread")
                }
                let rise = CASpringAnimation(keyPath: "position.y")
                rise.fromValue = 62 + 88
                rise.toValue = 62
                rise.stiffness = 90
                rise.damping = 17
                rise.duration = rise.settlingDuration
                sun.add(timed(rise, at: now + 0.35), forKey: "rise")
                name.add(animation("opacity", from: 0, to: 1, at: now + 1.25, duration: 0.6), forKey: "appear")
                name.add(animation("transform.translation.y", from: 6, to: 0, at: now + 1.25, duration: 0.6), forKey: "settle")
            }
            let fade = animation("opacity", from: 1, to: 0, at: now + fadeAt, duration: 0.45, easing: .easeIn)
            fade.isRemovedOnCompletion = false
            layer.add(fade, forKey: "leave")
            DispatchQueue.main.asyncAfter(deadline: .now() + fadeAt + 0.45) { [onFinish] in onFinish() }
        }

        private func animation(_ keyPath: String, from: CGFloat, to: CGFloat, at time: CFTimeInterval,
                               duration: CFTimeInterval, easing: CAMediaTimingFunctionName = .easeOut) -> CABasicAnimation {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = from
            animation.toValue = to
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: easing)
            return timed(animation, at: time)
        }

        /// Starts at `time`, holds its first frame until then, and asks for ProMotion's full rate.
        private func timed<T: CAAnimation>(_ animation: T, at time: CFTimeInterval) -> T {
            animation.beginTime = time
            animation.fillMode = .both
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            return animation
        }
    }
}
