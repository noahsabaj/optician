import Foundation

/// nil from the readers means nothing is saved, where the plain ones answer false or 0.
extension UserDefaults {
    func savedBool(_ key: String) -> Bool? { object(forKey: key) == nil ? nil : bool(forKey: key) }
    func savedDouble(_ key: String) -> Double? { object(forKey: key) == nil ? nil : double(forKey: key) }

    func savedSet(_ key: String) -> Set<String> { Set(stringArray(forKey: key) ?? []) }
    func save(_ set: Set<String>, forKey key: String) { self.set(set.sorted(), forKey: key) }

    func decoded<T: Decodable>(_ key: String, as _: T.Type = T.self) -> T? {
        data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    /// A value that can't be encoded leaves the saved one.
    func encode<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) { set(data, forKey: key) }
    }
}
