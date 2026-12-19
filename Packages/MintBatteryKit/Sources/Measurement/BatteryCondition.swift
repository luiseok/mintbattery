import Foundation

/// The battery condition macOS reports, as System Information shows it.
public enum BatteryCondition: String, Sendable {
    case normal
    case serviceRecommended = "service_recommended"

    /// Reads the values of `kIOPSBatteryHealthKey` (Good, Fair, Poor, Check Battery,
    /// Permanent Battery Failure) and the texts System Information shows for them. Anything
    /// else, such as a translated text, is nil: it is never guessed.
    public init?(systemProfilerText text: String) {
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "good", "normal":
            self = .normal
        case "fair", "poor", "check battery", "permanent battery failure", "service recommended":
            self = .serviceRecommended
        default:
            return nil
        }
    }
}
