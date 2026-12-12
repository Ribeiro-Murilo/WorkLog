import Foundation
import SwiftUI

nonisolated enum ActivityMode: String, CaseIterable, Codable, Identifiable {
    case disabled, observer, assistant
    var id: String { rawValue }

    var title: String {
        switch self {
        case .disabled: "Desativado"
        case .observer: "Observador"
        case .assistant: "Assistente"
        }
    }
}

nonisolated enum ActivityCategory: String, CaseIterable, Codable, Identifiable {
    case development, database, ai, communication, management, documentation, design
    case browsing, media, entertainment, social, system, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .development: "Desenvolvimento"
        case .database: "Banco de dados"
        case .ai: "Inteligência artificial"
        case .communication: "Comunicação"
        case .management: "Gestão"
        case .documentation: "Documentação"
        case .design: "Design"
        case .browsing: "Navegação"
        case .media: "Mídia"
        case .entertainment: "Entretenimento"
        case .social: "Redes sociais"
        case .system: "Sistema"
        case .other: "Outros"
        }
    }

    var symbol: String {
        switch self {
        case .development: "chevron.left.forwardslash.chevron.right"
        case .database: "cylinder.split.1x2"
        case .ai: "sparkles"
        case .communication: "bubble.left.and.bubble.right"
        case .management: "checklist"
        case .documentation: "doc.text"
        case .design: "paintpalette"
        case .browsing: "globe"
        case .media: "play.rectangle"
        case .entertainment: "popcorn"
        case .social: "person.2"
        case .system: "gearshape"
        case .other: "square.grid.2x2"
        }
    }
}

nonisolated enum ActivityRating: String, CaseIterable, Codable, Identifiable {
    case productive, neutral, unproductive, unclassified, ignored

    var id: String { rawValue }

    var title: String {
        switch self {
        case .productive: "Produtivo"
        case .neutral: "Neutro"
        case .unproductive: "Improdutivo"
        case .unclassified: "Não classificado"
        case .ignored: "Ignorado"
        }
    }

    var tint: Color {
        switch self {
        case .productive: .green
        case .neutral: .orange
        case .unproductive: .red
        case .unclassified, .ignored: .secondary
        }
    }
}

nonisolated enum ActivityConfidence: Int, Codable, Comparable {
    case none, low, medium, high, veryHigh
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Dados transitórios da janela em foco. Este tipo não é serializável.
nonisolated struct ActivityContext: Sendable {
    var bundleID: String
    var appName: String
    var windowTitle: String?
    var documentPath: String?
    var domain: String?
    var workspace: String?
    var repository: String?
}

/// Única representação de um intervalo que pode sair do monitor para o histórico.
nonisolated struct ActivityRecord: Identifiable, Equatable, Codable {
    var id = UUID()
    var start: Date
    var end: Date
    var bundleID: String
    var appName: String
    var domain: String?
    var category: ActivityCategory = .other
    var rating: ActivityRating = .unclassified
    var projectID: UUID?
    var confidence: ActivityConfidence = .none
    var userName = ""
    var computerName = ""
}
