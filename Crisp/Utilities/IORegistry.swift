import Foundation
import IOKit
import IOKit.graphics

/// Reads from the IORegistry. Every entry is released after its visit, also when the visit ends the walk (#427):
/// retain what you keep.
enum IORegistry {
    static func property<T>(_ key: String, of entry: io_registry_entry_t, as _: T.Type = T.self) -> T? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? T
    }

    static func path(of entry: io_registry_entry_t) -> String? {
        IORegistryEntryCopyPath(entry, kIOServicePlane)?.takeRetainedValue() as String?
    }

    static func className(of entry: io_registry_entry_t) -> String? {
        IOObjectCopyClass(entry)?.takeRetainedValue() as String?
    }

    /// Visits the services of a class until `visit` returns a value.
    static func first<T>(ofClass name: String, _ visit: (io_service_t) -> T?) -> T? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator) == KERN_SUCCESS else {
            return nil
        }
        return walk(iterator, visit)
    }

    static func forEach(ofClass name: String, _ visit: (io_service_t) -> Void) {
        let _: Never? = first(ofClass: name) { visit($0); return nil }
    }

    /// Visits every service there is, depth first: thousands, so only for what depends on the order.
    static func forEachService(_ visit: (io_registry_entry_t) -> Void) {
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(
            root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator
        ) == KERN_SUCCESS else { return }
        let _: Never? = walk(iterator) { visit($0); return nil }
    }

    private static func walk<T>(_ iterator: io_iterator_t, _ visit: (io_object_t) -> T?) -> T? {
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            if let found = visit(entry) { return found }
        }
        return nil
    }

    /// Some drivers store an ID as a negative Int with the same bits.
    static func uint32(_ value: Any?) -> UInt32? {
        if let value = value as? UInt32 { return value }
        if let value = value as? Int { return UInt32(bitPattern: Int32(truncatingIfNeeded: value)) }
        return (value as? NSNumber)?.uint32Value
    }

    /// Intel only, where each monitor has an IODisplayConnect: visits those of one model.
    static func displayConnect<T>(vendor: UInt32, product: UInt32, _ visit: (io_service_t) -> T?) -> T? {
        first(ofClass: "IODisplayConnect") { service in
            let info = IODisplayCreateInfoDictionary(service, IOOptionBits(kIODisplayOnlyPreferredName))?
                .takeRetainedValue() as? [String: Any]
            guard uint32(info?["DisplayVendorID"]) == vendor, uint32(info?["DisplayProductID"]) == product else { return nil }
            return visit(service)
        }
    }
}
