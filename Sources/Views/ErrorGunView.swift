import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ErrorGunView: View {
    @Bindable var vm: ErrorGunViewModel
    @State private var isDropTargeted = false
    @State private var peekingOriginal = false

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topDeck
                    .overlay(alignment: .bottom) { hairline }
                chamberView
                    .overlay(alignment: .bottom) { hairline }
                modeAndIntensityDeck
                    .overlay(alignment: .bottom) { hairline }
                triggerDeck
            }
            .background(EGTheme.chassisGradient)

            EGMatteGrainOverlay()

            // Grelha de desenvolvimento DIN A6 · C1–C4 (Dev › Mostrar Grelha · ⌥⌘G)
            EGDebugGridOverlay()
        }
        .frame(width: EGTheme.windowWidth, height: EGTheme.windowHeight)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private var hairline: some View {
        Rectangle().fill(EGTheme.hairline).frame(height: 1)
    }

    // MARK: - Top Instrument Strip (40 pt)

    private var topDeck: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(EGTheme.recess)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(EGTheme.hairlineStrong, lineWidth: 0.75))
                Circle()
                    .fill(
                        vm.isZapping ? EGTheme.rayVermilion :
                        (vm.currentOutputURL != nil ? EGTheme.plasmaMint :
                         (vm.sourceURL != nil ? EGTheme.rayAmber : EGTheme.inkMuted.opacity(0.45)))
                    )
                    .frame(width: 5.5, height: 5.5)
            }

            Text("ERROR RAY")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .tracking(1.0)
                .foregroundColor(EGTheme.ink)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                DesktopErrorGun.shared.toggle()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "scope")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text("PISTOLA")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                }
                .frame(width: 58)
            }
            .buttonStyle(EGKeycapButtonStyle(isActive: DesktopErrorGun.shared.aiming, isCompact: true))
            .help("Disparar diretamente sobre fotos no Desktop e Finder (⌥⌘E)")

            Button {
                vm.isMuted.toggle()
                if !vm.isMuted {
                    ErrorSoundEngine.shared.playPowerClick(intensity: vm.selectedIntensity)
                }
            } label: {
                Image(systemName: vm.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 10))
                    .frame(width: 14)
            }
            .buttonStyle(EGKeycapButtonStyle(isCompact: true))
            .help(vm.isMuted ? "Ligar som do raio" : "Silenciar som do raio")
        }
        .padding(.horizontal, EGTheme.margin)
        .frame(height: 40)
    }

    // MARK: - Live Artwork Chamber

    private var chamberView: some View {
        ZStack {
            EGTheme.chamberGradient

            VStack(spacing: 0) {
                if vm.selectedKind == .dualMerge {
                    dualSlotsBar
                        .overlay(alignment: .bottom) { hairline }
                }

                if vm.currentMutatedPreview == nil && (vm.selectedKind == .tileFault ? vm.sourceURL == nil : !vm.canZap) {
                    emptyChamber
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    artworkStage
                }
            }

            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(EGTheme.rayAmber, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(10)
                    .allowsHitTesting(false)
            }

            if vm.showChamberFlash {
                ChamberGlitchFlash()
                    .id(vm.flashID)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: 260)
    }

    private var dualSlotsBar: some View {
        HStack(spacing: 6) {
            dualSlotPill(
                label: "A",
                name: vm.sourceName,
                preview: vm.originalPreview,
                isFilled: vm.sourceURL != nil
            ) {
                vm.openFilePicker(forSlot: 0)
            }

            Button {
                vm.swapDualSources()
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .buttonStyle(EGKeycapButtonStyle(isCompact: true))
            .disabled(vm.sourceURL == nil && vm.secondSourceURL == nil)
            .help("Trocar A ↔ B")

            dualSlotPill(
                label: "B",
                name: vm.secondSourceName,
                preview: vm.secondOriginalPreview,
                isFilled: vm.secondSourceURL != nil
            ) {
                vm.openFilePicker(forSlot: 1)
            }
        }
        .padding(.horizontal, EGTheme.margin)
        .frame(height: 40)
        .background(EGTheme.chassis.opacity(0.65))
    }

    private func dualSlotPill(
        label: String,
        name: String,
        preview: NSImage?,
        isFilled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(EGTheme.recess)
                        .frame(width: 26, height: 26)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(isFilled ? EGTheme.ink.opacity(0.35) : EGTheme.hairlineStrong, lineWidth: 0.75)
                        )
                    if let preview {
                        Image(nsImage: preview)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 24, height: 24)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    } else {
                        Text(label)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(EGTheme.inkMuted)
                    }
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("IMAGEM \(label)")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(isFilled ? EGTheme.rayVermilion : EGTheme.inkMuted)
                    Text(isFilled ? name : "Escolher…")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(isFilled ? EGTheme.ink : EGTheme.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isFilled ? EGTheme.card : EGTheme.recess.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(EGTheme.hairlineStrong, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private var artworkStage: some View {
        VStack(spacing: 0) {
            ZStack {
                let shownImage = peekingOriginal ? vm.originalPreview : (vm.currentMutatedPreview ?? vm.originalPreview)
                if let img = shownImage {
                    let imgView = Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(EGTheme.hairlineStrong, lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                        .padding(14)

                    if let outURL = vm.currentOutputURL, !peekingOriginal {
                        imgView.draggable(outURL)
                    } else {
                        imgView
                    }
                }

                VStack {
                    HStack {
                        if let seedHex = vm.currentSeedHex {
                            Text(peekingOriginal ? "ORIGINAL A" : "\(vm.selectedKind.code) · \(seedHex)")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundColor(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.black.opacity(0.68)))
                        }
                        Spacer()
                    }
                    Spacer()
                }
                .padding(22)
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if vm.history.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(vm.history) { item in
                            let isCurrent = (item.outputURL == vm.currentOutputURL)
                            Button {
                                vm.selectHistoryItem(item)
                            } label: {
                                ZStack(alignment: .bottom) {
                                    if let p = item.preview {
                                        Image(nsImage: p)
                                            .resizable()
                                            .aspectRatio(contentMode: .fill)
                                            .frame(width: 42, height: 42)
                                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    }
                                    Text(item.seedHex)
                                        .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 3)
                                        .background(Color.black.opacity(0.72))
                                }
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(isCurrent ? EGTheme.rayVermilion : EGTheme.hairlineStrong, lineWidth: isCurrent ? 1.8 : 0.75)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                }
            }

            HStack(spacing: 6) {
                Text(vm.activePairLabel)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(EGTheme.inkSoft)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                Button {
                    peekingOriginal.toggle()
                } label: {
                    Text(peekingOriginal ? "ERRO" : "ORIG")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                }
                .buttonStyle(EGKeycapButtonStyle(isActive: peekingOriginal, isCompact: true))

                Button {
                    vm.copyCurrentToClipboard()
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(EGKeycapButtonStyle(isCompact: true))
                .disabled(vm.currentOutputURL == nil)
                .help("Copiar imagem (⌘C)")

                Button {
                    vm.saveCurrent()
                } label: {
                    Image(systemName: vm.savedURL != nil ? "checkmark.circle.fill" : "square.and.arrow.down")
                        .foregroundColor(vm.savedURL != nil ? EGTheme.plasmaMint : nil)
                }
                .buttonStyle(EGKeycapButtonStyle(isCompact: true))
                .disabled(vm.currentOutputURL == nil)
                .help(vm.savedURL != nil ? "Guardado · clica para mostrar no Finder" : "Guardar ao lado da original (⌘S) · ⌥-clique Guardar como…")

                Button {
                    vm.clearChamber()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(EGKeycapButtonStyle(isCompact: true))
                .help("Limpar câmara")
            }
            .padding(.horizontal, EGTheme.margin)
            .frame(height: 40)
            .background(EGTheme.chassis.opacity(0.65))
            .overlay(alignment: .top) { hairline }
        }
    }

    private var emptyChamber: some View {
        VStack(spacing: 14) {
            ZStack {
                if vm.selectedKind == .dualMerge {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(isDropTargeted ? EGTheme.rayAmber : EGTheme.hairlineStrong, lineWidth: 1)
                        .frame(width: 56, height: 56)
                        .offset(x: -12, y: -9)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(isDropTargeted ? EGTheme.rayVermilion : EGTheme.hairlineStrong, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        .frame(width: 56, height: 56)
                        .offset(x: 12, y: 9)
                    Rectangle()
                        .fill(isDropTargeted ? EGTheme.rayVermilion.opacity(0.28) : EGTheme.hairline)
                        .frame(width: 28, height: 36)
                    Circle()
                        .fill(isDropTargeted ? EGTheme.rayVermilion : EGTheme.inkMuted.opacity(0.55))
                        .frame(width: 6, height: 6)
                } else {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(isDropTargeted ? EGTheme.rayAmber : EGTheme.hairlineStrong, lineWidth: 1)
                        .frame(width: 82, height: 82)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(EGTheme.hairlineStrong, style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                        .frame(width: 50, height: 64)
                        .offset(x: 7, y: -3)
                    Rectangle()
                        .fill(isDropTargeted ? EGTheme.rayVermilion.opacity(0.28) : EGTheme.hairline)
                        .frame(width: 28, height: 14)
                        .offset(x: -28, y: -24)
                    Circle()
                        .fill(isDropTargeted ? EGTheme.rayVermilion : EGTheme.inkMuted.opacity(0.55))
                        .frame(width: 6, height: 6)
                }
            }
            .frame(width: 84, height: 84)
            .scaleEffect(isDropTargeted ? 1.06 : 1.0)
            .animation(.spring(response: 0.25, dampingFraction: 0.65), value: isDropTargeted)

            Text(vm.selectedKind == .dualMerge
                 ? "02 · Dual Merge — 2 imagens"
                 : "01 · Tile Fault — paleta própria")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(EGTheme.inkMuted)
                .frame(height: 14)

            HStack(spacing: 8) {
                Button {
                    DesktopErrorGun.shared.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "scope").font(.system(size: 9.5, weight: .semibold))
                        Text("Pistola (⌥⌘E)")
                    }
                }
                .buttonStyle(EGKeycapButtonStyle(isActive: DesktopErrorGun.shared.aiming, isCompact: true))

                Button("Escolher…") { vm.openFilePicker() }
                    .buttonStyle(EGKeycapButtonStyle(isCompact: true))

                Button("Colar (⌘V)") { vm.pasteFromClipboard() }
                    .buttonStyle(EGKeycapButtonStyle(isCompact: true))
            }
        }
        .padding(.horizontal, EGTheme.margin)
    }

    // MARK: - Control Bay (120 pt = 6×20 · alinhamento ao píxel com Shrink Ray e AutoMatte)
    // Row 1 (y = 314...346, 32 pt): 2 teclas C1–C2 (140 pt) + gutter (20 pt) + C3–C4 (140 pt)
    // Row 2 (y = 362...406, 44 pt): 3 teclas de intensidade (92 pt × 3 + 12 pt × 2 = 300 pt)

    private var modeAndIntensityDeck: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 14)

            HStack(spacing: EGTheme.gutter) {
                ForEach(ErrorKind.allCases) { kind in
                    let isSelected = vm.selectedKind == kind
                    Button {
                        vm.selectedKind = kind
                        if vm.canZap {
                            vm.zapCurrent()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(kind.code)
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .foregroundColor(isSelected ? .white : EGTheme.inkMuted)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(isSelected ? EGTheme.rayVermilion : EGTheme.recess)
                                )
                            Text(kind.title.uppercased())
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .tracking(0.5)
                                .foregroundColor(isSelected ? EGTheme.ink : EGTheme.inkSoft)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .frame(width: EGTheme.twoColWidth, height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? EGTheme.card : EGTheme.recess.opacity(0.7))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(isSelected ? EGTheme.ink : EGTheme.hairlineStrong, lineWidth: isSelected ? 1.15 : 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer().frame(height: 16)

            HStack(spacing: 12) {
                ForEach(ErrorIntensity.allCases) { level in
                    let isSelected = vm.selectedIntensity == level
                    Button {
                        vm.selectedIntensity = level
                        if vm.canZap {
                            vm.zapCurrent()
                        }
                    } label: {
                        VStack(spacing: 2) {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(isSelected ? EGTheme.rayVermilion : EGTheme.hairlineStrong)
                                    .frame(width: 5, height: 5)
                                Text(level.title.uppercased())
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .tracking(0.6)
                                    .foregroundColor(isSelected ? EGTheme.ink : EGTheme.inkSoft)
                            }
                            Text(level.roleLabel)
                                .font(.system(size: 8.5, design: .monospaced))
                                .foregroundColor(EGTheme.inkMuted)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? EGTheme.card : EGTheme.recess.opacity(0.85))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(isSelected ? EGTheme.ink : EGTheme.hairlineStrong, lineWidth: isSelected ? 1.25 : 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer().frame(height: 14)
        }
        .padding(.horizontal, EGTheme.margin)
        .frame(height: 120)
    }

    // MARK: - Bottom Telemetry (C1–C2) + Vermilion ZAP! Trigger (C3–C4) · 60 pt = 3×20

    private var triggerDeck: some View {
        HStack(spacing: EGTheme.gutter) {
            VStack(alignment: .leading, spacing: 2) {
                Text(vm.statusBanner != nil ? "ESTADO" : "MUTAÇÕES")
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .tracking(0.9)
                    .foregroundColor(EGTheme.inkMuted)
                Text(vm.statusBanner ?? (vm.lifetimeErrorsCreated == 0 ? "Pronto" : "\(vm.lifetimeErrorsCreated) criadas"))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(EGTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: EGTheme.twoColWidth, alignment: .leading)

            Button {
                peekingOriginal = false
                vm.zapCurrent()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: vm.isZapping ? "sparkles" : "bolt.fill")
                        .font(.system(size: 11, weight: .bold))
                    Text(vm.isZapping ? "A GERAR…" : (vm.currentOutputURL == nil ? "ZAP!" : "NOVO ERRO"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(EGZapTriggerButtonStyle())
            .frame(width: EGTheme.twoColWidth)
            .disabled(!vm.canZap)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Gerar uma nova mutação aleatória (⌘↩)")
        }
        .padding(.horizontal, EGTheme.margin)
        .frame(height: 60)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []

        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    lock.lock(); urls.append(url); lock.unlock()
                } else if let url = item as? URL {
                    lock.lock(); urls.append(url); lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            vm.loadSourceURLs(urls, autoFire: true)
        }
        return true
    }
}

private struct ChamberGlitchFlash: View {
    @State private var opacity: Double = 0.36
    var body: some View {
        Rectangle()
            .fill(EGTheme.rayVermilion.opacity(0.32))
            .opacity(opacity)
            .onAppear {
                withAnimation(.easeOut(duration: 0.22)) { opacity = 0 }
            }
    }
}
