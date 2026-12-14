import SwiftUI
import AppKit

@MainActor
final class EGAppDelegate: NSObject, NSApplicationDelegate {
    weak var vm: ErrorGunViewModel?
    var pendingURLs: [URL] = []
    private var appearanceObservation: NSKeyValueObservation?

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyOpenDockIcon()
        DesktopErrorGun.shared.registerHotKey()
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.applyOpenDockIcon() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        NSApp.applicationIconImage = nil
    }

    private func applyOpenDockIcon() {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let name = isDark ? "AppIconOpen_Dark" : "AppIconOpen_Light"
        if let url = Bundle.main.url(forResource: name, withExtension: "png")
            ?? Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "DockIcons"),
           let image = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = image
        }
    }

    func attach(_ vm: ErrorGunViewModel) {
        self.vm = vm
        DesktopErrorGun.shared.viewModel = vm
        if !pendingURLs.isEmpty {
            let urls = pendingURLs
            pendingURLs = []
            vm.loadSourceURLs(urls, autoFire: true)
        }
        DispatchQueue.main.async {
            for win in NSApp.windows where !(win is NSPanel) {
                win.backgroundColor = EGTheme.nsChassis
                win.titlebarAppearsTransparent = true
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let vm {
            vm.loadSourceURLs(urls, autoFire: true)
        } else {
            pendingURLs.append(contentsOf: urls)
        }
        application.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct ErrorGunApp: App {
    @NSApplicationDelegateAdaptor(EGAppDelegate.self) private var appDelegate
    @State private var vm = ErrorGunViewModel()

    var body: some Scene {
        Window("Error Gun", id: "main") {
            ErrorGunView(vm: vm)
                .onAppear { appDelegate.attach(vm) }
                .onOpenURL { url in vm.loadSourceURLs([url], autoFire: true) }
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Pistola de Erros no Desktop") {
                    DesktopErrorGun.shared.toggle()
                }
                .keyboardShortcut("e", modifiers: [.command, .option])

                Button("Escolher Foto(s)…") {
                    vm.openFilePicker()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Gerar Novo Erro (ZAP!)") {
                    vm.zapCurrent()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!vm.canZap)

                Divider()

                Button(vm.savedURL != nil ? "Mostrar no Finder" : "Guardar ao Lado da Original") {
                    vm.saveCurrent()
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(vm.currentOutputURL == nil)

                Button("Guardar Como…") {
                    vm.saveCurrentToFolder()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(vm.currentOutputURL == nil)

                Button("Som Personalizado de Disparo…") {
                    vm.chooseCustomSound()
                }
            }

            CommandGroup(replacing: .pasteboard) {
                Button("Colar Foto") { vm.pasteFromClipboard() }
                    .keyboardShortcut("v", modifiers: .command)

                Button("Copiar Erro Gerado") { vm.copyCurrentToClipboard() }
                    .keyboardShortcut("c", modifiers: .command)
                    .disabled(vm.currentOutputURL == nil)
            }

            CommandMenu("Modo") {
                ForEach(Array(ErrorKind.allCases.enumerated()), id: \.element.id) { idx, kind in
                    Button("\(kind.code) · \(kind.title) (\(kind.subtitle))") {
                        vm.selectedKind = kind
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: [.command, .shift])
                }

                Divider()

                Button("Trocar A ↔ B") {
                    vm.swapDualSources()
                }
                .disabled(vm.selectedKind != .dualMerge || (vm.sourceURL == nil && vm.secondSourceURL == nil))
            }

            CommandMenu("Intensidade") {
                ForEach(Array(ErrorIntensity.allCases.enumerated()), id: \.element.id) { idx, level in
                    Button("\(level.title) (\(level.roleLabel))") {
                        vm.selectedIntensity = level
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(idx + 1)")), modifiers: .command)
                }
            }

            CommandMenu("Dev") {
                Button(EGGridDebug.shared.isVisible ? "Esconder Grelha (DIN A6 · C1–C4)" : "Mostrar Grelha (DIN A6 · C1–C4)") {
                    EGGridDebug.shared.isVisible.toggle()
                }
                .keyboardShortcut("g", modifiers: [.command, .option])
            }
        }
    }
}
