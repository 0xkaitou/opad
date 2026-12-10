import SwiftUI

/// The bar clock's calendar panel, after stock `shell/plugins/panels/clock/Panel.qml` (Omarchy 4.6), at the upstream's 1× pixel
/// geometry: hero date, year-progress rail (double-tap for the memento-mori Born / Live-to fields), always-six-row month grid with
/// a week-number gutter, and a month rail. Sharp 0 px panel like the Audio / Network / Power panels. The date maths is in
/// `Core/CalendarGrid.swift`.
struct CalendarPopup: View {
    let theme: Theme
    let now: Date
    /// Shell key events (`wm.keyEvent`), routed through `ShellModel.barPanelKey`: the popup never takes focus itself.
    var keyEvent: (UUID, String)? = nil
    /// Tab / Shift-Tab: hand the panel slot to the neighbouring bar panel (+1 / -1), like Audio, Network and Power do.
    var cycle: (Int) -> Void = { _ in }

    @AppStorage("calendar.weekStart") private var weekStartStored = 1
    @AppStorage("calendar.birthYear") private var birthYearStored = 0
    @AppStorage("calendar.lifeExpectancy") private var lifeExpectancyStored = 0

    @State private var viewYear = -1
    @State private var viewMonth = 0
    @State private var editingLife = false
    @State private var bornText = ""
    @State private var spanText = ""
    private enum Field { case born, span }
    @FocusState private var field: Field?

    private static let cellW: CGFloat = 52, cellH: CGFloat = 34, spacing: CGFloat = 2, weekCol: CGFloat = 32, gutter: CGFloat = 14
    private static let gridWidth: CGFloat = weekCol + gutter + 7 * cellW + 8 * spacing
    /// Panel width: grid plus the 14 pt padding each side.
    static let width: CGFloat = gridWidth + 28

    private var cal: (year: Int, month: Int, day: Int) {
        var c = Calendar(identifier: .gregorian); c.timeZone = .autoupdatingCurrent
        let p = c.dateComponents([.year, .month, .day], from: now)
        return (p.year ?? 1970, (p.month ?? 1) - 1, p.day ?? 1)
    }
    private var todayKey: String { CalendarGrid.dateKey(cal.year, cal.month, cal.day) }
    private var weekStart: Int { CalendarGrid.normalizedWeekStart(weekStartStored) }
    private var y: Int { viewYear < 0 ? cal.year : viewYear }
    private var viewingCurrent: Bool { y == cal.year && viewMonth == cal.month }
    private var birthYear: Int { CalendarGrid.parseBirthYear(String(birthYearStored), currentYear: cal.year) }
    private var age: Int { CalendarGrid.ageFromBirthYear(birthYear, currentYear: cal.year) }
    private var expectancy: Int { CalendarGrid.parseLifeExpectancy(String(lifeExpectancyStored)) }

    private var fg: Color { Color(theme.fg) }
    /// Qt `Qt.darker(c, f)`: value divided by f.
    private func darker(_ f: CGFloat) -> Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        theme.fg.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(UIColor(hue: h, saturation: s, brightness: b / f, alpha: a))
    }
    private func font(_ size: CGFloat, bold: Bool = false) -> Font {
        .custom(bold ? "JetBrainsMonoNF-Bold" : BarGlyph.fontName, fixedSize: size)
    }

    var body: some View {
        VStack(spacing: 8) {
            hero
            yearBlock.padding(.top, 6)
            if birthYear > 0 { lifeBlock }
            grid.padding(.top, 10)
            monthRail
        }
        .padding(14)
        .background(Color(theme.bg))
        .overlay { Rectangle().strokeBorder(Color(theme.accent), lineWidth: 2) }
        .foregroundStyle(fg)
        .onChange(of: keyEvent?.0) { if let key = keyEvent?.1 { handle(key) } }
        .onAppear {
            if viewYear < 0 { viewYear = cal.year; viewMonth = cal.month }
        }
        .accessibilityIdentifier("waybar-calendar")
    }

    // MARK: sections

    private var hero: some View {
        let hot = !viewingCurrent
        return HStack(alignment: .firstTextBaseline, spacing: 22) {
            NerdIcon("\u{F00ED}", size: 48).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 11 }
            Text("\(CalendarGrid.monthNames[cal.month]) \(cal.day)").font(font(52, bold: true)).lineLimit(1).fixedSize()
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { if hot { goToToday() } }
        .accessibilityLabel(hot ? "Back to today" : "Today").accessibilityAddTraits(hot ? .isButton : [])
    }

    private func rail(fraction: Double) -> some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(fg.opacity(0.12))
            GeometryReader { g in Rectangle().fill(Color(theme.accent)).frame(width: (g.size.width * fraction).rounded()) }
        }.frame(height: 6)
    }

    private var yearBlock: some View {
        ZStack {
            if editingLife {
                HStack(spacing: 10) {
                    Text("BORN").font(font(11)).tracking(1).foregroundStyle(darker(1.5))
                    TextField("year", text: $bornText).focused($field, equals: .born).frame(width: 70).hardwareKeyboardQuiet()
                        .onSubmit { field = .span }
                    Text("LIVE TO").font(font(11)).tracking(1).foregroundStyle(darker(1.5)).padding(.leading, 6)
                    TextField("90", text: $spanText).focused($field, equals: .span).frame(width: 60).hardwareKeyboardQuiet()
                        .onSubmit { commitLife() }
                }
                .textFieldStyle(.plain).font(font(12)).keyboardType(.numberPad)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            } else {
                HStack(spacing: 12) {
                    Text(String(cal.year)).font(font(11)).tracking(1).foregroundStyle(darker(1.5))
                    rail(fraction: CalendarGrid.yearProgress(cal.year, cal.month, cal.day))
                    Text("\(CalendarGrid.yearProgressPercent(cal.year, cal.month, cal.day))%").font(font(11))
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { startLife() }
            }
        }
        .frame(width: Self.gridWidth, height: 14)
        .accessibilityIdentifier("calendar-year-bar")
    }

    private var lifeBlock: some View {
        HStack(spacing: 12) {
            Text("LIFE").font(font(11)).tracking(1).foregroundStyle(darker(1.5))
            rail(fraction: CalendarGrid.lifeProgress(age: age, expectancy: expectancy))
            Text("\(CalendarGrid.lifeProgressPercent(age: age, expectancy: expectancy))%").font(font(11))
        }
        .frame(width: Self.gridWidth, height: 14).contentShape(Rectangle())
        .onTapGesture(count: 2) { birthYearStored = 0 }   // the expectancy stays, so entering a birth year again restores it
        .accessibilityIdentifier("calendar-life-bar")
    }

    private var grid: some View {
        let rows = CalendarGrid.monthGrid(year: y, month: viewMonth, weekStart: weekStart, todayKey: todayKey)
        return VStack(spacing: 3) {
            HStack(spacing: Self.spacing) {
                Button { toggleWeekStart() } label: {
                    Text("W").font(font(10, bold: true)).tracking(1).foregroundStyle(darker(1.9))
                        .frame(width: Self.weekCol, height: 16).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Start weeks on \(CalendarGrid.weekdayLongName(CalendarGrid.toggledWeekStart(weekStart)))")
                    .accessibilityIdentifier("calendar-week-toggle")
                Color.clear.frame(width: Self.gutter, height: 16)
                ForEach(CalendarGrid.weekdayOrder(weekStart), id: \.self) { wd in
                    Text(CalendarGrid.weekdayLabel(wd)).font(font(10, bold: true)).tracking(1).foregroundStyle(darker(1.5))
                        .frame(width: Self.cellW, height: 16)
                }
            }
            VStack(spacing: 3) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: Self.spacing) {
                        Text("\(row.week)").font(font(10)).foregroundStyle(darker(1.9)).frame(width: Self.weekCol, height: Self.cellH)
                        Color.clear.frame(width: Self.gutter, height: Self.cellH)
                        ForEach(row.days, id: \.key) { d in
                            Text("\(d.day)").font(font(12, bold: d.today))
                                .foregroundStyle(d.inMonth ? (d.weekend ? darker(1.45) : fg) : darker(2.2))
                                .frame(width: Self.cellW, height: Self.cellH)
                                .overlay { if d.today { Rectangle().strokeBorder(Color(theme.accent), lineWidth: 1) } }
                        }
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                // 1 px hairline down the gutter beside the day rows only, never through the header band.
                Rectangle().fill(fg.opacity(0.1)).frame(width: 1)
                    .offset(x: Self.weekCol + Self.spacing + ((Self.gutter - 1) / 2).rounded())
            }
        }
        .frame(width: Self.gridWidth)
        .gesture(DragGesture(minimumDistance: 24).onEnded { v in
            if abs(v.translation.width) > abs(v.translation.height) { moveMonth(v.translation.width < 0 ? 1 : -1) }
        })
    }

    private var monthRail: some View {
        ZStack {
            Text(CalendarGrid.monthYearTitle(year: y, month: viewMonth)).font(font(12)).tracking(1).foregroundStyle(darker(1.4))
                .frame(width: 130).lineLimit(1)
            HStack {
                chevron("\u{F0141}", label: "Previous month") { moveMonth(-1) }.offset(x: -8)
                Spacer()
                chevron("\u{F0142}", label: "Next month") { moveMonth(1) }.offset(x: 8)
            }
        }
        .frame(width: Self.gridWidth)
    }

    private func chevron(_ glyph: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            NerdIcon(glyph, size: 15).frame(width: 32, height: 28, alignment: .center)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }

    // MARK: actions

    private func goToToday() { viewYear = cal.year; viewMonth = cal.month }
    private func moveMonth(_ delta: Int) { let n = CalendarGrid.stepMonth(year: y, month: viewMonth, delta: delta); viewYear = n.year; viewMonth = n.month }
    private func toggleWeekStart() { weekStartStored = CalendarGrid.toggledWeekStart(weekStart) }
    private func startLife() {
        bornText = birthYear > 0 ? String(birthYear) : ""; spanText = String(expectancy)
        editingLife = true; field = .born
    }
    private func cancelLife() { editingLife = false; field = nil }
    private func commitLife() {
        let born = CalendarGrid.parseBirthYear(bornText, currentYear: cal.year), span = CalendarGrid.parseLifeExpectancy(spanText)
        if born != birthYear || span != expectancy { birthYearStored = born; lifeExpectancyStored = span }
        cancelLife()
    }

    /// Shared shell key handler output (`BarPanelKeyAction` raw values). Ignored while the Born / Live-to fields have the keys.
    private func handle(_ key: String) {
        guard !editingLife else { return }
        switch BarPanelKeyAction(rawValue: key) {
        case .left, .prevMonth: moveMonth(-1)
        case .right, .nextMonth: moveMonth(1)
        case .up, .prevYear: moveMonth(-12)
        case .down, .nextYear: moveMonth(12)
        case .activate, .today: goToToday()
        case .weekStart: toggleWeekStart()
        case .nextPanel: cycle(1)
        case .previousPanel: cycle(-1)
        default: break
        }
    }
}
