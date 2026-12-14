enum ReasoningName {
    static let defaultSuffix = " (기본)"
    static let hermesDefault = "Hermes 기본"

    static func display(_ value: String) -> String {
        switch value.lowercased() {
        case "none": return "추론 끔"
        case "xhigh": return "Extra High"
        case "minimal", "low", "medium", "high", "max", "ultra":
            return value.prefix(1).uppercased() + value.dropFirst().lowercased()
        default:
            return value.prefix(1).uppercased() + value.dropFirst()
        }
    }
}
