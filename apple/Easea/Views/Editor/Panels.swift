import SwiftUI
import EaseaCore

struct ColorSwatches: View {
    @Binding var color: RGBA

    var body: some View {
        HStack(spacing: 10) {
            ForEach(RGBA.presets, id: \.self) { preset in
                Circle()
                    .fill(preset.color)
                    .frame(width: 28, height: 28)
                    .overlay(Circle().strokeBorder(.secondary.opacity(0.4)))
                    .overlay(Circle().strokeBorder(Theme.brand, lineWidth: color == preset ? 3 : 0).padding(-4))
                    .onTapGesture { color = preset }
            }
        }
    }
}

struct FontMenu: View {
    @Binding var font: FontChoice

    var body: some View {
        Picker("Font", selection: $font) {
            ForEach(FontChoice.allCases) { choice in
                Text(choice.label).tag(choice)
            }
        }
    }
}

struct CaptionsPanel: View {
    @Binding var project: Project

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Show captions", isOn: $project.captionsEnabled)
            if project.captionsEnabled {
                FontMenu(font: $project.captionStyle.font)
                LabeledContent("Size") {
                    Slider(value: $project.captionStyle.size, in: 0.035...0.12)
                }
                LabeledContent("Position") {
                    Slider(value: $project.captionStyle.verticalPosition, in: 0.1...0.92)
                }
                LabeledContent("Color") { ColorSwatches(color: $project.captionStyle.textColor) }
                Toggle("Background", isOn: Binding(
                    get: { project.captionStyle.background != nil },
                    set: { project.captionStyle.background = $0 ? RGBA(r: 0, g: 0, b: 0, a: 0.55) : nil }))
                Toggle("All caps", isOn: $project.captionStyle.uppercase)

                Divider()
                HStack {
                    Text("Wording").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Regenerate") {
                        if let analyses = project.analyses { project.captions = CaptionBuilder.build(sources: analyses) }
                    }
                    .font(.caption)
                }
                ForEach(visibleCaptionIDs, id: \.self) { id in
                    if let index = project.captions.firstIndex(where: { $0.id == id }) {
                        TextField("Caption", text: $project.captions[index].text)
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
        }
    }

    /// Only captions that survive the current edit, in playback order.
    private var visibleCaptionIDs: [UUID] {
        guard let edl = project.edl else { return [] }
        var seen = Set<UUID>()
        return CaptionBuilder.layout(project.captions, on: edl).map(\.id).filter { seen.insert($0).inserted }
    }
}

struct TextPanel: View {
    @Binding var project: Project
    @Binding var selected: UUID?
    let currentTime: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button {
                let overlay = TextOverlay(text: "Your text", start: currentTime, end: currentTime + 3)
                project.overlays.append(overlay)
                selected = overlay.id
            } label: {
                Label("Add text", systemImage: "textformat")
            }
            .buttonStyle(.borderedProminent)

            if project.overlays.isEmpty {
                Text("Text appears from the playhead for 3 seconds. Drag it on the preview to place it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            ForEach($project.overlays) { $overlay in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(overlay.text.isEmpty ? "Text" : overlay.text).lineLimit(1).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(overlay.start.clockString)–\(overlay.end.clockString)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { selected = selected == overlay.id ? nil : overlay.id }

                    if selected == overlay.id {
                        TextField("Text", text: $overlay.text, axis: .vertical).textFieldStyle(.roundedBorder)
                        FontMenu(font: $overlay.font)
                        LabeledContent("Size") { Slider(value: $overlay.size, in: 0.04...0.16) }
                        LabeledContent("Color") { ColorSwatches(color: $overlay.color) }
                        Toggle("Background", isOn: Binding(
                            get: { overlay.background != nil },
                            set: { overlay.background = $0 ? RGBA(r: 0, g: 0, b: 0, a: 0.55) : nil }))
                        HStack {
                            Button("Start here") { overlay.start = currentTime; overlay.end = max(overlay.end, currentTime + 0.5) }
                            Button("End here") { overlay.end = max(currentTime, overlay.start + 0.2) }
                            Spacer()
                            Button(role: .destructive) {
                                project.overlays.removeAll { $0.id == overlay.id }
                                selected = nil
                            } label: { Image(systemName: "trash") }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(12)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

struct ExportPanel: View {
    @Environment(ProjectStore.self) private var store
    @Binding var project: Project
    @State private var progress: Double?
    @State private var exportedURL: URL?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Made for").font(.subheadline.weight(.semibold))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("Custom", selected: settings.platform == nil) { project.exportSettings.platform = nil }
                    ForEach(ExportPlatform.allCases) { p in
                        chip(p.label, selected: settings.platform == p) { project.exportSettings.apply(p) }
                    }
                }
            }
            if let p = settings.platform {
                Text(p.summary).font(.footnote).foregroundStyle(.secondary)
            }

            Picker("Shape", selection: Binding(
                get: { settings.shape },
                set: { project.exportSettings.frame = $0 == .original ? nil : $0; project.exportSettings.platform = nil })) {
                ForEach(FrameShape.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if settings.shape != .original {
                Picker("Fill frame", selection: Binding(
                    get: { settings.fill ?? .auto },
                    set: { project.exportSettings.fill = $0 == .auto ? nil : $0 })) {
                    ForEach(FillMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if settings.shape != .original && settings.fill != .whole {
                LabeledContent("Side to side") {
                    Slider(value: Binding(get: { settings.focusX ?? 0.5 }, set: { project.exportSettings.focusX = $0 }), in: 0...1)
                }
                LabeledContent("Up and down") {
                    Slider(value: Binding(get: { settings.focusY ?? 0.4 }, set: { project.exportSettings.focusY = $0 }), in: 0...1)
                }
                Text(settings.fill == .crop
                     ? "Your footage is cropped to fill the frame. Move the crop to keep yourself in shot."
                     : "Screen recordings and graphics are shown whole, with the space around them in your video's own background colour; camera footage is cropped. Move the crop to keep yourself in shot.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if settings.shape != .original && settings.fill == .whole {
                Text("The whole video is shown; the space around it takes your video's own background colour.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Picker("Resolution", selection: Binding(
                get: { settings.resolution },
                set: { project.exportSettings.resolution = $0; project.exportSettings.platform = nil })) {
                ForEach(ExportResolution.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("HEVC (smaller files)", isOn: Binding(
                get: { settings.hevc },
                set: { project.exportSettings.hevc = $0; project.exportSettings.platform = nil }))
            Toggle("Overlap audio between cuts", isOn: $project.overlapAudio)
            Toggle("Auto zoom on cuts", isOn: Binding(get: { project.autoZoom ?? true }, set: { project.autoZoom = $0 }))

            if let progress {
                ProgressView(value: progress) { Text("Exporting…") }
            } else {
                Button { Task { await export() } } label: {
                    Label("Save to Photos", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            if let exportedURL {
                ShareLink(item: exportedURL) {
                    Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var settings: ExportSettings { project.exportSettings }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(selected ? Theme.brand : Color.secondary.opacity(0.15), in: Capsule())
                .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func export() async {
        progress = 0
        message = nil
        defer { progress = nil }
        do {
            let url = try await Exporter.export(project: project, sourceURLs: store.sourceURLs(for: project)) { p in
                Task { @MainActor in progress = p }
            }
            exportedURL = url
            QualityReporter.send("export", project: project)
            try await PhotoLibrary.save(videoAt: url)
            message = "Saved to Photos."
        } catch is CancellationError {
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }
}
