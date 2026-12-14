import Foundation

/// Which interface MeowDisplay shows. Classic is the default and stays as it was; the new
/// experience is opt-in while it is in preview. Both run on the same controllers and models.
enum DesignExperience: String, CaseIterable, Sendable {
    case classic
    case unified

    static let defaultsKey = "designExperience"

    static var current: DesignExperience {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(DesignExperience.init(rawValue:)) ?? .classic
    }
}
