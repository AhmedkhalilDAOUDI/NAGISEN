import SwiftUI

private struct TrainingPage<Content: View>: View {
    let title: String
    var root = false
    /// A sheet covers the bottom bar; every other page scrolls clear of it.
    var sheet = false
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(ui: title).font(.system(.largeTitle, design: .serif)).accessibilityAddTraits(.isHeader)
                content()
            }.frame(maxWidth: .infinity, alignment: .leading).padding(22).padding(.bottom, sheet ? 0 : 92)
        }
        .foregroundStyle(Theme.ink)
        .modifier(TrainingSurface(root: root))
        .navigationTitle("HYROX").navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
    }
}

private struct TrainingSurface: ViewModifier {
    let root: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if root { content.sectionSurface() }
        else { content.background(NagisenBackdrop()) }
    }
}

private struct Volume: View {
    let sessions: [HybridPractice]
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        layout {
            metric((Double(sessions.reduce(0) { $0 + $1.distance })/1000).formatted() + " km", "Run + walk")
            metric(sessions.reduce(0) { $0 + $1.stations }.formatted(), "Stations")
            metric(hybridTime(sessions.reduce(0) { $0 + $1.duration }), "Logged time")
        }
    }
    private func metric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value).font(.system(.title2, design: .serif)).minimumScaleFactor(0.65).lineLimit(1)
            Text(ui: label).font(.caption).foregroundStyle(Theme.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DivisionPicker: View {
    @Binding var selection: RaceDivision
    var body: some View {
        Picker("Race reference", selection: $selection) {
            ForEach(RaceDivision.allCases, id: \.self) { Text(ui: $0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
    }
}

struct HybridTrainingView: View {
    @EnvironmentObject private var journal: HybridJournal
    @AppStorage("nagisen.hybrid.reference") private var division = RaceDivision.open
    @State private var recording: UUID?
    private var history: [HybridPractice] { journal.archive.history }
    var body: some View {
        NavigationStack {
            TrainingPage(title: "Hybrid training", root: true) {
                let week = HybridPractice.week(history, containing: .now)
                ZStack(alignment: .leading) {
                    Afterglow(.surge).frame(height: 190).padding(.trailing, -22)
                    VStack(alignment: .leading) {
                        Text("THIS WEEK").font(.caption2.weight(.bold)).foregroundStyle(Theme.accentText)
                        Text(week.count.formatted()).font(.system(size: 64, design: .serif))
                        Text(week.count == 1 ? "session" : "sessions").foregroundStyle(Theme.muted)
                    }
                    // The artwork steps back behind the words and is whole again just past them.
                    .padding(.trailing, 44)
                    .background {
                        HStack(spacing: 0) {
                            Theme.paper.opacity(0.92)
                            LinearGradient(colors: [Theme.paper.opacity(0.92), Theme.paper.opacity(0)], startPoint: .leading, endPoint: .trailing).frame(width: 44)
                        }.padding(.vertical, -30)
                    }
                }
                Volume(sessions: week)
                HStack {
                    NavigationLink("Weekly view") { TrainingWeeks() }.buttonStyle(GlowButton())
                    Button(journal.archive.draft == nil ? "Recorder" : "Resume draft") {
                        if journal.archive.draft == nil {
                            guard journal.change({ $0.draft = HybridPractice(division: division) }) else { return }
                        }
                        recording = journal.archive.draft?.id
                    }.buttonStyle(GlowButton(primary: true))
                }
                VStack(spacing: 0) {
                    NavigationLink {
                        TrainingPage(title: "Race reference") {
                            DivisionPicker(selection: $division)
                            Text("Singles · 2026/27").font(.caption).foregroundStyle(Theme.accentText)
                            Text("Eight 1 km runs. Each run is followed by one station, in this order.")
                            ForEach(HybridMove.allCases.filter { !$0.onFoot }, id: \.self) { move in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(ui: move.rawValue).font(.system(.title3, design: .serif))
                                    Text(move.reference(division)).font(.subheadline).foregroundStyle(Theme.accentText)
                                }
                                Divider()
                            }
                            Text("Changing the reference won’t change your recorded work.")
                        }
                    } label: { GlowRow(title: "Race reference", detail: division.rawValue) }
                    if let latest = history.first {
                        NavigationLink { PracticeView(id: latest.id) } label: {
                            GlowRow(title: "Latest session", detail: latest.date.formatted(date: .abbreviated, time: .omitted))
                        }
                        NavigationLink { EffortView(session: latest) } label: { GlowRow(title: "Heart rate & effort", detail: "Latest") }
                    }
                    NavigationLink { comparisons } label: { GlowRow(title: "Compare sessions") }
                    NavigationLink { historyPage } label: { GlowRow(title: "Practice history", detail: history.count.formatted()) }
                }
                Text("Saved only on this device. Training sessions aren’t race results.").font(.footnote).foregroundStyle(Theme.muted)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) { NavigationLink("History") { historyPage } }
            }
            // The same practice moves from draft to history during save.
            // Keep its destination alive until the review sheet is gone.
            .navigationDestination(item: $recording) { id in PracticeView(id: id) }
        }
        .tint(Theme.accentText).trainingErrors(journal)
    }

    private var historyPage: some View {
        TrainingPage(title: "Practice history") {
            if history.isEmpty { Text("Finish a practice to see your splits and stations here.").foregroundStyle(Theme.muted) }
            ForEach(history) { session in
                NavigationLink { PracticeView(id: session.id) } label: {
                    VStack(alignment: .leading, spacing: 12) {
                        GlowRow(title: session.date.formatted(date: .abbreviated, time: .shortened), detail: session.division.rawValue)
                        Volume(sessions: [session])
                    }
                }.buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var comparisons: some View {
        if history.count > 1 { PracticeComparison(history: history, first: history[0].id, second: history[1].id) }
        else { TrainingPage(title: "Compare sessions") { Text("Finish two practices to compare their time, distance and station loads.") } }
    }
}

private extension View {
    func trainingErrors(_ journal: HybridJournal) -> some View {
        alert("Training history", isPresented: Binding(get: { journal.message != nil }, set: { if !$0 { journal.message = nil } })) {
            Button("OK") { journal.message = nil }
        } message: { Text(journal.message ?? "") }
    }
}

private struct PracticeView: View {
    @EnvironmentObject private var journal: HybridJournal
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    @State private var editing: HybridSegment?
    @State private var review = false
    @State private var finished = false
    @State private var removing = false
    @State private var splits = false
    private var live: Bool { journal.archive.draft?.id == id }

    var body: some View {
        if let session = journal.practice(id) {
            TrainingPage(title: live ? "Practice recorder" : "Every segment") {
                if live { timer(session) }
                else {
                    Text(session.date.formatted(date: .abbreviated, time: .shortened))
                    Volume(sessions: [session])
                    NavigationLink { EffortView(session: session) } label: { GlowRow(title: "Heart rate & effort") }
                }
                Picker("Segments", selection: $splits) {
                    Text("All segments").tag(false)
                    Text("Run & walk").tag(true)
                }.pickerStyle(.segmented)
                if session.segments.isEmpty {
                    Text("Start the clock or log a past segment manually. You can repeat any station.").foregroundStyle(Theme.muted)
                }
                ForEach(Array(session.segments.enumerated()), id: \.element.id) { index, entry in
                    if !splits || entry.move.onFoot {
                        Button { editing = entry } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("\(index + 1)   \(entry.move.rawValue)").font(.system(.headline, design: .serif))
                                    Spacer()
                                    if !entry.skipped { Text(hybridTime(entry.seconds)).monospacedDigit() }
                                    Image(systemName: "chevron.forward").font(.caption)
                                }
                                Text(entry.actual).foregroundStyle(entry.move == .walk ? Theme.carbs : Theme.accentText)
                                if splits, let pace = entry.pace {
                                    ProgressView(value: Double(entry.amount), total: Double(max(1000, entry.amount)))
                                        .tint(entry.move == .walk ? Theme.carbs : Theme.red)
                                    Text(pace)
                                } else {
                                    Text("Goal · \(entry.move.reference(session.division))").foregroundStyle(Theme.muted)
                                }
                            }.font(.subheadline).multilineTextAlignment(.leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Divider()
                    }
                }
                if !live {
                    Button("Add segment") { editing = HybridSegment(move: .run) }.buttonStyle(GlowButton())
                }
                if live { Volume(sessions: [session]) }
                Button(live ? "Finish practice" : "Edit session") {
                    var next = session
                    next.pause(at: .now)
                    if journal.save(next) { review = true }
                }
                .buttonStyle(GlowButton(primary: true))
                .disabled(session.completed.isEmpty)
                .opacity(session.completed.isEmpty ? 0.45 : 1)
                Button(live ? "Discard draft" : "Delete practice", role: .destructive) { removing = true }
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .sheet(item: $editing) { segment in
                SegmentEditor(practice: session, segment: segment).trainingErrors(journal)
            }
            .sheet(isPresented: $review, onDismiss: {
                if finished { dismiss() }
            }) {
                PracticeEditor(session: session, live: live) { wasRecording in
                    finished = wasRecording
                    review = false
                }.trainingErrors(journal)
            }
            .confirmationDialog("Remove this practice permanently?", isPresented: $removing, titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    if journal.change({ data in
                        if data.draft?.id == id { data.draft = nil }
                        data.history.removeAll { $0.id == id }
                    }) { dismiss() }
                }
            }
        }
    }

    private func timer(_ session: HybridPractice) -> some View {
        VStack(spacing: 12) {
            Picker("Current segment", selection: Binding(get: { session.current }, set: { move in
                var next = session
                next.current = move
                journal.save(next)
            })) {
                ForEach(HybridMove.allCases, id: \.self) { Text(ui: $0.rawValue).tag($0) }
            }.font(.title2).frame(minHeight: 44)
            ZStack {
                Afterglow(.bloom).frame(width: 216, height: 216)
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    Text(hybridTime(Int(session.elapsed(at: tick.date))))
                        .font(.system(size: 36, design: .serif)).monospacedDigit()
                        .accessibilityLabel("Segment time")
                        .accessibilityValue(hybridTime(Int(session.elapsed(at: tick.date))))
                }
            }
            Text("Goal · \(session.current.reference(session.division))").font(.subheadline)
            HStack {
                Button(session.started != nil ? "Pause" : session.carried > 0 ? "Resume" : "Start") {
                    var next = session
                    if next.started == nil { next.started = .now } else { next.pause(at: .now) }
                    journal.save(next)
                }.buttonStyle(GlowButton())
                Button("Log segment") {
                    var next = session
                    next.pause(at: .now)
                    if journal.save(next) { editing = HybridSegment(move: next.current, seconds: Int(next.carried)) }
                }.buttonStyle(GlowButton(primary: true))
            }
            if session.started != nil { Text("Clock keeps running if you leave.").font(.footnote).foregroundStyle(Theme.muted) }
        }
    }
}

private struct NumberField: View {
    let title: String
    @Binding var value: String
    var decimal = false
    var body: some View {
        HStack {
            Text(ui: title).font(.subheadline)
            Spacer()
            TextField("—", text: $value)
                .keyboardType(decimal ? .decimalPad : .numberPad)
                .multilineTextAlignment(.trailing).padding(.horizontal, 12)
                .frame(width: 116).frame(minHeight: 44)
                .nagisenPanel(cornerRadius: 9)
                .accessibilityLabel(Text(ui: title))
        }
    }
}

private struct SegmentEditor: View {
    @EnvironmentObject private var journal: HybridJournal
    @Environment(\.dismiss) private var dismiss
    let practice: HybridPractice
    @State private var segment: HybridSegment
    @State private var division: RaceDivision
    @State private var amount: String
    @State private var time: String
    @State private var load: String
    @State private var sled: String
    @State private var error = false
    @State private var remove = false

    init(practice: HybridPractice, segment: HybridSegment) {
        self.practice = practice
        _division = State(initialValue: practice.division)
        _segment = State(initialValue: segment)
        _amount = State(initialValue: segment.amount > 0 ? String(segment.amount) : "")
        _time = State(initialValue: segment.seconds > 0 ? String(segment.seconds) : "")
        _load = State(initialValue: segment.kg.map { String($0) } ?? "")
        _sled = State(initialValue: segment.emptySled.map { String($0) } ?? "")
    }

    private func kg(_ value: String) -> Double? { Double(value.replacingOccurrences(of: ",", with: ".")) }
    private var move: HybridMove { segment.move }

    var body: some View {
        NavigationStack {
            TrainingPage(title: move.rawValue, sheet: true) {
                Picker("Segment", selection: $segment.move) {
                    ForEach(HybridMove.allCases, id: \.self) { Text(ui: $0.rawValue).tag($0) }
                }
                .onChange(of: move) { old, new in
                    if old.unit != new.unit { amount = "" }
                    if !(old.sled && new.sled) { load = ""; sled = "" }
                }
                DivisionPicker(selection: $division)
                Text("Reference · \(move.reference(division))").foregroundStyle(Theme.accentText)
                Text("ACTUAL WORK").font(.caption2.weight(.bold)).nagisenTracking(2)
                NumberField(title: move == .wall ? "Repetitions" : "Distance (m)", value: $amount)
                NumberField(title: "Time (seconds)", value: $time)
                if move.kilograms(division) != nil {
                    NumberField(title: move.sled ? "Plates only (kg)" : move == .carry ? "Per hand (kg)" : "Load (kg)",
                                value: $load, decimal: true)
                }
                if move.sled {
                    NumberField(title: "Empty sled (kg)", value: $sled, decimal: true)
                    if let plates = kg(load), let base = kg(sled), base > 0, plates >= 0 {
                        LabeledContent("Total incl. sled", value: (plates + base).formatted() + " kg")
                    } else { Text("Leave empty sled blank if unknown. Only plates will be logged.").font(.footnote) }
                }
                if error { Text("Enter a positive whole distance or rep count, seconds and any required load.").foregroundStyle(Theme.danger) }
                HStack {
                    Button("Skip segment") { save(skipped: true) }.buttonStyle(GlowButton())
                    Button("Save completed") { save(skipped: false) }.buttonStyle(GlowButton(primary: true))
                }
                if practice.segments.contains(where: { $0.id == segment.id }) {
                    Button("Remove segment", role: .destructive) { remove = true }
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .confirmationDialog("Remove segment?", isPresented: $remove) {
                Button("Remove", role: .destructive) {
                    var next = practice
                    next.segments.removeAll { $0.id == segment.id }
                    if journal.save(next) { dismiss() }
                }
            }
        }
    }
    private func save(skipped: Bool) {
        var item = HybridSegment(id: segment.id, move: move, skipped: skipped)
        if !skipped {
            item.amount = Int(amount) ?? 0
            item.seconds = Int(time) ?? 0
            item.kg = kg(load)
            item.emptySled = kg(sled)
            guard item.valid, sled.isEmpty || item.emptySled != nil else { error = true; return }
        }
        var next = practice
        next.division = division
        next.log(item)
        if journal.save(next) { dismiss() }
    }
}

private struct PracticeEditor: View {
    @EnvironmentObject private var journal: HybridJournal
    @Environment(\.dismiss) private var dismiss
    @State var session: HybridPractice
    let live: Bool
    let saved: (Bool) -> Void
    @State private var active = ""
    @State private var zones = Array(repeating: "", count: 5)
    @State private var error = false

    var body: some View {
        NavigationStack {
            TrainingPage(title: live ? "Save a practice" : "Edit session", sheet: true) {
                Volume(sessions: [session])
                if session.carried > 0 {
                    Text("Unlogged clock time (\(hybridTime(Int(session.carried)))) will be discarded. Cancel to log it first.")
                        .foregroundStyle(Theme.accentText)
                }
                DatePicker("Training date", selection: $session.date, in: ...Date.now)
                DivisionPicker(selection: $session.division)
                Text("Optional readings").font(.system(.title2, design: .serif))
                Text("Copy active energy and zone seconds from your workout. Leave unavailable values blank.")
                    .font(.footnote).foregroundStyle(Theme.muted)
                NumberField(title: "Active kcal", value: $active)
                ForEach(0..<5, id: \.self) { i in NumberField(title: "Zone \(i+1) (s)", value: $zones[i]) }
                if error { Text("Use whole numbers. Zone time cannot exceed logged time.").foregroundStyle(Theme.danger) }
                Button("Save practice") {
                    var next = session
                    next.activeKcal = active.isEmpty ? nil : Int(active) ?? -1
                    next.zones = zones.allSatisfy(\.isEmpty) ? nil : zones.map { $0.isEmpty ? 0 : Int($0) ?? -1 }
                    next.resetClock()
                    guard next.valid else { error = true; return }
                    if journal.save(next, finish: true) { saved(live) }
                }.buttonStyle(GlowButton(primary: true))
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onAppear {
                active = session.activeKcal.map(String.init) ?? ""
                if let values = session.zones { zones = values.map(String.init) }
            }
        }
    }
}

private struct EffortView: View {
    let session: HybridPractice
    private let colors: [Color] = [.blue, Theme.protein, Theme.carbs, .orange, Theme.red]
    var body: some View {
        TrainingPage(title: "Session effort") {
            Text(session.date.formatted()).foregroundStyle(Theme.muted)
            Text((session.activeKcal?.formatted() ?? "—") + " active kcal").font(.system(.largeTitle, design: .serif))
            Text("Heart rate zones").font(.system(.title, design: .serif))
            if let zones = session.zones {
                let total = zones.reduce(0,+)
                if total > 0 {
                    GeometryReader { proxy in
                        HStack(spacing: 0) {
                            ForEach(0..<5, id: \.self) { i in
                                colors[i].frame(width: proxy.size.width * CGFloat(zones[i]) / CGFloat(total))
                            }
                        }
                    }.frame(height: 14).clipShape(Capsule()).accessibilityHidden(true)
                }
                ForEach(0..<5, id: \.self) { i in
                    HStack {
                        Circle().fill(colors[i]).frame(width: 9, height: 9)
                        Text("Zone \(i + 1)")
                        Spacer()
                        if total > 0 { Text((Double(zones[i])/Double(total)).formatted(.percent.precision(.fractionLength(0)))) }
                        Text(hybridTime(zones[i])).monospacedDigit()
                    }.accessibilityElement(children: .combine)
                }
                Text("Zone time \(hybridTime(total)) / \(hybridTime(session.duration)) logged").foregroundStyle(Theme.muted)
            } else { Text("No zone readings logged. Add measured times in Edit session.") }
        }
    }
}

private struct PracticeComparison: View {
    let history: [HybridPractice]
    @State var first: UUID
    @State var second: UUID
    var body: some View {
        TrainingPage(title: "Compare sessions") {
            choice("Practice A", $first, excluding: second)
            choice("Practice B", $second, excluding: first)
            Text("Compare times only for similar distances and loads.").font(.footnote).foregroundStyle(Theme.muted)
            ForEach([first, second], id: \.self) { id in
                if let session = history.first(where: { $0.id == id }) {
                    Text(id == first ? "Practice A" : "Practice B").font(.system(.title2, design: .serif))
                    Volume(sessions: [session])
                    ForEach(session.segments) { item in
                        LabeledContent(item.move.rawValue, value: item.actual + (item.skipped ? "" : " · " + hybridTime(item.seconds)))
                            .font(.footnote)
                    }
                    Divider()
                }
            }
        }
    }
    private func choice(_ title: String, _ binding: Binding<UUID>, excluding: UUID) -> some View {
        Picker(title, selection: binding) {
            ForEach(Array(history.enumerated()), id: \.element.id) { i, session in
                if session.id != excluding { Text("#\(history.count-i) · \(session.date.formatted())").tag(session.id) }
            }
        }
    }
}

private struct TrainingWeeks: View {
    @EnvironmentObject private var journal: HybridJournal
    @State private var offset = 0
    var body: some View {
        let date = Calendar.current.date(byAdding: .weekOfYear, value: offset, to: .now) ?? .now
        let week = HybridPractice.week(journal.archive.history, containing: date)
        TrainingPage(title: "Weekly progress") {
            HStack {
                Button { offset -= 1 } label: { Image(systemName: "chevron.backward").frame(width: 44, height: 44) }.accessibilityLabel("Previous week")
                Spacer()
                if let start = Calendar.current.dateInterval(of: .weekOfYear, for: date)?.start {
                    Text("Week of \(start.formatted(date: .abbreviated, time: .omitted))")
                }
                Spacer()
                Button { offset += 1 } label: { Image(systemName: "chevron.forward").frame(width: 44, height: 44) }
                    .disabled(offset == 0).accessibilityLabel("Next week")
            }
            WeeklyLandscape()
            Volume(sessions: week)
            Text("\(week.count) sessions").font(.system(.title2, design: .serif))
            ForEach(week) { session in
                NavigationLink { PracticeView(id: session.id) } label: {
                    GlowRow(title: session.date.formatted(), detail: hybridTime(session.duration))
                }
            }
        }
    }
}
