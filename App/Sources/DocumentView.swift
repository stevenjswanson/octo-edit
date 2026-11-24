import SwiftUI
import Core

/// The project window: the video pane on top, transcript in the middle, clip shelf
/// at the bottom.
struct DocumentView: View {
    let model: DocumentModel
    let document: ProjectDocument

    var body: some View {
        VSplitView {
            VideoPane(model: model, preview: model.preview, locate: document.locateSource)
                .frame(minHeight: 240, idealHeight: 420)

            VStack(spacing: 0) {
                TranscriptToolbar(model: model)
                Divider()
                if !model.issues.isEmpty { IssuesBanner(issues: model.issues) }
                if let note = model.replaceNote { ReplaceNoteBanner(text: note) { model.replaceNote = nil } }
                TranscriptView(model: model, revision: model.revision, selectedClip: model.selectedClip,
                               currentWord: model.currentWord, followPlayhead: model.anyPlaying && model.followPlayhead,
                               reveal: model.reveal, inspected: model.inspected,
                               inspectRequest: model.inspectRequest, textEditing: model.textEditing,
                               searchText: model.searchText, searchStep: model.searchStep.id)
                    .overlay(alignment: .bottom) {
                        if let toast = model.toast {
                            Text(toast.text)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                                .background(.regularMaterial, in: Capsule())
                                .padding(.bottom, 12)
                                .transition(.opacity)
                        }
                    }
                    .animation(.easeInOut(duration: 0.2), value: model.toast?.id)
            }
            .frame(minHeight: 200, idealHeight: 380)

            ClipShelf(model: model)
                .frame(minHeight: 140, idealHeight: 148, maxHeight: 180)
        }
        .sheet(isPresented: Binding(get: { model.identifyRequest }, set: { model.identifyRequest = $0 })) {
            IdentifySpeakersSheet(model: model)
        }
        .sheet(isPresented: Binding(get: { model.replacing != nil }, set: { if !$0 { model.replacing = nil } })) {
            ReplaceVideoSheet(model: model, cancel: document.cancelReplaceVideo).interactiveDismissDisabled()
        }
        .sheet(isPresented: Binding(get: { model.showingExport }, set: { model.showingExport = $0 })) {
            ExportSheet(export: model.exporter, model: model, close: { model.showingExport = false })
        }
        .sheet(isPresented: Binding(get: { model.reexporting }, set: { model.reexporting = $0 })) {
            ReexportSheet(export: model.exporter, close: { model.reexporting = false }).interactiveDismissDisabled()
        }
    }
}

/// The video pane, with the selected clip's name and notes beside it and, when shown,
/// its title card to the right of those.
/// The video is the selected clip exactly as it will export (omissions cut,
/// crossfades in), or the recording itself after a click outside every clip. Both
/// players stay alive so switching is instant.
struct VideoPane: View {
    let model: DocumentModel
    let preview: PreviewModel
    let locate: () -> Void

    private var settings: PlaybackSettings { model.settings }

    var body: some View {
        HStack(spacing: 0) {
        HSplitView {
            video
                .frame(minWidth: 420)
            if settings.showClipInfo {
                VStack(alignment: .leading, spacing: 0) {
                    if let id = model.selectedClip, model.project.clip(id) != nil {
                        ClipInfoPanel(model: model, clipID: id)
                    } else {
                        HStack {
                            Text("Clip").font(.headline)
                            Spacer()
                            Button { settings.showClipInfo = false } label: { Image(systemName: "sidebar.right") }
                                .buttonStyle(.borderless)
                                .help("Hide the clip info (⌥⌘I). A strip at the window’s right edge brings it back.")
                        }
                        .controlSize(.small)
                        .padding(10)
                        Text("Select a clip to name it and add notes.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(minWidth: 240, idealWidth: 300, maxWidth: 420)
                .background(Color(nsColor: .underPageBackgroundColor))
            }
            if settings.showTitleCard {
                TitleCardPane(model: model)
                    .frame(minWidth: 150, idealWidth: 230, maxWidth: 520)
                    .background(Color(nsColor: .underPageBackgroundColor))
            }
        }
            // Where hidden panes were: a thin strip with a button that brings each back.
            if !settings.showClipInfo || !settings.showTitleCard {
                Divider()
                VStack(spacing: 4) {
                    if !settings.showClipInfo {
                        stripButton("Clip info", help: "Show the clip’s name, file and notes (⌥⌘I)") {
                            settings.showClipInfo = true
                        }
                    }
                    if !settings.showTitleCard {
                        stripButton("Title card", help: "Show the title card (⌥⌘T)") { settings.showTitleCard = true }
                    }
                    Spacer()
                }
                .frame(width: 24)
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
    }

    private func stripButton(_ title: String, help: String, show: @escaping () -> Void) -> some View {
        Button(action: show) {
            VStack(spacing: 6) {
                Image(systemName: "sidebar.right")
                Text(title).font(.caption).fixedSize()
                    .rotationEffect(.degrees(90)).frame(width: 14, height: 60)
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var video: some View {
        let showingSource = model.activePane == .source
        return VStack(spacing: 0) {
            ZStack {
                Color.black
                if model.sourceMissing {
                    VStack(spacing: 10) {
                        Image(systemName: "film.stack").font(.largeTitle).foregroundStyle(.secondary)
                        Text("Can’t find the input video").font(.headline)
                        Text(model.sourceURL?.path ?? "").font(.caption).foregroundStyle(.secondary)
                            .textSelection(.enabled).multilineTextAlignment(.center)
                        Button("Locate…", action: locate)
                    }
                    .padding()
                    .foregroundStyle(.white)
                } else {
                    PlayerView(player: model.player, isShown: showingSource, onFocus: { model.focus(.source) })
                        .overlay(alignment: .topTrailing) { SpeedBadge(watcher: model.sourceSpeed) }
                        .opacity(showingSource ? 1 : 0)
                        .allowsHitTesting(showingSource)
                    Group {
                        if let message = preview.message {
                            Text(message).foregroundStyle(.secondary)
                        } else {
                            PlayerView(player: preview.player, isShown: !showingSource, onFocus: { model.focus(.preview) })
                                .overlay(alignment: .topTrailing) { SpeedBadge(watcher: model.previewSpeed) }
                                .overlay(alignment: .topLeading) {
                                    if !preview.building, let t = preview.position {
                                        FrameBadge(t: t, fps: model.sourceFPS)
                                    }
                                }
                        }
                    }
                    .opacity(showingSource ? 0 : 1)
                    .allowsHitTesting(!showingSource)
                    if settings.showFaces {
                        FaceOverlay(model: model, preview: preview)
                    }
                    if preview.building && !showingSource {
                        ProgressView().controlSize(.small).padding(8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

struct IssuesBanner: View {
    let issues: [Issue]
    @State private var expanded = false

    var body: some View {
        let errors = issues.filter { $0.severity == .error }
        VStack(alignment: .leading, spacing: 4) {
            Button {
                expanded.toggle()
            } label: {
                HStack {
                    Image(systemName: errors.isEmpty ? "exclamationmark.triangle" : "xmark.octagon")
                    Text(summary(errors: errors.count, warnings: issues.count - errors.count))
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array((errors + issues.filter { $0.severity == .warning }).enumerated()), id: \.offset) { _, issue in
                            Text(issue.description).font(.callout.monospaced()).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(errors.isEmpty ? Color.yellow.opacity(0.18) : Color.red.opacity(0.18))
    }

    private func summary(errors: Int, warnings: Int) -> String {
        var parts: [String] = []
        if errors > 0 { parts.append("\(errors) error\(errors == 1 ? "" : "s") in transcript.md — fix them in your editor; rendering is disabled") }
        if warnings > 0 { parts.append("\(warnings) warning\(warnings == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}

/// 9:16: how long the column takes to move to a new speaker, fading to black and back
/// (0 cuts). A project setting, saved as `speakerFade` and used by exports; the
/// preview rebuilds when the slider is let go. Sits in the toolbar under the video.
struct SpeakerFadeSlider: View {
    let model: DocumentModel
    @State private var value: Double?

    var body: some View {
        let shown = value ?? model.project.settings.speakerFade
        HStack(spacing: 6) {
            Text("Speaker fade").font(.caption)
            Slider(value: Binding(get: { shown }, set: { value = $0 }), in: 0...1, step: 0.05) { editing in
                if !editing, let v = value {
                    model.setSpeakerFade(v)
                    value = nil
                }
            }
            .controlSize(.small)
            .frame(width: 100)
            Text(shown == 0 ? "cut" : String(format: "%.2f s", shown))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 42, alignment: .trailing)
        }
        .disabled(!model.canEdit)
        .help("9:16: how long a move to a new speaker takes, fading to black and back in. Saved with the project; exports use it.")
    }
}

/// The preview's frame in the source recording: its number and a time inside it in
/// the `still=` form (selectable, to copy into a clip marker).
struct FrameBadge: View {
    let t: Double
    let fps: Double

    var body: some View {
        let n = FrameClock.frame(at: t, fps: fps)
        Text("frame \(n) · \(FrameClock.timestamp(FrameClock.time(ofFrame: n, fps: fps)))")
            .font(.caption.monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.85))
            .textSelection(.enabled)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.black.opacity(0.45), in: Capsule())
            .padding(8)
            .help("This frame of the recording. The time names it exactly: use it as still= on a clip marker.")
    }
}
