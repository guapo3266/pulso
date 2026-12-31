import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct FacesView: View {
    @Environment(BandLink.self) private var link
    @Environment(BandControls.self) private var controls
    @State private var photo: PhotosPickerItem?
    @State private var isPickingPhoto = false
    @State private var isPickingFile = false
    // The one it is picked for, when it is only its picture
    @State private var pictured: BandFace?
    @State private var isLoading = true
    @State private var deleted: BandFace?

    private var faces: BandFaces { controls.faces }
    private var isReady: Bool { link.state == .ready }
    static let columns = [GridItem(.adaptive(minimum: 96, maximum: 140), spacing: 16)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: Self.columns, spacing: 20) {
                ForEach(faces.faces ?? []) { tile($0) }
            }
            .padding(20)
            .disabled(!isReady)
        }
        .overlay {
            if faces.faces == nil {
                if isLoading { ProgressView() } else { Button("Reintentar") { Task { await load() } }.mainAction().disabled(!isReady) }
            }
        }
        .background(Color.backdrop)
        .animation(.smooth, value: faces.faces)
        .navigationTitle("Carátulas")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu("Añadir", systemImage: "plus") {
                sources(for: nil)
            }
            .disabled(!isReady)
        }
        .photosPicker(isPresented: $isPickingPhoto, selection: $photo, matching: .images)
        // Any file: iOS does not always know what a .hwt is, and would hide it
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result { faces.open(url, for: pictured) }
        }
        .onChange(of: photo) {
            guard let picked = photo else { return }
            photo = nil
            Task { [pictured] in
                if let data = try? await picked.loadTransferable(type: Data.self) { faces.open(photo: data, for: pictured) } else { faces.problem = String(localized: "No se pudo abrir la foto") }
            }
        }
        .confirmationDialog("Se borrará de la pulsera.", isPresented: Binding { deleted != nil } set: { if !$0 { deleted = nil } }, titleVisibility: .visible, presenting: deleted) { face in
            Button("Eliminar carátula", role: .destructive) { faces.delete(face) }
        }
        .task(id: isReady) { await load() }
    }

    private func load() async {
        isLoading = true
        if isReady { await faces.load() }
        isLoading = false
    }

    @ViewBuilder private func sources(for face: BandFace?) -> some View {
        if face != nil || faces.screen?.takesPhotos == true {
            Button("Foto", systemImage: "photo") { (pictured, isPickingPhoto) = (face, true) }
        }
        Button("Archivo .hwt", systemImage: "folder") { (pictured, isPickingFile) = (face, true) }
    }

    private func tile(_ face: BandFace) -> some View {
        Button { faces.use(face) } label: { InstalledFace(face: face, isChosen: face.isCurrent) }
        .buttonStyle(CardButtonStyle())
        .accessibilityAddTraits(face.isCurrent ? .isSelected : [])
        .contextMenu {
            Menu("Vista previa", systemImage: "photo") { sources(for: face) }
            // The one in use and the band's own cannot be deleted
            if !face.isCurrent, !face.isBuiltIn {
                Button("Eliminar", systemImage: "trash", role: .destructive) { deleted = face }
            }
        }
    }
}

// One that is in the band: its picture, or its name when there is none
struct InstalledFace: View {
    @Environment(BandControls.self) private var controls
    let face: BandFace
    let isChosen: Bool

    var body: some View {
        FaceFrame(screen: controls.faces.shape, isChosen: isChosen) {
            if let cover = controls.faces.cover(face) {
                Image(uiImage: cover).resizable().scaledToFill()
            } else {
                Text(face.name.isEmpty ? "10\n08" : face.name)
                    .font(.system(face.name.isEmpty ? .largeTitle : .callout, design: .rounded, weight: .medium))
                    .foregroundStyle(.white.opacity(face.name.isEmpty ? 0.35 : 0.85))
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6)
                    // Part of the picture, which does not grow: larger letters would break the words
                    .dynamicTypeSize(...DynamicTypeSize.large)
                    .padding(8)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(face.name.isEmpty ? String(localized: "Carátula") : face.name)
    }
}

// The band's screen, with its proportions and its corners
struct FaceFrame<Content: View>: View {
    let screen: BandScreen
    var isChosen = false
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { proxy in
            let shape = outline(34, width: proxy.size.width)
            // The ring goes around it without moving it
            let inset: CGFloat = isChosen ? 5 : 0
            content
                .frame(width: max(0, proxy.size.width - 2 * inset), height: max(0, proxy.size.height - 2 * inset))
                .background(.black)
                .clipShape(shape)
                .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) }
                .contentShape(shape)
                .padding(inset)
                .overlay {
                    if isChosen {
                        outline(38, width: proxy.size.width).strokeBorder(Color.action, lineWidth: 3)
                    }
                }
        }
        .aspectRatio(CGFloat(screen.width) / CGFloat(screen.height), contentMode: .fit)
    }

    // `corner`: in pixels of a Band 10
    private func outline(_ corner: CGFloat, width: CGFloat) -> RoundedRectangle {
        screen.isRound ? RoundedRectangle(cornerRadius: width / 2, style: .circular) : RoundedRectangle(cornerRadius: width * corner / 194, style: .continuous)
    }
}
