import os

extension Logger {
    /// Copy Debug Info collects the lines of this subsystem. The name is still Crisp's (docs/BUILDING.md).
    static let appSubsystem = "com.crisp.app"

    init(_ category: String) { self.init(subsystem: Self.appSubsystem, category: category) }
}
