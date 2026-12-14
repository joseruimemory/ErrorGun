import Foundation

/// Arquitetura extensível de modos de erro fotográfico do Error Gun.
/// Cada novo erro que quisermos acrescentar entra aqui mantendo a mesma pistola, HUD e fluxo de Desktop.
enum ErrorKind: String, CaseIterable, Identifiable, Sendable {
    case tileFault
    case dualMerge

    var id: String { rawValue }

    var code: String {
        switch self {
        case .tileFault: "01"
        case .dualMerge: "02"
        }
    }

    var title: String {
        switch self {
        case .tileFault: "Tile Fault"
        case .dualMerge: "Dual Merge"
        }
    }

    var subtitle: String {
        switch self {
        case .tileFault: "Falha de Blocos · 1 Imagem"
        case .dualMerge: "Colisão de Buffers · 2 Imagens"
        }
    }

    var requiresTwoImages: Bool {
        self == .dualMerge
    }
}

/// 3 intensidades sci-fi de corrupção fotográfica (selecionáveis na janela e com `1`/`2`/`3` na pistola).
enum ErrorIntensity: String, CaseIterable, Identifiable, Sendable {
    case subtle
    case fault
    case collapse

    var id: String { rawValue }

    var title: String {
        switch self {
        case .subtle:   "Leve"
        case .fault:    "Falha"
        case .collapse: "Colapso"
        }
    }

    var roleLabel: String {
        switch self {
        case .subtle:   "Subtil"
        case .fault:    "McMurtry"
        case .collapse: "Radical"
        }
    }

    var sonicPitchMultiplier: Double {
        switch self {
        case .subtle:   1.16
        case .fault:    1.00
        case .collapse: 0.84
        }
    }
}

/// Gerador pseudo-aleatório determinístico (SplitMix64) para que cada seed reproduza exatamente a mesma obra.
struct SeededRNG: Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextDouble() -> Double {
        Double(nextUInt64() >> 11) / Double(1 << 53)
    }

    mutating func range(_ lo: Double, _ hi: Double) -> Double {
        lo + (hi - lo) * nextDouble()
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(nextUInt64() % span)
    }

    mutating func chance(_ probability: Double) -> Bool {
        nextDouble() < probability
    }
}
