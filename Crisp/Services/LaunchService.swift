import Foundation
import ServiceManagement

@MainActor
final class LaunchService: @unchecked Sendable {
    static let shared = LaunchService()
    private init() {}

    var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    func enable() { try? SMAppService.mainApp.register() }

    func disable() { try? SMAppService.mainApp.unregister() }
}
