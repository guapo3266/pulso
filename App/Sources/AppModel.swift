import Foundation
import Observation

@MainActor @Observable
final class AppModel {
    let store: HistoryStore
    let link: BandLink
    let controls: BandControls

    // Goes up when the history changes. Screens load with .task(id: model.revision).
    private(set) var revision = 0

    init(store: HistoryStore, link: BandLink) {
        self.store = store
        self.link = link
        controls = BandControls(link: link)
        link.onHistoryChange = { [weak self] in self?.revision += 1 }
    }

    // After an update that reads the nights in another way
    func rereadSleep() async {
        if (try? await store.rereadSleep()) == true { revision += 1 }
    }

    convenience init() {
        let store = HistoryStore(folder: .applicationSupportDirectory.appending(path: "historial"))
        self.init(store: store, link: BandLink(store: store))
    }
}
