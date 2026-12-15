import AppKit
import ApplicationServices
import Carbon.HIToolbox
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers
import os

/// Pistola de Erros no Desktop & nos 4 modos do Finder (`⌥⌘E`):
/// - `⌥⌘E` (ou botão PISTOLA) arma a mira ótica Braun em todos os ecrãs (sem conflito com `⌥⌘Z` nem `⌥⌘S`).
/// - Teclas `1` (`Leve`) / `2` (`Falha`) / `3` (`Colapso`) ou roda do rato mudam a intensidade em pleno voo.
/// - Clique sobre qualquer imagem no Desktop ou em Ícones, Lista, Colunas ou Galeria dispara um feixe laser
///   com efeito de fratura de blocos (*tiles*) em Core Animation acima da mira, cria uma variação única ao lado
///   (`foto_err_A4F2.jpg`, sem tocar na original) e copia-a para o clipboard (`⌘V`).
@Observable
@MainActor
final class DesktopErrorGun {
    static let shared = DesktopErrorGun()

    private(set) var aiming = false
    private(set) var pendingFirstURL: URL?
    private(set) var pendingFirstPoint: NSPoint?
    weak var viewModel: ErrorGunViewModel?

    private var windows: [ErrorAimWindow] = []
    private var hotKey: EventHotKeyRef?
    private var keyMonitors: [Any] = []
    private var firing = false
    private var generation = 0
    private var alertOpen = false
    private var askedSystem = false

    static let log = Logger(subsystem: "com.mundofantasma.errorgun", category: "pistola")

    private init() {}

    func registerHotKey() {
        guard hotKey == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            Task { @MainActor in DesktopErrorGun.shared.toggle() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x4552_474E), id: 1) // 'ERGN'
        let status = RegisterEventHotKey(
            UInt32(kVK_ANSI_E),
            UInt32(cmdKey | optionKey),
            id,
            GetApplicationEventTarget(),
            0,
            &hotKey
        )
        Self.log.notice("atalho ⌥⌘E registado: \(status == noErr ? "sim" : "erro \(status)", privacy: .public)")
    }

    func toggle() { aiming ? putDown() : takeUp() }

    var currentKind: ErrorKind { viewModel?.selectedKind ?? .tileFault }
    var currentIntensity: ErrorIntensity { viewModel?.selectedIntensity ?? .fault }

    func setKind(_ kind: ErrorKind) {
        viewModel?.selectedKind = kind
        if kind != .dualMerge {
            pendingFirstURL = nil
            pendingFirstPoint = nil
        }
        for w in windows { w.contentView?.needsDisplay = true }
    }

    func toggleKind() {
        setKind(currentKind == .tileFault ? .dualMerge : .tileFault)
    }

    func clearPendingFirst() {
        guard pendingFirstURL != nil else { return }
        pendingFirstURL = nil
        pendingFirstPoint = nil
        ErrorSoundEngine.shared.playHolster()
        for w in windows { w.contentView?.needsDisplay = true }
    }

    func setIntensity(_ intensity: ErrorIntensity) {
        viewModel?.selectedIntensity = intensity
        for w in windows { w.contentView?.needsDisplay = true }
    }

    func cycleIntensity(delta: Int) {
        let all = ErrorIntensity.allCases
        guard let idx = all.firstIndex(of: currentIntensity) else { return }
        setIntensity(all[(idx + (delta > 0 ? 1 : -1) + all.count) % all.count])
    }

    func takeUp() {
        guard !aiming else { return }
        guard AXIsProcessTrusted() else {
            Self.log.error("pistola: sem autorização de Acessibilidade")
            if !askedSystem {
                askedSystem = true
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                return
            }
            guard !alertOpen else { return }
            alertOpen = true
            defer { alertOpen = false }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "O Error Ray precisa de Acessibilidade"
            alert.informativeText = "Para detetar a fotografia por baixo da mira no Desktop e nos 4 modos do Finder, ativa o Error Ray em Definições do Sistema › Privacidade e Segurança › Acessibilidade e prime ⌥⌘E novamente."
            alert.addButton(withTitle: "Abrir Definições do Sistema")
            alert.addButton(withTitle: "Cancelar")
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        generation += 1
        windows = NSScreen.screens.map { screen in
            let w = ErrorAimWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.level = .screenSaver
            w.isOpaque = false
            w.backgroundColor = NSColor.black.withAlphaComponent(0.01)
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.acceptsMouseMovedEvents = true
            w.isReleasedWhenClosed = false
            w.contentView = ErrorAimView(frame: NSRect(origin: .zero, size: screen.frame.size))
            w.orderFrontRegardless()
            return w
        }
        windows.first(where: { $0.frame.contains(NSEvent.mouseLocation) })?.makeKey()

        let keyHandler: (NSEvent) -> Void = { e in
            Task { @MainActor in
                switch Int(e.keyCode) {
                case kVK_Escape:
                    DesktopErrorGun.shared.putDown()
                case kVK_Tab, kVK_ANSI_M:
                    DesktopErrorGun.shared.toggleKind()
                case kVK_Delete, kVK_ForwardDelete:
                    DesktopErrorGun.shared.clearPendingFirst()
                case kVK_ANSI_1, kVK_ANSI_Keypad1:
                    DesktopErrorGun.shared.setIntensity(.subtle)
                case kVK_ANSI_2, kVK_ANSI_Keypad2:
                    DesktopErrorGun.shared.setIntensity(.fault)
                case kVK_ANSI_3, kVK_ANSI_Keypad3:
                    DesktopErrorGun.shared.setIntensity(.collapse)
                default:
                    break
                }
            }
        }
        keyMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: keyHandler) as Any,
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in keyHandler(e); return e } as Any
        ]
        aiming = true
        ErrorSoundEngine.shared.playArm()
    }

    func putDown() {
        guard aiming else { return }
        generation += 1
        keyMonitors.forEach { NSEvent.removeMonitor($0) }
        keyMonitors = []
        windows.forEach { $0.orderOut(nil) }
        windows = []
        aiming = false
        firing = false
        pendingFirstURL = nil
        pendingFirstPoint = nil
        ErrorSoundEngine.shared.playHolster()
    }

    private func beamOrigin(for target: NSPoint) -> NSPoint {
        if let mainWin = NSApp.windows.first(where: { !($0 is ErrorAimWindow) && $0.canBecomeMain && $0.isVisible && !$0.ignoresMouseEvents }) {
            let f = mainWin.frame
            if hypot(f.midX - target.x, f.midY - target.y) > 160 {
                return NSPoint(x: f.midX, y: f.midY)
            }
        }
        let screen = NSScreen.screens.first(where: { $0.frame.contains(target) }) ?? NSScreen.main ?? NSScreen.screens[0]
        let sf = screen.frame
        let rightCorner = NSPoint(x: sf.maxX - 36, y: sf.minY + 36)
        if hypot(rightCorner.x - target.x, rightCorner.y - target.y) < 260 {
            return NSPoint(x: sf.minX + 36, y: sf.minY + 36)
        }
        return rightCorner
    }

    func fire(at point: NSPoint) {
        guard aiming, !firing else { return }
        firing = true

        for w in windows { (w.contentView as? ErrorAimView)?.triggerRecoil() }

        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let axPoint = CGPoint(x: point.x, y: top - point.y)
        let gen = generation
        let intensity = currentIntensity
        let origin = beamOrigin(for: point)

        windows.forEach { $0.orderOut(nil) }
        let covering = NSApp.windows.filter { w in
            !(w is ErrorAimWindow) && w.canBecomeMain && !w.ignoresMouseEvents && w.isVisible && w.frame.contains(point)
        }
        covering.forEach { $0.orderOut(nil) }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let (url, why) = Self.picture(at: axPoint)
            covering.forEach { $0.orderFront(nil) }

            if self.aiming && gen == self.generation {
                self.windows.forEach { $0.orderFrontRegardless() }
                self.windows.first(where: { $0.frame.contains(point) })?.makeKey()
            }

            if let url {
                Self.log.notice("acertou: \(url.lastPathComponent, privacy: .public)")

                if self.currentKind == .dualMerge {
                    if let firstURL = self.pendingFirstURL, let firstPoint = self.pendingFirstPoint {
                        // 2.º disparo: COLISÃO A × B!
                        self.pendingFirstURL = nil
                        self.pendingFirstPoint = nil
                        for w in self.windows { w.contentView?.needsDisplay = true }

                        ErrorSoundEngine.shared.playZap(intensity: intensity)
                        ErrorLaserFX.fireDualCollisionBeam(from: origin, via: firstPoint, to: point, intensity: intensity)

                        Task { @MainActor in
                            let summary = await self.viewModel?.zapDualFromDesktop(
                                firstURL: firstURL,
                                secondURL: url,
                                intensity: intensity
                            )
                            ErrorLaserFX.showTelemetryPill(at: point, text: summary?.pillText ?? "Dual Merge · ⌘V")
                            if self.aiming && gen == self.generation {
                                (self.windows.first(where: { $0.frame.contains(point) })?.contentView as? ErrorAimView)?
                                    .tell(summary?.hudText ?? "Colisão: \(firstURL.lastPathComponent) × \(url.lastPathComponent)", isError: false)
                            }
                            self.firing = false
                        }
                    } else {
                        // 1.º disparo: trava Imagem A na mira e aguarda a 2.ª foto!
                        self.pendingFirstURL = url
                        self.pendingFirstPoint = point
                        ErrorSoundEngine.shared.playTargetLock()
                        ErrorLaserFX.fireLockPulse(at: point)
                        for w in self.windows { w.contentView?.needsDisplay = true }
                        ErrorLaserFX.showTelemetryPill(at: point, text: "A travada: \(url.lastPathComponent) · clica na 2.ª foto")
                        self.firing = false
                    }
                } else {
                    ErrorSoundEngine.shared.playZap(intensity: intensity)
                    ErrorLaserFX.fireTileFractureBeam(from: origin, to: point, intensity: intensity)

                    Task { @MainActor in
                        let summary = await self.viewModel?.zapFromDesktop(url: url, intensity: intensity)
                        ErrorLaserFX.showTelemetryPill(at: point, text: summary?.pillText ?? "Erro gerado · ⌘V")
                        if self.aiming && gen == self.generation {
                            (self.windows.first(where: { $0.frame.contains(point) })?.contentView as? ErrorAimView)?
                                .tell(summary?.hudText ?? "Erro aplicado: \(url.lastPathComponent)", isError: false)
                        }
                        self.firing = false
                    }
                }
            } else {
                Self.log.notice("falhou: \(why, privacy: .public)")
                ErrorSoundEngine.shared.playMiss()
                ErrorLaserFX.fireMissPulse(at: point)
                if self.aiming && gen == self.generation {
                    (self.windows.first(where: { $0.frame.contains(point) })?.contentView as? ErrorAimView)?
                        .tell(why, isError: true)
                }
                self.firing = false
            }
        }
    }

    // MARK: - Deteção exata nos 4 modos do Finder + Desktop

    private static let majorContainers: Set<String> = [
        "AXOutline", "AXList", "AXTable", "AXBrowser", "AXGrid",
        "AXScrollArea", "AXSplitGroup", "AXWindow", "AXApplication"
    ]
    private static let textRoles: Set<String> = ["AXTextField", "AXStaticText"]

    static func picture(at point: CGPoint) -> (URL?, String) {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        var found: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &found)
        guard status == .success, let hit = found else {
            return (nil, "Sem alvo detetado (Acessibilidade não respondeu).")
        }
        AXUIElementSetMessagingTimeout(hit, 0.5)

        var pid: pid_t = 0
        AXUIElementGetPid(hit, &pid)
        let app = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "?"
        let notAPicture = "Não é uma imagem no Desktop ou no Finder."
        guard app == "com.apple.finder" else { return (nil, notAPicture) }
        let twoPictures = "Mais do que uma imagem nesse ponto — aponta diretamente para a foto."

        var chain: [AXUIElement] = []
        var next: AXUIElement? = hit
        while let current = next, chain.count < 20 {
            chain.append(current)
            if string(current, kAXRoleAttribute) == "AXWindow" { break }
            next = parentOf(current)
        }
        let roles = chain.map { string($0, kAXRoleAttribute) ?? "" }
        let window = roles.last == "AXWindow" ? chain.last : nil
        let onDesktop = roles.last == "AXApplication"

        if isInSidebar(chain: chain, roles: roles) || roles.contains("AXToolbar") {
            return (nil, notAPicture)
        }

        // 1. URL direto no elemento, no seu item (AXRow / AXCell / AXGroup) ou nos irmãos/filhos desse item único
        for (idx, elem) in chain.enumerated() {
            let role = roles[idx]
            if idx > 0 && majorContainers.contains(role) { break }

            let direct = directPictureURLs(on: elem)
            if direct.count == 1, let url = direct.first { return (url, "") }
            if direct.count > 1 { return (nil, twoPictures) }

            if role == "AXRow" || role == "AXCell" {
                let rowURLs = collectPictureURLs(insideItem: elem, maxDepth: 3)
                if rowURLs.count == 1, let url = rowURLs.first { return (url, "") }
                if rowURLs.count > 1 { return (nil, twoPictures) }
            } else if role == "AXGroup" {
                if let kids = children(of: elem, upTo: 8),
                   kids.filter({ string($0, kAXRoleAttribute) == "AXImage" }).count <= 1 {
                    let groupURLs = collectPictureURLs(insideItem: elem, maxDepth: 2)
                    if groupURLs.count == 1, let url = groupURLs.first { return (url, "") }
                    if groupURLs.count > 1 { return (nil, twoPictures) }
                }
            }
        }

        // 2. Galeria / pré-visualização de Colunas
        if let window, let previewURL = selectedPreviewPicture(in: window, hitRole: roles.first ?? "") {
            return (previewURL, "")
        }

        // 3. Fallback por nome + pasta (Desktop / vistas sem AXURL)
        let folder: URL? = if let window, let u = urlAttribute(window, kAXDocumentAttribute), u.isFileURL {
            u.resolvingSymlinksInPath()
        } else if onDesktop {
            FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath()
        } else {
            nil
        }

        if let folder {
            var names: [String] = []
            for (idx, elem) in chain.prefix(5).enumerated() {
                if idx > 0 && majorContainers.contains(roles[idx]) { break }
                appendNames(from: elem, into: &names)
                if roles[idx] == "AXRow" || roles[idx] == "AXCell" || roles[idx] == "AXGroup",
                   let kids = children(of: elem, upTo: 10),
                   kids.filter({ string($0, kAXRoleAttribute) == "AXImage" }).count <= 1 {
                    for kid in kids where textRoles.contains(string(kid, kAXRoleAttribute) ?? "") {
                        appendNames(from: kid, into: &names)
                    }
                }
            }
            var listings: [URL: [String]] = [:]
            var matched: [URL] = []
            for name in names {
                for url in files(named: name, in: folder, cache: &listings) where isPicture(url) && !matched.contains(url) {
                    matched.append(url)
                }
            }
            if matched.count == 1, let url = matched.first { return (url, "") }
            if matched.count > 1 { return (nil, twoPictures) }
        }

        return (nil, notAPicture)
    }

    private static func isInSidebar(chain: [AXUIElement], roles: [String]) -> Bool {
        for e in chain {
            for attr in [kAXIdentifierAttribute as String, kAXDescriptionAttribute as String] {
                let s = string(e, attr) ?? ""
                if s.localizedCaseInsensitiveContains("sidebar") || s.localizedCaseInsensitiveContains("barra lateral") {
                    return true
                }
            }
        }
        if let split = roles.lastIndex(of: "AXSplitGroup"), split > 0,
           let panes = children(of: chain[split], upTo: 12)?.filter({ string($0, kAXRoleAttribute) != "AXSplitter" }),
           panes.count >= 2, CFEqual(panes[0], chain[split - 1]) {
            return true
        }
        return false
    }

    private static func directPictureURLs(on elem: AXUIElement) -> Set<URL> {
        var urls = Set<URL>()
        for attr in [kAXURLAttribute as String, kAXDocumentAttribute as String] {
            if let url = urlAttribute(elem, attr), url.isFileURL, isPicture(url) {
                urls.insert(url.resolvingSymlinksInPath())
            }
        }
        return urls
    }

    private static func collectPictureURLs(insideItem elem: AXUIElement, maxDepth: Int) -> Set<URL> {
        var result = directPictureURLs(on: elem)
        guard maxDepth > 0, let kids = children(of: elem, upTo: 18) else { return result }
        for kid in kids {
            if majorContainers.contains(string(kid, kAXRoleAttribute) ?? "") { continue }
            result.formUnion(collectPictureURLs(insideItem: kid, maxDepth: maxDepth - 1))
            if result.count > 1 { return result }
        }
        return result
    }

    private static func selectedPreviewPicture(in window: AXUIElement, hitRole: String) -> URL? {
        guard hitRole == "AXImage" || hitRole == "AXGroup" || hitRole == "AXScrollArea" || hitRole == "AXStaticText" else {
            return nil
        }
        var queue: [AXUIElement] = [window]
        var visited = 0
        var selectedURLs = Set<URL>()
        while !queue.isEmpty && visited < 90 {
            let cur = queue.removeFirst()
            visited += 1
            let role = string(cur, kAXRoleAttribute) ?? ""
            let ident = (string(cur, kAXIdentifierAttribute) ?? "") + " " + (string(cur, kAXDescriptionAttribute) ?? "")
            if ident.localizedCaseInsensitiveContains("sidebar") || ident.localizedCaseInsensitiveContains("barra lateral") { continue }
            for selAttr in [kAXSelectedRowsAttribute as String, kAXSelectedChildrenAttribute as String] {
                if let selItems = elementArray(cur, selAttr), !selItems.isEmpty, selItems.count <= 4 {
                    for item in selItems { selectedURLs.formUnion(collectPictureURLs(insideItem: item, maxDepth: 3)) }
                }
            }
            if let kids = children(of: cur, upTo: 24) {
                for kid in kids {
                    let kr = string(kid, kAXRoleAttribute) ?? ""
                    if kr != "AXToolbar" && kr != "AXMenuBar" && kr != "AXRow" { queue.append(kid) }
                }
            }
            if (role == "AXBrowser" || role == "AXOutline" || role == "AXList"), selectedURLs.count == 1 {
                return selectedURLs.first
            }
        }
        return selectedURLs.count == 1 ? selectedURLs.first : nil
    }

    private static func appendNames(from elem: AXUIElement, into names: inout [String]) {
        for attr in [kAXTitleAttribute as String, kAXValueAttribute as String, kAXDescriptionAttribute as String, "AXFilename"] {
            if let s = string(elem, attr), !s.isEmpty, !names.contains(s) { names.append(s) }
        }
    }

    private static func files(named name: String, in folder: URL, cache: inout [URL: [String]]) -> [URL] {
        guard !name.isEmpty, !name.contains("/") else { return [] }
        let exact = folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: exact.path) { return [exact] }
        let all = cache[folder] ?? ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        cache[folder] = all
        return all.filter { ($0 as NSString).deletingPathExtension == name }
            .map { folder.appendingPathComponent($0) }
            .filter { FileManager.default.displayName(atPath: $0.path) == name }
    }

    private static func isPicture(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }

    private static func children(of element: AXUIElement, upTo limit: Int) -> [AXUIElement]? {
        var count: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count) == .success,
              count > 0, count <= limit else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return nil }
        return value as? [AXUIElement]
    }

    private static func elementArray(_ element: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? [AXUIElement]
    }

    private static func parentOf(_ element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func urlAttribute(_ element: AXUIElement, _ attribute: String) -> URL? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value else { return nil }
        if CFGetTypeID(value) == CFURLGetTypeID() { return (value as! CFURL) as URL }
        if let s = value as? String { return s.hasPrefix("file:") ? URL(string: s) : (s.hasPrefix("/") ? URL(fileURLWithPath: s) : nil) }
        return nil
    }
}

final class ErrorAimWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

final class ErrorAimView: NSView {
    private var aim: NSPoint?
    private var message: String?
    private var isErrorMessage = false
    private var recoilAmount: CGFloat = 0
    private var clearMessage: DispatchWorkItem?
    private var pillRects: [(ErrorIntensity, NSRect)] = []
    private var modeRects: [(ErrorKind, NSRect)] = []

    static let dotCursor: NSCursor = {
        let size = NSSize(width: 12, height: 12)
        let img = NSImage(size: size, flipped: false) { rect in
            NSColor(calibratedRed: 0.90, green: 0.28, blue: 0.14, alpha: 0.96).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 3.5, dy: 3.5)).fill()
            return true
        }
        return NSCursor(image: img, hotSpot: NSPoint(x: 6, y: 6))
    }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .mouseMoved, .cursorUpdate, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: Self.dotCursor) }
    override func cursorUpdate(with event: NSEvent) { Self.dotCursor.set() }

    override func viewDidMoveToWindow() {
        guard let window else { return }
        window.makeFirstResponder(self)
        aim = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        aim = convert(event.locationInWindow, from: nil)
        Self.dotCursor.set()
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > 2 else { return }
        DesktopErrorGun.shared.cycleIntensity(delta: event.scrollingDeltaY > 0 ? 1 : -1)
    }

    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        for (kind, rect) in modeRects where rect.contains(loc) {
            DesktopErrorGun.shared.setKind(kind)
            return
        }
        for (intensity, rect) in pillRects where rect.contains(loc) {
            DesktopErrorGun.shared.setIntensity(intensity)
            return
        }
        DesktopErrorGun.shared.fire(at: NSEvent.mouseLocation)
    }

    override func rightMouseDown(with event: NSEvent) { DesktopErrorGun.shared.putDown() }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Escape: DesktopErrorGun.shared.putDown()
        case kVK_Tab, kVK_ANSI_M: DesktopErrorGun.shared.toggleKind()
        case kVK_Delete, kVK_ForwardDelete: DesktopErrorGun.shared.clearPendingFirst()
        case kVK_ANSI_1, kVK_ANSI_Keypad1: DesktopErrorGun.shared.setIntensity(.subtle)
        case kVK_ANSI_2, kVK_ANSI_Keypad2: DesktopErrorGun.shared.setIntensity(.fault)
        case kVK_ANSI_3, kVK_ANSI_Keypad3: DesktopErrorGun.shared.setIntensity(.collapse)
        default: super.keyDown(with: event)
        }
    }

    func triggerRecoil() {
        recoilAmount = 1.0
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) { [weak self] in
            self?.recoilAmount = 0
            self?.needsDisplay = true
        }
    }

    func tell(_ text: String, isError: Bool) {
        message = text
        isErrorMessage = isError
        needsDisplay = true
        clearMessage?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.message = nil
            self?.isErrorMessage = false
            self?.needsDisplay = true
        }
        clearMessage = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }

    override func draw(_ dirtyRect: NSRect) {
        drawPendingAnchor()
        drawBraunHUD()
        if let p = aim { drawReticle(at: p) }
    }

    private func drawPendingAnchor() {
        guard DesktopErrorGun.shared.currentKind == .dualMerge,
              let screenPt = DesktopErrorGun.shared.pendingFirstPoint,
              let win = window,
              win.frame.contains(screenPt) else { return }
        let p = convert(win.convertPoint(fromScreen: screenPt), from: nil)
        let amber = NSColor(calibratedRed: 0.92, green: 0.65, blue: 0.18, alpha: 0.96)
        let dark = NSColor(calibratedRed: 0.13, green: 0.13, blue: 0.125, alpha: 0.92)

        // Linha guia subtil entre a Foto A travada e a mira atual
        if let cur = aim {
            let link = NSBezierPath()
            link.move(to: p)
            link.line(to: cur)
            amber.withAlphaComponent(0.55).setStroke()
            link.setLineDash([5, 5], count: 2, phase: 0)
            link.lineWidth = 1.4
            link.stroke()
        }

        let ring = NSBezierPath(ovalIn: NSRect(x: p.x - 18, y: p.y - 18, width: 36, height: 36))
        dark.setFill(); ring.fill()
        amber.setStroke(); ring.lineWidth = 2.0; ring.stroke()

        let badge = "A" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .bold),
            .foregroundColor: amber
        ]
        let sz = badge.size(withAttributes: attrs)
        badge.draw(at: NSPoint(x: p.x - sz.width / 2, y: p.y - sz.height / 2), withAttributes: attrs)
    }

    private func drawBraunHUD() {
        let kind = DesktopErrorGun.shared.currentKind
        let intensity = DesktopErrorGun.shared.currentIntensity
        let pendingURL = DesktopErrorGun.shared.pendingFirstURL
        let graphite = NSColor(calibratedRed: 0.135, green: 0.135, blue: 0.130, alpha: 0.94)
        let border = NSColor(calibratedWhite: 1.0, alpha: 0.14)
        let bone = NSColor(calibratedRed: 0.945, green: 0.940, blue: 0.920, alpha: 1.0)
        let muted = NSColor(calibratedWhite: 0.64, alpha: 1.0)
        let vermilion = NSColor(calibratedRed: 0.85, green: 0.275, blue: 0.15, alpha: 1.0)
        let amber = NSColor(calibratedRed: 0.90, green: 0.64, blue: 0.18, alpha: 1.0)
        let mint = NSColor(calibratedRed: 0.22, green: 0.72, blue: 0.42, alpha: 1.0)

        let hudHeight: CGFloat = 40
        let hudY = bounds.maxY - hudHeight - 44

        if let msg = message {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .medium),
                .foregroundColor: bone
            ]
            let size = (msg as NSString).size(withAttributes: attrs)
            let w = size.width + 52
            let rect = NSRect(x: bounds.midX - w / 2, y: hudY, width: w, height: hudHeight)
            graphite.setFill()
            NSBezierPath(roundedRect: rect, xRadius: hudHeight / 2, yRadius: hudHeight / 2).fill()
            border.setStroke()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: hudHeight / 2, yRadius: hudHeight / 2).stroke()
            (isErrorMessage ? vermilion : mint).setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.minX + 16, y: rect.midY - 4, width: 8, height: 8)).fill()
            (msg as NSString).draw(at: NSPoint(x: rect.minX + 32, y: rect.midY - size.height / 2), withAttributes: attrs)
            pillRects = []
            modeRects = []
            return
        }

        let hintText: String = {
            if kind == .dualMerge {
                if let u = pendingURL {
                    let short = String(u.lastPathComponent.prefix(18))
                    return "A: \(short) → clica na 2.ª foto · ⌫ limpa"
                }
                return "Clica na 1.ª foto (A) · Tab modo · Esc pousa"
            }
            return "Clica numa foto · Tab modo · Esc pousa"
        }()

        let hintAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5, weight: pendingURL != nil ? .medium : .regular),
            .foregroundColor: pendingURL != nil ? amber : muted
        ]
        let hintStr = hintText as NSString
        let hintW = hintStr.size(withAttributes: hintAttrs).width
        let modePillW: CGFloat = 74
        let modesTotalW = modePillW * 2 + 6
        let pillW: CGFloat = 82
        let pillsTotalW = pillW * 3 + 12
        let totalW = 16 + 8 + 10 + modesTotalW + 14 + pillsTotalW + 14 + hintW + 18
        let hudRect = NSRect(x: bounds.midX - totalW / 2, y: hudY, width: totalW, height: hudHeight)

        graphite.setFill()
        NSBezierPath(roundedRect: hudRect, xRadius: hudHeight / 2, yRadius: hudHeight / 2).fill()
        border.setStroke()
        NSBezierPath(roundedRect: hudRect.insetBy(dx: 0.5, dy: 0.5), xRadius: hudHeight / 2, yRadius: hudHeight / 2).stroke()

        (pendingURL != nil ? amber : vermilion).setFill()
        NSBezierPath(ovalIn: NSRect(x: hudRect.minX + 15, y: hudRect.midY - 4, width: 8, height: 8)).fill()

        var px = hudRect.minX + 31
        modeRects = []
        for k in ErrorKind.allCases {
            let mRect = NSRect(x: px, y: hudRect.midY - 12, width: modePillW, height: 24)
            modeRects.append((k, mRect))
            let active = (k == kind)
            (active ? bone : NSColor(calibratedWhite: 1.0, alpha: 0.06)).setFill()
            NSBezierPath(roundedRect: mRect, xRadius: 12, yRadius: 12).fill()
            let mLabel = (k == .tileFault ? "01 TILE" : "02 DUAL") as NSString
            let mAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .bold),
                .foregroundColor: active ? NSColor(calibratedWhite: 0.10, alpha: 1.0) : muted
            ]
            let ms = mLabel.size(withAttributes: mAttrs)
            mLabel.draw(at: NSPoint(x: mRect.midX - ms.width / 2, y: mRect.midY - ms.height / 2), withAttributes: mAttrs)
            px += modePillW + 6
        }

        px += 8
        pillRects = []
        for (idx, item) in ErrorIntensity.allCases.enumerated() {
            let pRect = NSRect(x: px, y: hudRect.midY - 12, width: pillW, height: 24)
            pillRects.append((item, pRect))
            let active = (item == intensity)
            (active ? vermilion : NSColor(calibratedWhite: 1.0, alpha: 0.06)).setFill()
            NSBezierPath(roundedRect: pRect, xRadius: 12, yRadius: 12).fill()
            let pLabel = "\(idx + 1) \(item.title.uppercased())" as NSString
            let pAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: active ? .bold : .medium),
                .foregroundColor: active ? NSColor.white : muted
            ]
            let ps = pLabel.size(withAttributes: pAttrs)
            pLabel.draw(at: NSPoint(x: pRect.midX - ps.width / 2, y: pRect.midY - ps.height / 2), withAttributes: pAttrs)
            px += pillW + 6
        }

        let hSize = hintStr.size(withAttributes: hintAttrs)
        hintStr.draw(at: NSPoint(x: px + 8, y: hudRect.midY - hSize.height / 2), withAttributes: hintAttrs)
    }

    private func drawReticle(at p: NSPoint) {
        let intensity = DesktopErrorGun.shared.currentIntensity
        let r: CGFloat = (intensity == .subtle ? 22 : (intensity == .fault ? 28 : 34)) - recoilAmount * 6.0
        let halo = NSColor(calibratedWhite: 0.08, alpha: 0.72)
        let vermilion = NSColor(calibratedRed: 0.90, green: 0.29, blue: 0.15, alpha: 0.96)
        let bone = NSColor(calibratedRed: 0.95, green: 0.94, blue: 0.91, alpha: 0.92)

        // Anel fraturado em 4 arcos (assinatura visual do Error Gun!)
        let ring = NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        halo.setStroke(); ring.lineWidth = 4.0; ring.stroke()
        vermilion.setStroke(); ring.lineWidth = 1.6; ring.stroke()

        // Cantoneiras ligeiramente deslocadas (evocam o Tile Fault)
        let box = NSBezierPath(rect: NSRect(x: p.x - r * 0.55, y: p.y - r * 0.55, width: r * 1.1, height: r * 1.1))
        bone.setStroke()
        box.setLineDash([7, 5], count: 2, phase: 0)
        box.lineWidth = 1.2
        box.stroke()

        let tagText: String
        if DesktopErrorGun.shared.currentKind == .dualMerge {
            tagText = DesktopErrorGun.shared.pendingFirstURL == nil
                ? "DUAL A · \(intensity.title.uppercased())"
                : "DUAL B · COLIDIR"
        } else {
            tagText = intensity.title.uppercased()
        }
        let tag = tagText as NSString
        let tagAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .bold),
            .foregroundColor: bone,
            .kern: 0.8
        ]
        let ts = tag.size(withAttributes: tagAttrs)
        let tagRect = NSRect(x: p.x - (ts.width + 10) / 2, y: p.y - r - 24, width: ts.width + 10, height: 15)
        NSColor(calibratedRed: 0.13, green: 0.13, blue: 0.125, alpha: 0.86).setFill()
        NSBezierPath(roundedRect: tagRect, xRadius: 4, yRadius: 4).fill()
        tag.draw(at: NSPoint(x: tagRect.minX + 5, y: tagRect.minY + 2), withAttributes: tagAttrs)
    }
}

// MARK: - Core Animation Laser + Tile Fracture Impact FX (.screenSaver + 2)

@MainActor
private enum ErrorLaserFX {
    private static let fxLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 2)
    private static var activeWindows: [NSWindow] = []

    private static func makeOverlayWindow(frame: NSRect) -> NSWindow {
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = fxLevel
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.hasShadow = false
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        w.contentView = view
        w.orderFrontRegardless()
        activeWindows.append(w)
        return w
    }

    private static func dismiss(_ w: NSWindow, after seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            w.orderOut(nil)
            activeWindows.removeAll { $0 === w }
        }
    }

    /// Feixe laser + fratura de 8 blocos retangulares deslocados no ponto de impacto!
    static func fireTileFractureBeam(from originScreen: NSPoint, to targetScreen: NSPoint, intensity: ErrorIntensity) {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(targetScreen) }) ?? NSScreen.main ?? NSScreen.screens[0]
        let w = makeOverlayWindow(frame: screen.frame)
        guard let root = w.contentView?.layer else { return }

        let p0 = CGPoint(x: originScreen.x - screen.frame.minX, y: originScreen.y - screen.frame.minY)
        let p1 = CGPoint(x: targetScreen.x - screen.frame.minX, y: targetScreen.y - screen.frame.minY)

        let vermilion = NSColor(calibratedRed: 0.96, green: 0.30, blue: 0.14, alpha: 1.0).cgColor
        let amber = NSColor(calibratedRed: 1.0, green: 0.68, blue: 0.18, alpha: 1.0).cgColor
        let hotWhite = NSColor(calibratedRed: 1.0, green: 0.98, blue: 0.92, alpha: 1.0).cgColor
        let bone = NSColor(calibratedRed: 0.94, green: 0.93, blue: 0.89, alpha: 1.0).cgColor

        let beamPath = CGMutablePath()
        beamPath.move(to: p0)
        beamPath.addLine(to: p1)

        let glow = CAShapeLayer()
        glow.path = beamPath
        glow.strokeColor = vermilion
        glow.lineWidth = intensity == .collapse ? 22 : 16
        glow.lineCap = .round
        glow.shadowColor = vermilion
        glow.shadowRadius = 18
        glow.shadowOpacity = 0.95
        glow.shadowOffset = .zero
        glow.opacity = 0
        root.addSublayer(glow)

        let core = CAShapeLayer()
        core.path = beamPath
        core.strokeColor = hotWhite
        core.lineWidth = 4.5
        core.lineCap = .round
        core.opacity = 0
        root.addSublayer(core)

        let strokeAnim = CABasicAnimation(keyPath: "strokeEnd")
        strokeAnim.fromValue = 0.0; strokeAnim.toValue = 1.0; strokeAnim.duration = 0.07

        let beamOp = CAKeyframeAnimation(keyPath: "opacity")
        beamOp.values = [0.0, 1.0, 0.5, 1.0, 0.0]
        beamOp.keyTimes = [0.0, 0.08, 0.24, 0.42, 1.0]
        beamOp.duration = 0.40
        beamOp.isRemovedOnCompletion = false
        beamOp.fillMode = .forwards

        glow.add(strokeAnim, forKey: "s"); glow.add(beamOp, forKey: "o")
        core.add(strokeAnim, forKey: "s"); core.add(beamOp, forKey: "o")

        // 8 blocos retangulares (*tiles*) a deslizar e deslocar-se em redor do ponto atingido!
        let tileOffsets: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (-54,  38, 44, 24, -36),
            ( 46,  42, 52, 22,  42),
            (-62, -10, 32, 48, -28),
            ( 58, -18, 28, 56,  34),
            (-24, -52, 48, 20, -22),
            ( 32, -46, 40, 26,  30),
            (-10,  16, 36, 14, -48),
            ( 14, -14, 42, 12,  52)
        ]
        for (idx, t) in tileOffsets.enumerated() {
            let tile = CALayer()
            tile.bounds = CGRect(x: 0, y: 0, width: t.2, height: t.3)
            tile.position = CGPoint(x: p1.x + t.0 * 0.4, y: p1.y + t.1 * 0.4)
            tile.backgroundColor = (idx % 3 == 0 ? vermilion : (idx % 3 == 1 ? bone : amber))
            tile.borderColor = hotWhite
            tile.borderWidth = 1.0
            tile.opacity = 0
            root.addSublayer(tile)

            let mv = CABasicAnimation(keyPath: "position")
            mv.fromValue = NSValue(point: tile.position)
            mv.toValue = NSValue(point: CGPoint(x: p1.x + t.0 + t.4 * 0.45, y: p1.y + t.1))
            mv.duration = 0.44
            mv.timingFunction = CAMediaTimingFunction(name: .easeOut)
            mv.isRemovedOnCompletion = false
            mv.fillMode = .forwards

            let op = CAKeyframeAnimation(keyPath: "opacity")
            op.values = [0.0, 0.92, 0.78, 0.0]
            op.keyTimes = [0.0, 0.14, 0.65, 1.0]
            op.duration = 0.48
            op.isRemovedOnCompletion = false
            op.fillMode = .forwards

            tile.add(mv, forKey: "mv")
            tile.add(op, forKey: "op")
        }

        // Onda de choque concêntrica (evoca as ondas da margem do McMurtry!)
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: -95, y: -95, width: 190, height: 190), transform: nil)
        ring.position = p1
        ring.fillColor = nil
        ring.strokeColor = vermilion
        ring.lineWidth = 6.5
        ring.opacity = 0
        root.addSublayer(ring)

        let sc = CABasicAnimation(keyPath: "transform.scale")
        sc.fromValue = 0.15; sc.toValue = 1.0; sc.duration = 0.46
        let rop = CAKeyframeAnimation(keyPath: "opacity")
        rop.values = [0.0, 0.95, 0.0]; rop.keyTimes = [0.0, 0.16, 1.0]; rop.duration = 0.46
        rop.isRemovedOnCompletion = false; rop.fillMode = .forwards
        ring.add(sc, forKey: "sc"); ring.add(rop, forKey: "op")

        dismiss(w, after: 0.62)
    }

    /// Pulso âmbar de travagem do 1.º alvo (A) no modo Dual Merge.
    static func fireLockPulse(at targetScreen: NSPoint) {
        let side: CGFloat = 150
        let w = makeOverlayWindow(frame: NSRect(x: targetScreen.x - side / 2, y: targetScreen.y - side / 2, width: side, height: side))
        guard let root = w.contentView?.layer else { return }
        let amber = NSColor(calibratedRed: 0.96, green: 0.68, blue: 0.20, alpha: 1.0).cgColor
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: -52, y: -52, width: 104, height: 104), transform: nil)
        ring.position = CGPoint(x: side / 2, y: side / 2)
        ring.fillColor = nil
        ring.strokeColor = amber
        ring.lineWidth = 4.5
        root.addSublayer(ring)

        let sc = CABasicAnimation(keyPath: "transform.scale")
        sc.fromValue = 1.25; sc.toValue = 0.32; sc.duration = 0.30
        sc.timingFunction = CAMediaTimingFunction(name: .easeOut)
        sc.isRemovedOnCompletion = false; sc.fillMode = .forwards
        let op = CAKeyframeAnimation(keyPath: "opacity")
        op.values = [0.0, 1.0, 0.0]; op.keyTimes = [0.0, 0.22, 1.0]; op.duration = 0.34
        op.isRemovedOnCompletion = false; op.fillMode = .forwards
        ring.add(sc, forKey: "sc"); ring.add(op, forKey: "op")
        dismiss(w, after: 0.40)
    }

    /// Feixe de colisão dupla: liga a Foto A travada à Foto B e dispara a fratura de blocos no impacto!
    static func fireDualCollisionBeam(from originScreen: NSPoint, via firstScreen: NSPoint, to secondScreen: NSPoint, intensity: ErrorIntensity) {
        fireTileFractureBeam(from: originScreen, to: secondScreen, intensity: intensity)

        let screen = NSScreen.screens.first(where: { $0.frame.contains(secondScreen) }) ?? NSScreen.main ?? NSScreen.screens[0]
        guard screen.frame.contains(firstScreen) else { return }
        let w = makeOverlayWindow(frame: screen.frame)
        guard let root = w.contentView?.layer else { return }

        let pA = CGPoint(x: firstScreen.x - screen.frame.minX, y: firstScreen.y - screen.frame.minY)
        let pB = CGPoint(x: secondScreen.x - screen.frame.minX, y: secondScreen.y - screen.frame.minY)
        let amber = NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.22, alpha: 1.0).cgColor

        let arcPath = CGMutablePath()
        arcPath.move(to: pA)
        arcPath.addLine(to: pB)

        let link = CAShapeLayer()
        link.path = arcPath
        link.strokeColor = amber
        link.lineWidth = 10
        link.lineCap = .round
        link.shadowColor = amber
        link.shadowRadius = 14
        link.shadowOpacity = 0.9
        link.shadowOffset = .zero
        link.opacity = 0
        root.addSublayer(link)

        let strokeAnim = CABasicAnimation(keyPath: "strokeEnd")
        strokeAnim.fromValue = 0.0; strokeAnim.toValue = 1.0; strokeAnim.duration = 0.09
        let op = CAKeyframeAnimation(keyPath: "opacity")
        op.values = [0.0, 1.0, 0.4, 0.95, 0.0]
        op.keyTimes = [0.0, 0.10, 0.28, 0.48, 1.0]
        op.duration = 0.46
        op.isRemovedOnCompletion = false
        op.fillMode = .forwards
        link.add(strokeAnim, forKey: "s")
        link.add(op, forKey: "o")
        dismiss(w, after: 0.56)
    }

    static func fireMissPulse(at targetScreen: NSPoint) {
        let side: CGFloat = 140
        let w = makeOverlayWindow(frame: NSRect(x: targetScreen.x - side / 2, y: targetScreen.y - side / 2, width: side, height: side))
        guard let root = w.contentView?.layer else { return }
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: -42, y: -42, width: 84, height: 84), transform: nil)
        ring.position = CGPoint(x: side / 2, y: side / 2)
        ring.fillColor = nil
        ring.strokeColor = NSColor(calibratedWhite: 0.72, alpha: 0.95).cgColor
        ring.lineWidth = 4.5
        ring.lineDashPattern = [6, 5]
        root.addSublayer(ring)
        let sc = CABasicAnimation(keyPath: "transform.scale")
        sc.fromValue = 1.0; sc.toValue = 0.35; sc.duration = 0.32; sc.isRemovedOnCompletion = false; sc.fillMode = .forwards
        let op = CABasicAnimation(keyPath: "opacity")
        op.fromValue = 0.95; op.toValue = 0.0; op.duration = 0.32; op.isRemovedOnCompletion = false; op.fillMode = .forwards
        ring.add(sc, forKey: "sc"); ring.add(op, forKey: "op")
        dismiss(w, after: 0.40)
    }

    static func showTelemetryPill(at targetScreen: NSPoint, text: String) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor(calibratedRed: 0.95, green: 0.945, blue: 0.925, alpha: 1.0)
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let pillW = ceil(textSize.width) + 44
        let pillH: CGFloat = 32
        let winW = pillW + 24
        let winH = pillH + 72

        let w = makeOverlayWindow(frame: NSRect(x: targetScreen.x - winW / 2, y: targetScreen.y + 18, width: winW, height: winH))
        guard let root = w.contentView?.layer else { return }

        let pill = CALayer()
        pill.bounds = CGRect(x: 0, y: 0, width: pillW, height: pillH)
        pill.position = CGPoint(x: winW / 2, y: 26)
        pill.cornerRadius = pillH / 2
        pill.backgroundColor = NSColor(calibratedRed: 0.13, green: 0.13, blue: 0.125, alpha: 0.95).cgColor
        pill.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.18).cgColor
        pill.borderWidth = 1.0
        pill.shadowColor = NSColor.black.cgColor
        pill.shadowOpacity = 0.42
        pill.shadowRadius = 12
        pill.shadowOffset = CGSize(width: 0, height: -4)

        let led = CALayer()
        led.bounds = CGRect(x: 0, y: 0, width: 7, height: 7)
        led.cornerRadius = 3.5
        led.position = CGPoint(x: 16, y: pillH / 2)
        led.backgroundColor = NSColor(calibratedRed: 0.28, green: 0.78, blue: 0.46, alpha: 1.0).cgColor
        pill.addSublayer(led)

        let label = CATextLayer()
        label.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        label.string = NSAttributedString(string: text, attributes: attrs)
        label.frame = CGRect(x: 28, y: (pillH - textSize.height) / 2 - 1, width: textSize.width + 6, height: textSize.height + 2)
        pill.addSublayer(label)
        root.addSublayer(pill)

        let rise = CABasicAnimation(keyPath: "position.y")
        rise.fromValue = 18.0; rise.toValue = 48.0; rise.duration = 0.34
        rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
        rise.isRemovedOnCompletion = false; rise.fillMode = .forwards

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.0, 1.0, 1.0, 0.0]; fade.keyTimes = [0.0, 0.10, 0.80, 1.0]; fade.duration = 1.85
        fade.isRemovedOnCompletion = false; fade.fillMode = .forwards

        pill.add(rise, forKey: "rise"); pill.add(fade, forKey: "fade")
        dismiss(w, after: 1.95)
    }
}
