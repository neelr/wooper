import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct FilmView: View {
    @State private var model = FilmModel()
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var importingFiles = false
    @State private var comparing = false
    @State private var fineTuning = false
    @State private var credits = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let wide = geometry.size.width > 680 && geometry.size.height > 420
                Group {
                    if model.preview == nil {
                        emptyState
                    } else if wide {
                        HStack(spacing: 26) {
                            photo.padding(.vertical, 8)
                            ScrollView { controls.padding(.vertical, 20) }
                                .scrollIndicators(.hidden)
                                .frame(width: min(320, geometry.size.width * 0.33))
                        }
                        .padding(.horizontal, 24)
                    } else {
                        VStack(spacing: 12) {
                            photo.frame(maxHeight: .infinity)
                            ScrollView { controls.padding(.bottom, 12) }
                                .scrollIndicators(.hidden)
                                .frame(maxHeight: min(fineTuning ? 405 : 310, geometry.size.height * 0.6))
                        }
                        .padding(.horizontal, 18)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color.paperyBg.ignoresSafeArea())
            .navigationTitle("film")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    PhotosPicker(selection: $selectedPhoto, matching: .images, preferredItemEncoding: .current) {
                        Image(systemName: "photo.badge.plus").frame(width: 36, height: 40).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Import photo")
                    .disabled(model.busy)
                    Button { importingFiles = true } label: {
                        Image(systemName: "folder").frame(width: 36, height: 40).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Import photo from Files")
                    .disabled(model.busy)
                }
            }
            .overlay {
                if model.importing {
                    ProgressView("developing…")
                        .font(.system(.caption, design: .monospaced))
                        .padding(22).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let error = model.error {
                    VStack(spacing: 6) {
                        Text(error).font(.system(.caption, design: .monospaced))
                        if model.needsPhotoPermission {
                            Button("open settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                            }
                        }
                    }.padding(12).frame(maxWidth: .infinity).background(Color.paperyBg)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first, url.isFileURL, !model.busy else { return false }
                Task { await model.importFile(url) }
                return true
            }
        }
        .tint(Color.paperyInk)
        .preferredColorScheme(.light)
        .task { await model.restore() }
        .task(id: selectedPhoto) {
            guard let item = selectedPhoto else { return }
            await model.importItem(item)
            selectedPhoto = nil
        }
        .onChange(of: model.recipe) { _, _ in model.changed() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { Task { await model.flush() } }
        }
        .onDisappear { comparing = false; Task { await model.flush() } }
        .fileImporter(isPresented: $importingFiles, allowedContentTypes: [.image, .rawImage]) { result in
            switch result {
            case .success(let url): Task { await model.importFile(url) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { model.error = error.localizedDescription }
            }
        }
        .sheet(isPresented: $credits) { creditsView }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "camera.filters")
                .font(.system(size: 42, weight: .ultraLight)).foregroundStyle(Color.paperyInk)
            Text("a little more feeling.")
                .font(.system(size: 22, weight: .medium, design: .monospaced))
            Text("everyday, outside, after dark.\npick a photo. find its film.")
                .font(.system(size: 13, design: .monospaced)).foregroundStyle(Color.paperyMeta)
                .multilineTextAlignment(.center).lineSpacing(5)
            PhotosPicker(selection: $selectedPhoto, matching: .images, preferredItemEncoding: .current) {
                Label("choose a photo", systemImage: "plus")
                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 26).padding(.vertical, 16)
                    .background(Color.paperyInk, in: Capsule()).foregroundStyle(Color.paperyBg)
            }
            .disabled(model.busy)
            Button("or import from files") { importingFiles = true }
                .font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.paperyMeta)
                .padding(8).disabled(model.busy)
        }
        .padding(28)
    }

    private var photo: some View {
        GeometryReader { geo in
            ZStack {
                if let image = comparing ? model.original : model.preview {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .accessibilityLabel(comparing ? "Original photo" : "Film preview")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottomTrailing) {
                Label(comparing ? "original" : "compare", systemImage: "square.on.square")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 13).frame(height: 44)
                    .background(.regularMaterial, in: Capsule())
                    .contentShape(Capsule())
                    .onLongPressGesture(minimumDuration: 0.01, maximumDistance: 80, pressing: { comparing = $0 }, perform: {})
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(comparing ? "Original photo" : "Compare with original")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Hold to see the original")
                    .accessibilityAction { comparing.toggle() }
                    .padding(10)
            }
            .overlay(alignment: .topTrailing) {
                if model.rendering { ProgressView().padding(12).background(.regularMaterial, in: Circle()).padding(10) }
            }
        }
        .frame(minHeight: 100)
    }

    private var controls: some View {
        VStack(spacing: 16) {
            HStack(spacing: 10) {
                ForEach(FilmLook.allCases) { look in
                    Button {
                        let light = model.recipe.light
                        model.recipe = .starting(look)
                        model.recipe.light = light
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        VStack(spacing: 7) {
                            GeometryReader { geo in
                                if let image = model.thumbnails[look] {
                                    Image(uiImage: image).resizable().scaledToFill()
                                        .frame(width: geo.size.width, height: 58).clipped()
                                }
                            }
                            .frame(height: 58)
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                            .padding(3)
                            .overlay {
                                RoundedRectangle(cornerRadius: 12)
                                    .strokeBorder(model.recipe.look == look ? Color.paperyInk : .clear, lineWidth: 1.5)
                            }
                            Text(look.title).font(.system(size: 12, weight: model.recipe.look == look ? .semibold : .regular, design: .monospaced))
                                .lineLimit(1).minimumScaleFactor(0.8)
                            Text(look.rawValue).font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(Color.paperyMeta)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(look.rawValue + ". " + look.title + ". " + look.caption)
                    .accessibilityAddTraits(model.recipe.look == look ? .isSelected : [])
                }
            }
            VStack(spacing: 6) {
                adjustment("light", value: $model.recipe.light, range: -2...2, text: String(format: "%+.1f", model.recipe.light))
                adjustment("strength", value: $model.recipe.amount, range: 0...1)
            }
            DisclosureGroup("fine tune", isExpanded: $fineTuning) {
                VStack(spacing: 8) {
                    adjustment("warmth", value: $model.recipe.warmth, range: -1...1)
                    adjustment("grain", value: $model.recipe.grain, range: 0...1)
                    adjustment("glow", value: $model.recipe.glow, range: 0...1)
                }.padding(.top, 12)
            }
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(Color.paperyMeta)
            HStack(spacing: 12) {
                Button { credits = true } label: {
                    Image(systemName: "info.circle").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                    .accessibilityLabel("About film looks")
                Button { model.recipe = .starting(model.recipe.look) } label: {
                    Text("reset").font(.system(size: 12, design: .monospaced))
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                Spacer(minLength: 0)
                Button { Task { await model.save() } } label: {
                    HStack(spacing: 8) {
                        if model.saving { ProgressView().tint(Color.paperyBg) }
                        else { Image(systemName: model.saved ? "checkmark" : "arrow.down") }
                        Text(model.saved ? "saved" : model.saving ? "saving…" : "save photo")
                    }
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .padding(.horizontal, 20).frame(height: 46)
                    .background(Color.paperyInk, in: Capsule()).foregroundStyle(Color.paperyBg)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(model.busy || model.saved)
                .accessibilityLabel(model.saved ? "Photo saved" : "Save photo")
            }
        }
        .disabled(model.busy)
    }

    private func adjustment(_ name: String, value: Binding<Double>, range: ClosedRange<Double>, text: String? = nil) -> some View {
        HStack(spacing: 10) {
            Text(name).frame(width: 62, alignment: .leading)
            Slider(value: value, in: range).accessibilityLabel(name)
            Text(text ?? String(format: "%.0f", value.wrappedValue * 100))
                .monospacedDigit().frame(width: 32, alignment: .trailing)
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(Color.paperyInk)
    }

    private var creditsView: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("three looks. your photo.").font(.system(.title2, design: .monospaced))
                    ForEach(FilmLook.allCases) { look in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(look.title).bold()
                            Text(look.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("Your original stays untouched. Edits are kept on this phone, and Save Photo adds a full-resolution JPEG copy to Photos. RAW support depends on the camera format. Live Photos import as a still.")
                    Text(Bundle.main.url(forResource: "Papery-Film-Credits", withExtension: "txt")
                        .flatMap { try? String(contentsOf: $0) } ?? "Film profiles: RawTherapee Film Simulation Collection, CC BY-SA 4.0.")
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                }.padding(24)
            }
            .background(Color.paperyBg)
            .navigationTitle("about film").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("done") { credits = false } } }
        }
    }
}
