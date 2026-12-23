import SwiftUI

/// On-device diagnostics: active device capabilities, live state and the log buffer, which can
/// be exported. This stands in for the Xcode debugger on sideloaded builds.
struct DiagnosticsView: View {
    @Environment(CameraModel.self) private var model
    @State private var entries: [LogEntry] = []
    @State private var previousLog: String?
    @State private var frameRate: Double = 0

    var body: some View {
        List {
            Section("Device") {
                ForEach(capabilityLines) { line in
                    LabeledContent(line.id, value: line.value)
                }
            }
            Section("Live") {
                let state = model.deviceState
                LabeledContent("ISO", value: ExposureMath.formatISO(state.iso))
                LabeledContent("Shutter", value: ExposureMath.formatShutter(state.shutter))
                LabeledContent("Meter offset", value: ExposureMath.formatEV(state.exposureOffset))
                LabeledContent("Lens position", value: String(format: "%.2f", state.lensPosition))
                LabeledContent("White balance", value: "\(ExposureMath.formatKelvin(state.kelvin)) / tint \(Int(state.tint))")
                LabeledContent("Zoom", value: String(format: "%.2f×", state.zoom))
                LabeledContent("Mode", value: model.settings.exposureMode.rawValue)
                LabeledContent("Metering", value: model.settings.metering.label)
                if let meter = model.meterReading {
                    LabeledContent("ProCam meter", value: ExposureMath.formatEV(meter))
                }
                LabeledContent("Device EV bias", value: ExposureMath.formatEV(state.evBias))
                LabeledContent("Drive", value: model.settings.driveMode.label + (model.sequenceActive ? " (running)" : ""))
                LabeledContent("Look", value: model.settings.lutName.map(LUTLibrary.displayName) ?? "None")
                LabeledContent("Analysis frames", value: String(format: "%.0f fps", frameRate))
            }
            Section("System") {
                let system = model.system
                LabeledContent("Thermal state", value: system.thermalLabel)
                LabeledContent("Battery", value: system.battery.map { "\(Int(($0 * 100).rounded()))%" } ?? "—")
                LabeledContent("Free storage", value: system.freeBytes.map {
                    ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
                } ?? "—")
                LabeledContent("App version", value: appVersion)
            }
            if let previous = previousLog {
                Section {
                    NavigationLink("Previous session log") {
                        ScrollView {
                            Text(previous)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                        }
                        .navigationTitle("Previous session")
                        .toolbar {
                            ShareLink(item: previous) { Image(systemName: "square.and.arrow.up") }
                        }
                    }
                } footer: {
                    Text("The log of the last run, kept on disk. If the app crashed, the last lines show what it was doing.")
                }
            }
            Section("Log (\(entries.count))") {
                ForEach(entries.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.message)
                            .font(.caption.monospaced())
                            .foregroundStyle(entry.level == .error ? Color.red : Color.primary)
                        Text("\(entry.date.formatted(date: .omitted, time: .standard)) · \(entry.category)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Diagnostics")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh")
                ShareLink(item: exportText) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Export diagnostics")
            }
        }
        .onAppear {
            refresh()
            previousLog = LogStore.shared.previousSessionLog()
        }
    }

    private func refresh() {
        entries = LogStore.shared.snapshot()
        frameRate = model.engine.analysisFrameRate
        model.refreshSystemStatus()
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    private struct InfoLine: Identifiable {
        let id: String
        let value: String
    }

    private var capabilityLines: [InfoLine] {
        let c = model.capabilities
        let pairs: [(String, String)] = [
            ("Name", c.deviceName),
            ("Lens", "\(c.activeLens.rawValue) (\(String(format: "%.1f", c.lensFactor))×)"),
            ("Aperture", String(format: "ƒ/%.2f", c.aperture)),
            ("ISO range", "\(c.minISO) – \(c.maxISO)"),
            ("Shutter range", "\(ExposureMath.formatShutter(c.minShutter)) – \(ExposureMath.formatShutter(c.maxShutter))"),
            ("EV bias range", "\(c.minEVBias) – \(c.maxEVBias)"),
            ("Zoom range", String(format: "%.1f – %.1f", c.minZoom, c.maxZoom)),
            ("Manual exposure", yesNo(c.supportsCustomExposure)),
            ("Manual focus", yesNo(c.supportsManualFocus)),
            ("Manual WB", yesNo(c.supportsManualWhiteBalance)),
            ("Bayer RAW", yesNo(c.supportsBayerRAW)),
            ("ProRAW", yesNo(c.supportsProRAW)),
            ("HEIF", yesNo(c.supportsHEIF)),
            ("Resolutions", c.photoMegapixels.map { "\($0) MP" }.joined(separator: ", ")),
            ("Max quality", c.maxQuality.label),
            ("Responsive capture", yesNo(c.supportsResponsiveCapture)),
            ("Fast capture prio.", yesNo(c.supportsFastCapturePrioritization)),
            ("Flash", yesNo(c.supportsFlash)),
            ("Camera Control", yesNo(c.supportsCameraControl)),
            ("Max bracket", "\(c.maxBracketCount) frames"),
            ("Drive modes", c.availableDriveModes.map(\.label).joined(separator: ", ")),
            ("Live Photo", yesNo(c.supportsLivePhoto)),
            ("Depth camera", yesNo(c.supportsDepthCapture)),
            ("Depth active", c.depthActive ? "Yes (\(c.semanticMatteCount) mattes\(c.supportsPortraitMatte ? " + portrait" : ""))" : "No")
        ]
        return pairs.map { InfoLine(id: $0.0, value: $0.1) }
    }

    private var exportText: String {
        let device = capabilityLines.map { "\($0.id): \($0.value)" }.joined(separator: "\n")
        return "ProCam diagnostics\n\n\(device)\n\n\(LogStore.shared.exportText())"
    }

    private func yesNo(_ value: Bool) -> String { value ? "Yes" : "No" }
}
