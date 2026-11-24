import SwiftUI

/// Under the video, above the transcript: Cut / Edit Text mode, Follow playhead, Show
/// faces, Auto preview, 9:16 preview, the speaker fade, and search.
struct TranscriptToolbar: View {
    @Bindable var model: DocumentModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var settings = model.settings
        HStack(spacing: 10) {
            Picker("Mode", selection: Binding(get: { model.textEditing }, set: { on in
                if on != model.textEditing { model.toggleTextEditing() }
            })) {
                Text("Cut").tag(false)
                Text("Edit Text").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(model.loadErrors)
            .help("Cut: mark clips and omissions. Edit Text: fix words (⇧⌘T); clips and timing are kept.")

            Button {
                model.showingSpeakers.toggle()
            } label: {
                Label("Speakers", systemImage: "person.2")
            }
            .help("The speaker roster: rename, merge, give words to a speaker (⌥⌘S)")
            .popover(isPresented: $model.showingSpeakers, arrowEdge: .bottom) { SpeakersPanel(model: model) }

            if let f = model.identifyingSpeakers {
                ProgressView(value: f).frame(width: 80)
                Text("Finding voices…").font(.caption).foregroundStyle(.secondary)
            }

            Toggle("Follow playhead", isOn: $model.followPlayhead)
                .toggleStyle(.checkbox)
                .help("Keep the playing word in view while a video plays")

            Toggle("Show faces", isOn: $settings.showFaces)
                .toggleStyle(.checkbox)
                .help("Label the faces in the video with their speaker (never exported). Needs Find Faces first.")

            Toggle("Auto preview", isOn: $settings.autoPreview)
                .toggleStyle(.checkbox)
                .help("After an edit, play the spot that changed (⇧⌘P)")

            Toggle("9:16 preview", isOn: $model.portraitPreview)
                .toggleStyle(.checkbox)
                .help("Play clips cropped to a 9:16 column that follows the speaker, as a 9:16 export looks")

            Toggle("Clip info", isOn: $settings.showClipInfo)
                .toggleStyle(.checkbox)
                .help("Show the selected clip’s name, file and notes beside the video (⌥⌘I)")

            Toggle("Title card", isOn: $settings.showTitleCard)
                .toggleStyle(.checkbox)
                .help("Show the selected clip’s title card to the right of the clip’s name and notes")

            SpeakerFadeSlider(model: model).fixedSize()

            if model.textEditing {
                Text("Editing words — clips and timing are kept. Changes apply when you switch back to Cut.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()

            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .frame(width: 160)
                    .focused($searchFocused)
                    .onSubmit { model.findNext() }
                if !model.searchText.isEmpty {
                    Text(model.searchStatus).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Button { model.findPrevious() } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless)
                        .help("Previous match (⇧⌘G)")
                    Button { model.findNext() } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless)
                        .help("Next match (⌘G)")
                    Button { model.searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
        }
        .controlSize(.small)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: model.searchFocusRequest) { _, _ in searchFocused = true }
    }
}
