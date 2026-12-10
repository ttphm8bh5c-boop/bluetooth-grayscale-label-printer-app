import SwiftUI

@main
struct B1ProPhotoPrinterApp: App {
    @StateObject private var settings: AppSettingsStore
    @StateObject private var transport: B1ProBluetoothTransport

    init() {
        let store = AppSettingsStore()
        _settings = StateObject(wrappedValue: store)
        _transport = StateObject(wrappedValue: B1ProBluetoothTransport(settings: store))
    }

    var body: some Scene {
        WindowGroup {
            MainContentView(settings: settings, transport: transport)
                .task {
                    await transport.reconnectSavedPrinterIfAvailable()
                }
        }
    }
}
