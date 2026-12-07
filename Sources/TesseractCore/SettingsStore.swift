import Foundation

public final class SettingsStore {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "tesseract.settings") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> TesseractSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(TesseractSettings.self, from: data)
        else { return TesseractSettings() }
        return settings
    }

    public func save(_ s: TesseractSettings) {
        guard let data = try? JSONEncoder().encode(s) else { return }
        defaults.set(data, forKey: key)
    }
}
