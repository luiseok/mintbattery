import SwiftUI

@main struct MintBatteryApp: App {
    @State private var model = AppModel.live()

    var body: some Scene {
        Window("민트배터리", id: "main") {
            MainWindow(model: model)
        }
        .defaultSize(width: 720, height: 640)
        .windowResizability(.contentMinSize)
    }
}
