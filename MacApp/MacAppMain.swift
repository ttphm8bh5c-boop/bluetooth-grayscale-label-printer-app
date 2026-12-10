import AppKit
import SwiftUI

@main
struct BluetoothGrayscaleLabelPrinterMacApp: App {
    @StateObject private var settings: AppSettingsStore
    @StateObject private var transport: B1ProBluetoothTransport

    init() {
        let store = AppSettingsStore()
        _settings = StateObject(wrappedValue: store)
        _transport = StateObject(wrappedValue: B1ProBluetoothTransport(settings: store))
    }

    var body: some Scene {
        WindowGroup("藍牙灰階照片標籤機 v\(MacMainView.appVersion)") {
            MacMainView(settings: settings, transport: transport)
                .frame(minWidth: 840, minHeight: 620)
        }
        .defaultSize(width: 980, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("從相簿選擇照片…") {
                    NotificationCenter.default.post(name: MacAppActionNotification.openPhotosLibrary, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("選擇照片檔案…") {
                    NotificationCenter.default.post(name: MacAppActionNotification.openPhotoPanel, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("貼上剪貼簿圖片") {
                    NotificationCenter.default.post(name: MacAppActionNotification.pasteClipboardImage, object: nil)
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])

                Divider()

                Button("列印 1 張") {
                    NotificationCenter.default.post(name: MacAppActionNotification.triggerPrint, object: nil)
                }
                .keyboardShortcut("p", modifiers: [.command])
            }

            CommandMenu("模式與印表機") {
                Button("便條紙模式") {
                    NotificationCenter.default.post(name: MacAppActionNotification.switchToMemo, object: nil)
                }
                .keyboardShortcut("1", modifiers: [.command])

                Button("照片模式") {
                    NotificationCenter.default.post(name: MacAppActionNotification.switchToPhoto, object: nil)
                }
                .keyboardShortcut("2", modifiers: [.command])

                Divider()

                Button("藍牙印表機設定…") {
                    NotificationCenter.default.post(name: MacAppActionNotification.showPrinterSettings, object: nil)
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])

                Button("紙張與濃淡設定…") {
                    NotificationCenter.default.post(name: MacAppActionNotification.showPaperSettings, object: nil)
                }
                .keyboardShortcut(",", modifiers: [.command, .shift])
            }
        }
    }
}
