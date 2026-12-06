import ApplicationServices
import Foundation

/// Sendable wrapper around an `AXUIElement`.
///
/// AXUIElement is an immutable CF reference to a remote element; the AX API
/// is safe to call from any thread, so sharing the reference is fine.
struct AXElementHandle: @unchecked Sendable, Hashable {
    let element: AXUIElement

    static func == (lhs: AXElementHandle, rhs: AXElementHandle) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(CFHash(element))
    }
}

/// Attribute / action names used with the AX API. Literals rather than the
/// `kAX…` C macros so everything stays plain Swift `String`s.
enum AXName {
    static let role = "AXRole"
    static let subrole = "AXSubrole"
    static let roleDescription = "AXRoleDescription"
    static let title = "AXTitle"
    static let description = "AXDescription"
    /// Notification Center banners expose their combined "App, Title,
    /// Body" text here (AXDescription may be missing).
    static let attributedDescription = "AXAttributedDescription"
    static let value = "AXValue"
    static let identifier = "AXIdentifier"
    static let position = "AXPosition"
    static let size = "AXSize"
    static let children = "AXChildren"
    static let windows = "AXWindows"

    static let pressAction = "AXPress"

    static let windowRole = "AXWindow"
    static let menuBarRole = "AXMenuBar"
    static let parent = "AXParent"
    static let focusedWindow = "AXFocusedWindow"
    static let focusedUIElement = "AXFocusedUIElement"
    static let groupRole = "AXGroup"
    static let staticTextRole = "AXStaticText"
    static let headingRole = "AXHeading"
    static let buttonRole = "AXButton"
    static let imageRole = "AXImage"
}

/// Small, allocation-light helpers over the C AX API.
enum AXQuery {
    /// Reads several attributes in one IPC round-trip. Missing / failing
    /// attributes are simply absent from the result.
    static func attributes(_ element: AXUIElement, _ names: [String]) -> [String: CFTypeRef] {
        var values: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(
            element, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values
        )
        guard error == .success, let array = values as? [CFTypeRef], array.count == names.count else { return [:] }

        var result: [String: CFTypeRef] = [:]
        for (name, value) in zip(names, array) {
            // Failed attributes come back as an AXValue of type .axError.
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError {
                continue
            }
            if CFGetTypeID(value) == CFNullGetTypeID() { continue }
            result[name] = value
        }
        return result
    }

    static func value(_ element: AXUIElement, _ name: String) -> (CFTypeRef?, AXError) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return (value, error)
    }

    static func elements(_ element: AXUIElement, _ name: String) -> [AXUIElement] {
        let (value, error) = value(element, name)
        guard error == .success, let value else { return [] }
        return (value as? [AXUIElement]) ?? []
    }

    static func actionNames(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    static func string(_ value: CFTypeRef?) -> String? {
        guard let value else { return nil }
        if CFGetTypeID(value) == CFStringGetTypeID() {
            return value as? String
        }
        if CFGetTypeID(value) == CFAttributedStringGetTypeID() {
            return (value as? NSAttributedString)?.string
        }
        return nil
    }

    static func frame(position: CFTypeRef?, size: CFTypeRef?) -> CGRect? {
        guard let position, let size,
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }
}
