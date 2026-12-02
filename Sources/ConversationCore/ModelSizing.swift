import Foundation

/// Memory arithmetic for on-device GGUF models, shared by the first-launch default and the load guard.
public enum ModelSizing {
    /// KV cache (4k context), compute buffers and runtime headroom on top of the weights.
    public static let runtimeOverheadBytes: UInt64 = 900_000_000
    /// Extra margin required before a larger model becomes the first-launch default.
    public static let defaultMarginBytes: UInt64 = 300_000_000

    public static func neededBytes(modelBytes: UInt64) -> UInt64 { modelBytes + runtimeOverheadBytes }

    /// The first-launch default: the large model when available memory covers it with margin,
    /// otherwise the fallback. Returns whether the large model was chosen and a plain-language reason.
    public static func defaultChoice(availableBytes: UInt64, largeModelBytes: UInt64,
                                     largeName: String, fallbackName: String) -> (large: Bool, reason: String) {
        let required = neededBytes(modelBytes: largeModelBytes) + defaultMarginBytes
        let mb = { (bytes: UInt64) in "\(bytes / 1_000_000) MB" }
        if availableBytes >= required {
            return (true, "\(largeName) selected: \(mb(availableBytes)) available, \(mb(required)) needed.")
        }
        return (false, "\(fallbackName) selected because only \(mb(availableBytes)) is available and \(largeName) needs about \(mb(required)). \(fallbackName) is a low-memory fallback with lower accuracy; you can change the model in Settings.")
    }
}
