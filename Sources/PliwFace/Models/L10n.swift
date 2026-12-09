import Foundation

public enum AppLanguage: String, CaseIterable, Identifiable {
    case en
    case th

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .en: return "EN"
        case .th: return "ไทย"
        }
    }

    public var displayName: String {
        switch self {
        case .en: return "English"
        case .th: return "ไทย"
        }
    }
}

@MainActor
public final class L10n: ObservableObject {
    public static let shared = L10n()

    private static let storageKey = "com.local.pliw-face.language"

    @Published public var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: Self.storageKey)
        }
    }

    private init() {
        if let saved = UserDefaults.standard.string(forKey: Self.storageKey),
           let lang = AppLanguage(rawValue: saved) {
            self.language = lang
        } else {
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            self.language = preferred.hasPrefix("th") ? .th : .en
        }
    }

    public func t(_ th: String, _ en: String) -> String {
        language == .th ? th : en
    }

    public static func t(_ th: String, _ en: String) -> String {
        shared.t(th, en)
    }
}
