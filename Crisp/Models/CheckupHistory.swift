import Foundation

/// What the Checkup remembers per monitor (by UUID): the suggestions its owner does not want, and how good each
/// thing was, to notice when it gets worse.
struct CheckupHistory: Codable, Equatable {
    private var dismissed: [String: Set<String>] = [:]
    private var levels: [String: [String: Int]] = [:]

    /// A suggestion comes back when it changes, for instance after picking another size.
    private static func signature(_ finding: CheckupFinding) -> String {
        "\(finding.topic.rawValue): \(finding.technical ?? finding.title)"
    }

    mutating func dismiss(_ finding: CheckupFinding, on uuid: String) {
        dismissed[uuid, default: []].insert(Self.signature(finding))
    }

    mutating func restoreDismissed(on uuid: String) {
        dismissed[uuid] = nil
    }

    func visible(_ findings: [CheckupFinding], on uuid: String) -> [CheckupFinding] {
        guard let hidden = dismissed[uuid] else { return findings }
        return findings.filter { !hidden.contains(Self.signature($0)) }
    }

    /// What was better when last recorded. Not the size of things: only a person changes that.
    func worse(_ findings: [CheckupFinding], on uuid: String) -> Set<CheckupFinding.Topic> {
        let before = levels[uuid] ?? [:]
        return Set(visible(findings, on: uuid).filter { finding in
            finding.topic != .size && before[finding.topic.rawValue].map { finding.level.rank > $0 } == true
        }.map(\.topic))
    }

    mutating func record(_ findings: [CheckupFinding], on uuid: String) {
        levels[uuid] = Dictionary(findings.map { ($0.topic.rawValue, $0.level.rank) }, uniquingKeysWith: max)
    }
}

private extension CheckupFinding.Level {
    var rank: Int {
        switch self {
        case .good: return 0
        case .idea: return 1
        case .problem: return 2
        }
    }
}
