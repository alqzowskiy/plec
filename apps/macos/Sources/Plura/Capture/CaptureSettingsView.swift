import AppKit
import Carbon.HIToolbox
import SwiftUI

struct CaptureSettingsView: View {
    let controller: CaptureController
    @State private var recorderMessage: String?

    init(controller: CaptureController = .shared) {
        self.controller = controller
    }

    private var problem: String? {
        recorderMessage ?? controller.failureMessage
    }

    var body: some View {
        Form {
            Section {
                Toggle(
                    CaptureStrings.Settings.enable,
                    isOn: Binding(
                        get: { controller.isEnabled },
                        set: { controller.setEnabled($0) }
                    )
                )
                LabeledContent(CaptureStrings.Settings.shortcut) {
                    HStack(spacing: 8) {
                        ShortcutRecorder(controller: controller, message: $recorderMessage)
                        Button(CaptureStrings.Settings.reset) {
                            recorderMessage = nil
                            controller.resetShortcut()
                        }
                        .disabled(controller.shortcut == .standard && controller.failureMessage == nil)
                    }
                }
                .disabled(!controller.isEnabled)
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } footer: {
                Text(CaptureStrings.Settings.shortcutFooter)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle(
                    CaptureStrings.Settings.showMenuBar,
                    isOn: Binding(
                        get: { controller.showsMenuBarItem },
                        set: { controller.setShowsMenuBarItem($0) }
                    )
                )
            } footer: {
                Text(CaptureStrings.Settings.menuBarFooter)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct ShortcutRecorder: View {
    let controller: CaptureController
    @Binding var message: String?
    @State private var isRecording = false
    @State private var monitor = ShortcutRecordingMonitor()

    var body: some View {
        Button {
            isRecording.toggle()
        } label: {
            Text(verbatim: isRecording ? CaptureStrings.Settings.recording : controller.shortcut.displayString)
                .font(.system(.body, design: .rounded, weight: .medium))
                .frame(minWidth: 110)
        }
        .buttonStyle(.bordered)
        .tint(isRecording ? .accentColor : nil)
        .accessibilityLabel(CaptureStrings.Settings.shortcut)
        .accessibilityValue(controller.shortcut.displayString)
        .accessibilityHint(CaptureStrings.Settings.recorderHint)
        .onChange(of: isRecording) { _, recording in
            if recording {
                message = nil
                monitor.start { event in
                    handle(event)
                }
            } else {
                monitor.stop()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            isRecording = false
        }
        .onDisappear {
            isRecording = false
            monitor.stop()
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        let plainEscape =
            Int(event.keyCode) == kVK_Escape
            && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty
        if plainEscape {
            isRecording = false
            return nil
        }
        guard let candidate = CaptureShortcut(event: event) else {
            return event
        }
        do {
            try candidate.validate()
        } catch {
            message = error.message
            return nil
        }
        message = nil
        controller.setShortcut(candidate)
        isRecording = false
        return nil
    }
}

@MainActor
final class ShortcutRecordingMonitor {
    private var token: Any?

    func start(_ handler: @escaping (NSEvent) -> NSEvent?) {
        stop()
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: handler)
    }

    func stop() {
        if let token {
            NSEvent.removeMonitor(token)
        }
        token = nil
    }
}
