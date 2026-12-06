import Foundation
import OSLog

/// Central OSLog categories.
///
/// Privacy rule: notification *content* (title, subtitle, body) must never be
/// written to the unified log in release builds. Use `Log.content(_:_:)` for
/// anything that includes notification text; it compiles to nothing outside
/// DEBUG. Metadata such as app names or character counts is fine.
enum Log {
    static let subsystem = ProductIdentity.logNamespace

    static let app = Logger(subsystem: subsystem, category: "app")
    static let permissions = Logger(subsystem: subsystem, category: "permissions")
    static let accessibility = Logger(subsystem: subsystem, category: "accessibility")
    static let parsing = Logger(subsystem: subsystem, category: "parsing")
    static let presentation = Logger(subsystem: subsystem, category: "presentation")
    static let geometry = Logger(subsystem: subsystem, category: "geometry")

    /// Logs a message that may contain notification content. DEBUG builds only.
    static func content(_ logger: Logger, _ message: @autoclosure () -> String) {
        #if DEBUG
        let text = message()
        logger.debug("\(text, privacy: .public)")
        #endif
    }
}
