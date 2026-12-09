import SwiftUI

/// Navigation target for Settings → Equalizer (a pushed destination, like Help).
struct EqualizerRef: Hashable, Codable {}

/// Settings → Equalizer: on/off, preset picker (My presets + built-ins), response curve,
/// 10 vertical band sliders, Reset / Save as… / Rename / Delete, Overall boost + Avoid distortion.
/// While music plays, a live spectrum (LED-style bars) is drawn behind the curve.
/// Spec shared with the web and Android apps: navim4 docs/equalizer.md.
struct EqualizerView: View {
    @ObservedObject private var eq = Equalizer.shared

    private enum Naming: Equatable { case none, saveAs, rename }
    @State private var naming: Naming = .none
    @State private var nameText = ""
    @State private var nameError = ""
    @State private var confirmReplace = false
    @State private var confirmDelete = false

    var body: some View {
        Form {
            Section {
                Toggle("Equalizer", isOn: Binding(get: { eq.state.enabled }, set: { eq.setEnabled($0) }))
            } footer: {
                Text("Shape the sound: boost or cut bass, mids and treble.")
            }

            Section {
                Picker("Preset", selection: Binding(get: { eq.state.preset }, set: { eq.usePreset($0) })) {
                    if eq.state.preset == Equalizer.customName {
                        Text(Equalizer.customName).tag(Equalizer.customName)
                    }
                    if !eq.state.user.isEmpty {
                        Section("My presets") {
                            ForEach(eq.state.user) { Text($0.name).tag($0.name) }
                        }
                    }
                    Section("Presets") {
                        ForEach(Equalizer.presets, id: \.name) { Text($0.name).tag($0.name) }
                    }
                }
                EQCurve(gains: eq.state.gains, enabled: eq.state.enabled)
                    .frame(height: 140)
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 4, trailing: 12))
                HStack(spacing: 0) {
                    ForEach(0..<10, id: \.self) { i in
                        VStack(spacing: 6) {
                            Text(dbText(eq.state.gains[i]))
                                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                            VerticalGainSlider(value: eq.state.gains[i]) { eq.setGain(i, $0) }
                                .frame(width: 30, height: 160)
                                .accessibilityLabel("\(freqText(EQSpec.bands[i])) hertz")
                            Text(freqText(EQSpec.bands[i]))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .opacity(eq.state.enabled ? 1 : 0.45)
                .padding(.vertical, 4)
                namingRow
            } footer: {
                Text("Drag a slider to boost or cut that band (dB). Double-tap a slider to reset it.")
            }

            Section {
                HStack {
                    Text("Overall boost")
                    Spacer()
                    Text(boostDb(eq.state.boost)).monospacedDigit().foregroundStyle(Color.accentColor)
                }
                Slider(value: Binding(get: { eq.state.boost }, set: { eq.setBoost($0) }),
                       in: Equalizer.boostMin...Equalizer.boostMax, step: 0.5)
                    .accessibilityLabel("Overall boost")
                    .accessibilityValue(boostDb(eq.state.boost))
                    .opacity(eq.state.enabled ? 1 : 0.45)
                Button("Avoid distortion") { eq.avoidDistortion() }
            } footer: {
                Text(boostText)
            }
        }
        .groupedFormCompat()
        .onAppear { eq.setSpectrumWanted(true) }
        .onDisappear { eq.setSpectrumWanted(false) }
        .navigationTitle("Equalizer")
        .alert("Replace your preset “\(nameText.trimmingCharacters(in: .whitespaces))”?", isPresented: $confirmReplace) {
            Button("Replace", role: .destructive) { eq.saveAs(nameText, overwrite: true); naming = .none }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete your preset “\(eq.state.preset)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { eq.delete(eq.state.preset) }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Buttons, or the inline name field while saving / renaming (an inline field rather than
    /// a sheet or alert-with-TextField: those need iOS 16 or don't dismiss on Catalyst).
    @ViewBuilder private var namingRow: some View {
        if naming == .none {
            HStack(spacing: 10) {
                Button("Reset") { eq.usePreset("Flat"); eq.setBoost(0) }
                Button("Save as…") { nameText = eq.isUserPresetSelected ? eq.state.preset : ""; nameError = ""; naming = .saveAs }
                if eq.isUserPresetSelected {
                    Button("Rename") { nameText = eq.state.preset; nameError = ""; naming = .rename }
                    Button("Delete", role: .destructive) { confirmDelete = true }
                }
                Spacer(minLength: 0)
            }
            .buttonStyle(.bordered)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField(naming == .saveAs ? "Preset name" : "New name", text: $nameText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(commitName)
                    Button(naming == .saveAs ? "Save" : "Rename", action: commitName).buttonStyle(.borderedProminent)
                    Button("Cancel") { naming = .none }.buttonStyle(.bordered)
                }
                if !nameError.isEmpty { Text(nameError).font(.caption).foregroundStyle(.red) }
            }
        }
    }

    private func commitName() {
        let err: Equalizer.NameError?
        if naming == .saveAs { err = eq.saveAs(nameText) } else { err = eq.rename(eq.state.preset, to: nameText) }
        switch err {
        case nil: naming = .none
        case .exists?: if naming == .saveAs { confirmReplace = true } else { nameError = "That name is already taken." }
        case .builtin?: nameError = "That's a built-in preset name."
        case .invalid?: nameError = "Names are 1–40 characters."
        }
    }

    private var boostText: String {
        let m = eq.maxBoost, b = eq.state.boost
        if m == 0 { return "Turns the whole sound up or down. Your settings have no boosts, so they won't distort." }
        if b <= -m { return "Your biggest boost is \(dbText(m)) dB and the overall level is \(boostDb(b)), so boosted sounds won't distort." }
        return "Your biggest boost is \(dbText(m)) dB, so loud music may distort. “Avoid distortion” sets this to \(dbText(-m)) dB."
    }
    private func boostDb(_ g: Double) -> String { dbText(g) + " dB" }
    private func dbText(_ g: Double) -> String {
        let s = g == g.rounded() ? String(Int(g)) : String(format: "%.1f", g)
        return g > 0 ? "+" + s : s
    }
    private func freqText(_ f: Double) -> String { f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))" }
}

/// The combined response curve, 20 Hz–20 kHz (log), ±15 dB.
private struct EQCurve: View {
    let gains: [Double]
    let enabled: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let x = { (f: Double) in CGFloat(log(f / 20) / log(1000)) * w }
            let y = { (db: Double) in CGFloat((15 - max(-15, min(15, db))) / 30) * h }
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color(.systemGroupedBackground))
                EQSpectrumBars()
                Path { p in
                    for d in [12.0, 6, -6, -12] { p.move(to: CGPoint(x: 0, y: y(d))); p.addLine(to: CGPoint(x: w, y: y(d))) }
                    for f in EQSpec.bands { p.move(to: CGPoint(x: x(f), y: 0)); p.addLine(to: CGPoint(x: x(f), y: h)) }
                }
                .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
                Path { p in p.move(to: CGPoint(x: 0, y: y(0))); p.addLine(to: CGPoint(x: w, y: y(0))) }
                    .stroke(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                Path { p in
                    let grid = Equalizer.frequencyGrid(160)
                    for (i, f) in grid.enumerated() {
                        let pt = CGPoint(x: x(f), y: y(enabled ? Equalizer.responseDb(gains, at: f) : 0))
                        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    }
                }
                .stroke(enabled ? Color.accentColor : Color.secondary, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// A vertical −12…+12 dB slider in 0.5 dB steps. Drag anywhere on it; double-tap resets to 0.
private struct VerticalGainSlider: View {
    let value: Double
    let onChange: (Double) -> Void
    private let lo = Equalizer.minDb, hi = Equalizer.maxDb, knob: CGFloat = 22

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height, travel = h - knob
            let frac = CGFloat((value - lo) / (hi - lo))
            let knobY = knob / 2 + (1 - frac) * travel
            ZStack(alignment: .top) {
                Capsule().fill(Color.secondary.opacity(0.25))
                    .frame(width: 4).frame(maxHeight: .infinity)
                Capsule().fill(Color.accentColor)
                    .frame(width: 4, height: abs(knobY - h / 2))
                    .offset(y: min(knobY, h / 2))
                Circle().fill(Color.white)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                    .frame(width: knob, height: knob)
                    .offset(y: knobY - knob / 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let f = 1 - (g.location.y - knob / 2) / max(1, travel)
                onChange(lo + Double(max(0, min(1, f))) * (hi - lo))
            })
            .simultaneousGesture(TapGesture(count: 2).onEnded { onChange(0) })
        }
        .accessibilityElement()
        .accessibilityValue(String(format: "%.1f decibels", value))
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: onChange(value + 0.5)
            case .decrement: onChange(value - 0.5)
            @unknown default: break
            }
        }
    }
}

/// The live spectrum behind the curve, drawn like a graphic equalizer's LED meters: 31
/// third-octave bars on the curve's log axis, green → amber → red segments, falling peak caps.
/// Same look and analysis as the web player (EQSpectrumMeter).
private struct EQSpectrumBars: View {
    @State private var meter = EQSpectrumMeter()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in
            Canvas { g, size in
                guard meter.step(now: tl.date.timeIntervalSinceReferenceDate) else { return }
                let w = size.width, h = size.height
                let seg = 18, gap: CGFloat = 2
                let segH = (h - gap * CGFloat(seg - 1)) / CGFloat(seg)
                let x = { (f: Double) in CGFloat(log(f / 20) / log(1000)) * w }
                let bands = EQSpectrumMeter.bands
                let colW = max(3, (x(bands[1]) - x(bands[0])) * 0.72)
                let red = Color(red: 0.90, green: 0.28, blue: 0.30), amber = Color(red: 0.96, green: 0.65, blue: 0.14)
                let green = Color(red: 0.19, green: 0.64, blue: 0.42)
                for i in 0..<EQSpectrumMeter.bandCount {
                    let left = max(0, min(w - colW, x(bands[i]) - colW / 2))
                    let lit = Int((meter.levels[i] * Float(seg)).rounded())
                    let cap = min(seg - 1, Int((meter.peaks[i] * Float(seg)).rounded()) - 1)
                    for s in 0..<seg {
                        let on = s < lit, isCap = s == cap && cap >= lit
                        guard on || isCap else { continue }
                        let c = s >= seg - 2 ? red : s >= seg - 6 ? amber : green
                        let r = CGRect(x: left, y: h - CGFloat(s + 1) * segH - CGFloat(s) * gap, width: colW, height: segH)
                        g.fill(Path(r), with: .color(c.opacity(on ? 0.55 : 0.8)))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
