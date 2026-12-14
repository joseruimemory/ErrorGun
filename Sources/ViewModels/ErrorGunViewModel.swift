import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ErrorShotHistoryItem: Identifiable {
    let id = UUID()
    let sourceURL: URL
    let secondSourceURL: URL?
    let outputURL: URL
    let seed: UInt64
    let intensity: ErrorIntensity
    let kind: ErrorKind
    let preview: NSImage?

    var seedHex: String {
        String(format: "#%04X", UInt16(truncatingIfNeeded: seed))
    }
}

@Observable
@MainActor
final class ErrorGunViewModel {
    var selectedKind: ErrorKind = .tileFault {
        didSet {
            UserDefaults.standard.set(selectedKind.rawValue, forKey: "eg.kind")
            if oldValue != selectedKind {
                ErrorSoundEngine.shared.playPowerClick(intensity: selectedIntensity)
            }
        }
    }
    var selectedIntensity: ErrorIntensity = .fault {
        didSet {
            UserDefaults.standard.set(selectedIntensity.rawValue, forKey: "eg.intensity")
            if oldValue != selectedIntensity {
                ErrorSoundEngine.shared.playPowerClick(intensity: selectedIntensity)
            }
        }
    }
    var isMuted: Bool = false {
        didSet {
            UserDefaults.standard.set(isMuted, forKey: "eg.muted")
            ErrorSoundEngine.shared.isMuted = isMuted
        }
    }

    var sourceURL: URL?
    var sourceName: String = ""
    var originalPreview: NSImage?

    var secondSourceURL: URL?
    var secondSourceName: String = ""
    var secondOriginalPreview: NSImage?

    var currentOutputURL: URL?
    var savedURL: URL?
    var currentMutatedPreview: NSImage?
    var currentSeedHex: String?
    var history: [ErrorShotHistoryItem] = []

    var isZapping: Bool = false
    var showChamberFlash: Bool = false
    var flashID: UUID = UUID()
    var statusBanner: String?
    var lifetimeErrorsCreated: Int = 0

    var canZap: Bool {
        guard !isZapping else { return false }
        switch selectedKind {
        case .tileFault: return sourceURL != nil
        case .dualMerge: return sourceURL != nil && secondSourceURL != nil
        }
    }

    var activePairLabel: String {
        if selectedKind == .dualMerge {
            if !sourceName.isEmpty && !secondSourceName.isEmpty {
                return "\(sourceName) × \(secondSourceName)"
            } else if !sourceName.isEmpty {
                return "A: \(sourceName) · falta B"
            }
        }
        return sourceName
    }

    private let sessionFolder: URL

    init() {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("ErrorGun-\(UUID().uuidString.prefix(8))", isDirectory: true)
        self.sessionFolder = tmp

        if let rawKind = UserDefaults.standard.string(forKey: "eg.kind"),
           let k = ErrorKind(rawValue: rawKind) {
            self.selectedKind = k
        }
        if let raw = UserDefaults.standard.string(forKey: "eg.intensity"),
           let i = ErrorIntensity(rawValue: raw) {
            self.selectedIntensity = i
        }
        self.isMuted = UserDefaults.standard.bool(forKey: "eg.muted")
        ErrorSoundEngine.shared.isMuted = self.isMuted
        self.lifetimeErrorsCreated = UserDefaults.standard.integer(forKey: "eg.lifetimeErrors")
    }

    private func isImageFile(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        return UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }

    func loadSourceURLs(_ urls: [URL], autoFire: Bool = true) {
        let images = urls.filter(isImageFile)
        guard !images.isEmpty else { return }

        if images.count >= 2 {
            selectedKind = .dualMerge
            setSlotA(images[0])
            setSlotB(images[1])
            ErrorSoundEngine.shared.playTargetLock()
            if autoFire { zapCurrent() }
            return
        }

        let single = images[0]
        if selectedKind == .dualMerge {
            if sourceURL == nil {
                setSlotA(single)
                ErrorSoundEngine.shared.playTargetLock()
                statusBanner = "Imagem A carregada — escolhe a imagem B"
            } else if secondSourceURL == nil {
                setSlotB(single)
                ErrorSoundEngine.shared.playTargetLock()
                if autoFire { zapCurrent() }
            } else {
                setSlotB(single)
                ErrorSoundEngine.shared.playTargetLock()
                if autoFire { zapCurrent() }
            }
        } else {
            loadSourceURL(single, autoFire: autoFire)
        }
    }

    func loadSourceURL(_ url: URL, autoFire: Bool = true) {
        guard isImageFile(url) else { return }
        setSlotA(url)
        currentOutputURL = nil
        savedURL = nil
        currentMutatedPreview = nil
        currentSeedHex = nil
        statusBanner = nil
        ErrorSoundEngine.shared.playTargetLock()

        if autoFire && canZap {
            zapCurrent()
        }
    }

    func loadSlot(_ slot: Int, url: URL, autoFire: Bool = true) {
        guard isImageFile(url) else { return }
        if slot == 0 {
            setSlotA(url)
        } else {
            setSlotB(url)
        }
        ErrorSoundEngine.shared.playTargetLock()
        if autoFire && canZap {
            zapCurrent()
        } else if selectedKind == .dualMerge {
            statusBanner = sourceURL == nil ? "Escolhe a imagem A" : "Escolhe a imagem B"
        }
    }

    func swapDualSources() {
        guard sourceURL != nil || secondSourceURL != nil else { return }
        (sourceURL, secondSourceURL) = (secondSourceURL, sourceURL)
        (sourceName, secondSourceName) = (secondSourceName, sourceName)
        (originalPreview, secondOriginalPreview) = (secondOriginalPreview, originalPreview)
        ErrorSoundEngine.shared.playPowerClick(intensity: selectedIntensity)
        if canZap {
            zapCurrent()
        }
    }

    private func setSlotA(_ url: URL) {
        let info = ErrorEngine.inspectImage(at: url)
        sourceURL = url
        sourceName = url.lastPathComponent
        originalPreview = info.preview
    }

    private func setSlotB(_ url: URL) {
        let info = ErrorEngine.inspectImage(at: url)
        secondSourceURL = url
        secondSourceName = url.lastPathComponent
        secondOriginalPreview = info.preview
    }

    func openFilePicker(forSlot slot: Int? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = (slot == nil)
        panel.allowedContentTypes = [.image]
        panel.prompt = slot == 0 ? "Carregar A" : (slot == 1 ? "Carregar B" : "Carregar")
        if panel.runModal() == .OK {
            if let slot, let first = panel.urls.first {
                loadSlot(slot, url: first, autoFire: true)
            } else {
                loadSourceURLs(panel.urls, autoFire: true)
            }
        }
    }

    func chooseCustomSound() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio]
        panel.prompt = "Usar Som"
        panel.message = "Escolhe um ficheiro .wav, .aiff ou .mp3 para o disparo do raio."
        if panel.runModal() == .OK, let url = panel.url {
            ErrorSoundEngine.shared.loadCustomSound(url: url, persist: true)
            ErrorSoundEngine.shared.playZap(intensity: selectedIntensity)
            statusBanner = "Som personalizado: \(url.lastPathComponent)"
        }
    }

    func pasteFromClipboard() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            loadSourceURLs(urls, autoFire: true)
            return
        }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? FileManager.default.createDirectory(at: sessionFolder, withIntermediateDirectories: true)
            let tmpFile = sessionFolder.appendingPathComponent("clipboard-\(Int(Date().timeIntervalSince1970)).png")
            if (try? png.write(to: tmpFile)) != nil {
                loadSourceURLs([tmpFile], autoFire: true)
            }
        }
    }

    /// Dispara o Error Gun sobre a(s) fotografia(s) na câmara, gerando sempre uma seed nova e irrepetível.
    func zapCurrent() {
        guard canZap, let firstURL = sourceURL else { return }
        let kind = selectedKind
        let secondURL = secondSourceURL
        if kind == .dualMerge && secondURL == nil { return }

        isZapping = true
        let intensity = selectedIntensity
        let seed = UInt64.random(in: 1...UInt64.max)
        let seedHex = String(format: "%04X", UInt16(truncatingIfNeeded: seed))
        let outDir = sessionFolder

        withAnimation(.easeOut(duration: 0.14)) {
            flashID = UUID()
            showChamberFlash = true
        }
        ErrorSoundEngine.shared.playZap(intensity: intensity)

        Task {
            let outcome: Result<ErrorRenderResult, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    switch kind {
                    case .tileFault:
                        try ErrorEngine.apply(
                            sourceURL: firstURL,
                            kind: .tileFault,
                            intensity: intensity,
                            seed: seed,
                            outputDirectory: outDir,
                            nameSuffix: "_err_\(seedHex)"
                        )
                    case .dualMerge:
                        try ErrorEngine.applyDual(
                            firstURL: firstURL,
                            secondURL: secondURL!,
                            intensity: intensity,
                            seed: seed,
                            outputDirectory: outDir,
                            nameSuffix: "_err_\(seedHex)"
                        )
                    }
                }
            }.value

            withAnimation(.easeOut(duration: 0.20)) {
                showChamberFlash = false
            }
            isZapping = false

            switch outcome {
            case .success(let res):
                let preview = NSImage(contentsOf: res.outputURL)
                withAnimation(.spring(response: 0.30, dampingFraction: 0.72)) {
                    currentOutputURL = res.outputURL
                    savedURL = nil
                    currentMutatedPreview = preview
                    currentSeedHex = res.seedHex
                }
                let entry = ErrorShotHistoryItem(
                    sourceURL: firstURL,
                    secondSourceURL: kind == .dualMerge ? secondURL : nil,
                    outputURL: res.outputURL,
                    seed: res.seed,
                    intensity: intensity,
                    kind: kind,
                    preview: preview
                )
                history.insert(entry, at: 0)
                if history.count > 12 { history.removeLast() }
                bumpLifetimeCount()
                statusBanner = "\(kind.title) \(res.seedHex) · \(res.outputWidth)×\(res.outputHeight)"
            case .failure(let err):
                statusBanner = err.localizedDescription
            }
        }
    }

    func selectHistoryItem(_ item: ErrorShotHistoryItem) {
        currentOutputURL = item.outputURL
        savedURL = item.outputURL.path.hasPrefix(sessionFolder.path) ? nil : item.outputURL
        currentMutatedPreview = item.preview
        currentSeedHex = item.seedHex
        statusBanner = "\(item.kind.title) \(item.seedHex) · selecionada"
    }

    func clearChamber() {
        sourceURL = nil
        sourceName = ""
        originalPreview = nil
        secondSourceURL = nil
        secondSourceName = ""
        secondOriginalPreview = nil
        currentOutputURL = nil
        savedURL = nil
        currentMutatedPreview = nil
        currentSeedHex = nil
        history.removeAll()
        statusBanner = nil
    }

    struct DesktopErrorSummary {
        let pillText: String
        let hudText: String
    }

    /// Disparo direto da Pistola no Desktop / Finder (`⌥⌘E`) em modo 01 Tile Fault.
    func zapFromDesktop(url: URL, intensity: ErrorIntensity) async -> DesktopErrorSummary {
        let seed = UInt64.random(in: 1...UInt64.max)
        let seedHex = String(format: "%04X", UInt16(truncatingIfNeeded: seed))
        let folder = url.deletingLastPathComponent()

        let outcome: Result<ErrorRenderResult, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                try ErrorEngine.apply(
                    sourceURL: url,
                    kind: .tileFault,
                    intensity: intensity,
                    seed: seed,
                    outputDirectory: folder,
                    nameSuffix: "_err_\(seedHex)"
                )
            }
        }.value

        switch outcome {
        case .success(let res):
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([res.outputURL as NSURL])

            setSlotA(url)
            let preview = NSImage(contentsOf: res.outputURL)
            currentOutputURL = res.outputURL
            savedURL = res.outputURL
            currentMutatedPreview = preview
            currentSeedHex = res.seedHex

            let entry = ErrorShotHistoryItem(
                sourceURL: url,
                secondSourceURL: nil,
                outputURL: res.outputURL,
                seed: res.seed,
                intensity: intensity,
                kind: .tileFault,
                preview: preview
            )
            history.insert(entry, at: 0)
            if history.count > 12 { history.removeLast() }
            bumpLifetimeCount()

            let pill = "Tile Fault \(res.seedHex) · \(res.outputURL.lastPathComponent) · ⌘V"
            let hud = "Erro gerado: \(res.outputURL.lastPathComponent) (\(res.seedHex)) · copiado (⌘V)"
            statusBanner = hud
            return DesktopErrorSummary(pillText: pill, hudText: hud)

        case .failure(let err):
            statusBanner = err.localizedDescription
            return DesktopErrorSummary(pillText: err.localizedDescription, hudText: err.localizedDescription)
        }
    }

    /// Disparo duplo da Pistola no Desktop / Finder (`⌥⌘E`) em modo 02 Dual Merge:
    /// colide duas imagens escolhidas em voo, grava `fotoA_x_fotoB_err_XXXX.jpg` ao lado da 2.ª foto e copia (`⌘V`).
    func zapDualFromDesktop(firstURL: URL, secondURL: URL, intensity: ErrorIntensity) async -> DesktopErrorSummary {
        let seed = UInt64.random(in: 1...UInt64.max)
        let seedHex = String(format: "%04X", UInt16(truncatingIfNeeded: seed))
        let folder = secondURL.deletingLastPathComponent()

        let outcome: Result<ErrorRenderResult, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                try ErrorEngine.applyDual(
                    firstURL: firstURL,
                    secondURL: secondURL,
                    intensity: intensity,
                    seed: seed,
                    outputDirectory: folder,
                    nameSuffix: "_err_\(seedHex)"
                )
            }
        }.value

        switch outcome {
        case .success(let res):
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([res.outputURL as NSURL])

            setSlotA(firstURL)
            setSlotB(secondURL)
            let preview = NSImage(contentsOf: res.outputURL)
            currentOutputURL = res.outputURL
            savedURL = res.outputURL
            currentMutatedPreview = preview
            currentSeedHex = res.seedHex

            let entry = ErrorShotHistoryItem(
                sourceURL: firstURL,
                secondSourceURL: secondURL,
                outputURL: res.outputURL,
                seed: res.seed,
                intensity: intensity,
                kind: .dualMerge,
                preview: preview
            )
            history.insert(entry, at: 0)
            if history.count > 12 { history.removeLast() }
            bumpLifetimeCount()

            let pill = "Dual Merge \(res.seedHex) · \(res.outputURL.lastPathComponent) · ⌘V"
            let hud = "Colisão: \(res.outputURL.lastPathComponent) (\(res.seedHex)) · copiada (⌘V)"
            statusBanner = hud
            return DesktopErrorSummary(pillText: pill, hudText: hud)

        case .failure(let err):
            statusBanner = err.localizedDescription
            return DesktopErrorSummary(pillText: err.localizedDescription, hudText: err.localizedDescription)
        }
    }

    func copyCurrentToClipboard() {
        guard let url = currentOutputURL else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
        ErrorSoundEngine.shared.playPowerClick(intensity: .fault)
        statusBanner = "Erro copiado — cola onde quiseres (⌘V)"
    }

    func saveCurrent() {
        if let savedURL {
            NSWorkspace.shared.activateFileViewerSelecting([savedURL])
            return
        }
        guard let src = currentOutputURL else { return }
        if NSEvent.modifierFlags.contains(.option) {
            saveCurrentToFolder()
            return
        }
        let tmpPath = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let anchor = (selectedKind == .dualMerge ? (secondSourceURL ?? sourceURL) : sourceURL)
        guard let anchor, !anchor.standardizedFileURL.path.hasPrefix(tmpPath) else {
            saveCurrentToFolder()
            return
        }
        let folder = anchor.deletingLastPathComponent()
        let base = src.deletingPathExtension().lastPathComponent
        let ext = src.pathExtension
        var dest = folder.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = folder.appendingPathComponent("\(base)-\(n).\(ext)")
            n += 1
        }
        if (try? FileManager.default.copyItem(at: src, to: dest)) != nil {
            savedURL = dest
            ErrorSoundEngine.shared.playPowerClick(intensity: .fault)
            statusBanner = "Guardado: \(dest.lastPathComponent)"
        }
    }

    func saveCurrentToFolder() {
        guard let src = currentOutputURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.jpeg]
        panel.nameFieldStringValue = src.lastPathComponent
        panel.prompt = "Guardar"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        try? FileManager.default.removeItem(at: dest)
        if (try? FileManager.default.copyItem(at: src, to: dest)) != nil {
            savedURL = dest
            ErrorSoundEngine.shared.playPowerClick(intensity: .fault)
            statusBanner = "Guardado em \(dest.lastPathComponent)"
        }
    }

    private func bumpLifetimeCount() {
        lifetimeErrorsCreated += 1
        UserDefaults.standard.set(lifetimeErrorsCreated, forKey: "eg.lifetimeErrors")
    }
}
