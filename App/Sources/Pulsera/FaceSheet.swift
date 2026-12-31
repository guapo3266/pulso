import SwiftUI

// A face as it will look on the band, to be placed and sent
struct FaceSheet: View {
    @Environment(BandLink.self) private var link
    @Environment(BandControls.self) private var controls
    @Environment(\.dismiss) private var dismiss
    @State private var layout = PhotoFace.Layout.top
    @State private var ink = Color.white
    @State private var place: PhotoPlace
    // Where it was when the fingers came down
    @State private var start: PhotoPlace?
    // Goes back to false also when iOS takes the gesture away
    @GestureState private var isMoving = false
    @State private var isDone = false
    @State private var isAsking = false
    // Which one gives up its place
    @State private var isChoosing = false

    private let draft: BandFaces.Draft
    private let cover: UIImage?

    init(draft: BandFaces.Draft) {
        self.draft = draft
        switch draft.content {
        case .photo(let photo):
            cover = nil
            _place = State(initialValue: PhotoPlace(photo, on: draft.screen))
        case .package(let package):
            cover = BandFaces.cover(package)
            _place = State(initialValue: PhotoPlace(nil, on: draft.screen))
        }
    }

    private var faces: BandFaces { controls.faces }

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                FaceFrame(screen: draft.screen) { picture }
                    .overlay {
                        if let progress = faces.progress { InstallProgress(progress: progress) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if case .photo(let photo) = draft.content {
                    if let pictured = draft.pictured {
                        Button { save(photo, for: pictured) } label: { Text("Guardar").frame(maxWidth: .infinity) }.mainAction()
                    } else {
                        choices(photo)
                    }
                }
                if draft.pictured == nil {
                    Button { if link.info?.onlyReplacesFaces == true { choose() } else { install() } } label: { Text("Instalar").frame(maxWidth: .infinity) }
                        .mainAction()
                        .disabled(link.state != .ready || link.isSyncing || faces.progress != nil || isAsking)
                }
            }
            .padding(24)
            .background(Color.backdrop)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar", systemImage: "xmark") { dismiss() }.disabled(faces.progress != nil)
                }
            }
            .navigationDestination(isPresented: $isChoosing) {
                ReplaceView { old in
                    isChoosing = false
                    install(over: old)
                }
            }
        }
        .onChange(of: isMoving) { if !isMoving { start = nil } }
        .interactiveDismissDisabled(faces.progress != nil)
        .modifier(CallAlert(isSheet: true))
        .sensoryFeedback(.success, trigger: isDone)
        .alert(faces.problem ?? "", isPresented: Binding { faces.problem != nil } set: { if !$0 { faces.problem = nil } }) {}
    }

    @ViewBuilder private var picture: some View {
        switch draft.content {
        case .photo(let photo):
            GeometryReader { proxy in
                Group {
                    if draft.pictured == nil {
                        FacePicture(face: face(photo, layout, at: place), scale: 2.5).equatable()
                    } else {
                        Image(decorative: photo.cropping(to: place.area) ?? photo, scale: 1).resizable()
                    }
                }
                .gesture(moving(width: proxy.size.width), isEnabled: faces.progress == nil)
            }
            .accessibilityElement()
            .accessibilityLabel(draft.pictured == nil ? "Foto con la hora" : "Foto")
        case .package(let package):
            if let cover {
                Image(uiImage: cover).resizable()
            } else {
                Text(package.title).foregroundStyle(.white)
            }
        }
    }

    private func moving(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1).simultaneously(with: MagnifyGesture())
            .onChanged { value in
                let from = start ?? place
                start = from
                place = from.moved(by: value.first?.translation ?? .zero, zoomed: value.second?.magnification ?? 1, width: width)
            }
            .updating($isMoving) { _, isMoving, _ in isMoving = true }
    }

    // Each one as it would look. They follow when the finger lifts: drawing all of them at every step is too much.
    private func choices(_ photo: CGImage) -> some View {
        HStack(spacing: 16) {
            ForEach(PhotoFace.Layout.allCases) { option in
                Button { layout = option } label: {
                    FaceFrame(screen: draft.screen, isChosen: option == layout) {
                        FacePicture(face: face(photo, option, at: start ?? place), scale: 1).equatable()
                    }
                }
                .buttonStyle(CardButtonStyle())
                .accessibilityLabel(option.name)
                .accessibilityAddTraits(option == layout ? .isSelected : [])
            }
            ColorPicker("Color de la hora", selection: $ink, supportsOpacity: false)
                .labelsHidden()
                .scaleEffect(1.4)
                .frame(width: 56)
        }
        .frame(height: 104)
        .disabled(faces.progress != nil)
    }

    private func face(_ photo: CGImage, _ layout: PhotoFace.Layout, at place: PhotoPlace) -> PhotoFace {
        PhotoFace(photo: photo, screen: draft.screen, area: place.area, layout: layout, ink: PhotoFace.Ink(ink), weekdays: Weekday.fromMonday)
    }

    private func save(_ photo: CGImage, for face: BandFace) {
        faces.setCover(photo, area: place.area, for: face)
        isDone.toggle()
        dismiss()
    }

    // As the band has them now: Huawei Health may have put one there meanwhile
    private func choose() {
        isAsking = true
        Task {
            await faces.load()
            isAsking = false
            if faces.faces == nil { faces.problem = String(localized: "No se pudo instalar") } else { isChoosing = true }
        }
    }

    private func install(over old: BandFace? = nil) {
        Task {
            let isInstalled: Bool
            switch draft.content {
            case .photo(let photo):
                let face = face(photo, layout, at: place)
                let cover = UIImage(cgImage: face.preview(scale: 2 * draft.screen.detail))
                isInstalled = await faces.install(face.file(title: String(localized: "Foto")), for: draft.screen, cover: cover, over: old)
            case .package(let package):
                isInstalled = await faces.install(package.file(for: link.info), for: draft.screen, cover: cover, over: old)
            }
            guard isInstalled else { return }
            isDone.toggle()
            dismiss()
        }
    }
}

// The faces that can give up their place, on a watch that takes no new ones
struct ReplaceView: View {
    @Environment(BandControls.self) private var controls
    @State private var chosen: BandFace?
    private let replace: (BandFace) -> Void

    init(replace: @escaping (BandFace) -> Void) { self.replace = replace }

    private var options: [BandFace] { controls.faces.faces?.filter(\.isReplaceable) ?? [] }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: FacesView.columns, spacing: 20) {
                ForEach(options) { face in
                    Button { chosen = face } label: { InstalledFace(face: face, isChosen: face == chosen) }.buttonStyle(CardButtonStyle())
                }
            }
            .padding(20)
        }
        .overlay {
            if options.isEmpty {
                Text("Primero descarga una carátula gratis con Huawei Health").multilineTextAlignment(.center).padding(40)
            }
        }
        .background(Color.backdrop)
        .navigationTitle("Reemplazar")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(warning, isPresented: Binding { chosen != nil } set: { if !$0 { chosen = nil } }, titleVisibility: .visible, presenting: chosen) { face in
            Button("Reemplazar", role: .destructive) { replace(face) }
        }
    }

    private var warning: String {
        guard let name = chosen?.name, !name.isEmpty else { return String(localized: "Se borrará de la pulsera.") }
        return String(localized: "Se borrará «\(name)» de la pulsera.")
    }
}

// Drawn again only when something of it changes
private struct FacePicture: View, Equatable {
    let face: PhotoFace
    let scale: CGFloat

    var body: some View { Image(decorative: face.preview(.now, scale: scale * face.screen.detail), scale: 1).resizable() }
}

private struct InstallProgress: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.25), lineWidth: 6)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(.white, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            // All sent: the band is storing it
            if progress >= 1 { ProgressView().tint(.white) }
        }
        .frame(width: 64, height: 64)
        .padding(20)
        .background(.black.opacity(0.55), in: .circle)
        .animation(.smooth, value: progress)
        .accessibilityElement()
        .accessibilityLabel("Instalando, \(Int(progress * 100)) por ciento")
    }
}

// Which part of the photo is on the screen. It always covers it.
struct PhotoPlace: Equatable {
    private var size = CGSize(width: 1, height: 1)
    private var centre = CGPoint(x: 0.5, y: 0.5)
    private var zoom: CGFloat = 1
    // The width of the screen, for a height of 1
    private let shape: CGFloat

    init(_ photo: CGImage?, on screen: BandScreen) {
        shape = CGFloat(screen.width) / CGFloat(screen.height)
        guard let photo else { return }
        size = CGSize(width: photo.width, height: photo.height)
        centre = CGPoint(x: size.width / 2, y: size.height / 2)
    }

    var area: CGRect {
        let height = min(size.height, size.width / shape) / zoom
        let width = height * shape
        return CGRect(x: min(max(0, centre.x - width / 2), size.width - width), y: min(max(0, centre.y - height / 2), size.height - height), width: width, height: height)
    }

    func moved(by translation: CGSize, zoomed: CGFloat, width: CGFloat) -> PhotoPlace {
        var new = self
        new.zoom = min(6, max(1, zoom * zoomed))
        let before = area
        let scale = new.area.width / width
        new.centre = CGPoint(x: before.midX - translation.width * scale, y: before.midY - translation.height * scale)
        // Not further than it can go, or the way back would begin with nothing moving
        let kept = new.area
        new.centre = CGPoint(x: kept.midX, y: kept.midY)
        return new
    }
}

extension PhotoFace.Layout {
    var name: String {
        switch self {
        case .top: String(localized: "Hora arriba")
        case .bottom: String(localized: "Hora abajo")
        case .tall: String(localized: "Hora grande")
        }
    }
}

extension PhotoFace.Ink {
    init(_ color: Color) {
        let parts = color.resolve(in: EnvironmentValues())
        func byte(_ part: Float) -> UInt8 { UInt8(max(0, min(1, part)) * 255) }
        self.init(red: byte(parts.red), green: byte(parts.green), blue: byte(parts.blue))
    }
}

extension PhotoFace.Moment {
    static var now: PhotoFace.Moment {
        let parts = Calendar.current.dateComponents([.hour, .minute, .weekday, .day], from: Date())
        return PhotoFace.Moment(hour: parts.hour ?? 10, minute: parts.minute ?? 8, weekday: ((parts.weekday ?? 2) + 5) % 7 + 1, day: parts.day ?? 1)
    }
}

extension Weekday {
    // LUN, MAR ... DOM
    static var fromMonday: [String] {
        let names = Calendar.current.shortStandaloneWeekdaySymbols.map { String($0.prefix(3)).uppercased() }
        return Array(names[1...]) + [names[0]]
    }
}
