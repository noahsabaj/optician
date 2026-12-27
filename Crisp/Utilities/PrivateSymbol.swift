import Foundation

/// A function from a framework Crisp never links (private API), or with no framework from those it does, looked up
/// at runtime; nil when the framework or the symbol is missing on this macOS.
func privateSymbol<T>(_ framework: String?, _ name: String, as _: T.Type) -> T? {
    guard let handle = dlopen(framework, RTLD_LAZY), let symbol = dlsym(handle, name) else { return nil }
    return unsafeBitCast(symbol, to: T.self)
}

/// A class from such a framework.
func privateClass(_ framework: String, _ name: String) -> NSObject.Type? {
    guard dlopen(framework, RTLD_LAZY) != nil else { return nil }
    return NSClassFromString(name) as? NSObject.Type
}

/// BOOL methods of such a class, called by name.
extension NSObject {
    /// False when the object has no such method.
    func privateBool(_ getter: String) -> Bool {
        let selector = NSSelectorFromString(getter)
        guard responds(to: selector) else { return false }
        return unsafeBitCast(method(for: selector), to: (@convention(c) (NSObject, Selector) -> Bool).self)(self, selector)
    }

    /// False when the object has no such method.
    @discardableResult
    func setPrivateBool(_ setter: String, _ value: Bool) -> Bool {
        let selector = NSSelectorFromString(setter)
        guard responds(to: selector) else { return false }
        unsafeBitCast(method(for: selector), to: (@convention(c) (NSObject, Selector, Bool) -> Void).self)(self, selector, value)
        return true
    }
}

enum PrivateFramework {
    static let coreBrightness = "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
    static let monitorPanel = "/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel"
    static let displayServices = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    static let coreDisplay = "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay"
    static let skyLight = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
}
