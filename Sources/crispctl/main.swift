import Darwin
import Foundation
private typealias Failure = CrispControlSocket.Failure
/// --json prints the server's reply as it came, for scripts and agents; otherwise text for
/// people (#227). It may stand anywhere among the arguments.
private let jsonOutput = CommandLine.arguments.contains("--json")
private func connectToCrisp(receiveTimeoutSeconds: Int) throws(Failure) -> Int32 {
    try CrispControlSocket.checkPath()
    var info = stat()
    guard lstat(CrispControlSocket.path, &info) == 0, CrispControlSocket.isOurs(info) else {
        throw Failure("Crisp control socket is unavailable or untrusted")
    }
    let client = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard client >= 0 else { throw CrispControlSocket.failed("creation") }
    do throws(Failure) {
        guard CrispControlSocket.configure(client, receiveTimeout: receiveTimeoutSeconds) else {
            throw CrispControlSocket.failed("configuration")
        }
        guard CrispControlSocket.withAddress({ Darwin.connect(client, $0, $1) }) == 0 else {
            throw CrispControlSocket.failed("connect")
        }
        guard CrispControlSocket.peerIsCurrentUser(client) else { throw Failure("control socket peer is untrusted") }
        return client
    } catch {
        Darwin.close(client)
        throw error
    }
}
private func receive(from client: Int32) throws(Failure) -> Data {
    try CrispControlSocket.read(from: client, maximumBytes: 64 * 1_024) { error in
        // The receive timeout: strerror would say "Resource temporarily unavailable".
        if error == EAGAIN { return "Crisp did not answer in time" }
        return error.map { CrispControlSocket.failed("read", $0).message }
    }
}
private func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(jsonOutput ? CrispControlModel.encode(.failure(branded(message))) : Data("error: \(branded(message))\n".utf8))
    Darwin.exit(code)
}
/// The version of the Crisp this tool ships in: crispctl lives at Crisp.app/Contents/MacOS/,
/// so the Info.plist is two levels up from the executable once the /usr/local/bin link is resolved.
private func bundledVersion() -> String {
    guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return "unknown" }
    let plist = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
    guard let info = NSDictionary(contentsOf: plist), let version = info["CFBundleShortVersionString"] as? String else {
        return "unknown (not inside Optician.app)"
    }
    return version
}
/// Writes the skill where the agent reads it and prints the path; overwrites an older copy.
private func installSkill(for agent: String) -> Never {
    let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(CrispControlCLIModel.skillFolders[agent] ?? "")
        .appendingPathComponent("opticianctl/SKILL.md")
    do {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(branded(CrispControlSkill.text).utf8).write(to: file, options: .atomic)
    } catch {
        fail("could not write \(file.path): \(error.localizedDescription)", code: 1)
    }
    print("Installed \(file.path)")
    Darwin.exit(EXIT_SUCCESS)
}
let request: CrispControlRequest
switch CrispControlCLIModel.parse(arguments: CommandLine.arguments.dropFirst().filter { $0 != "--json" }) {
case let .request(value): request = value
case let .help(topic):
    switch topic {
    case .all: print(branded(CrispControlCLIModel.help))
    case let .group(group): print(branded(CrispControlCLIModel.help(for: group)))
    case let .command(entry): print(branded(CrispControlCLIModel.help(for: entry)))
    }
    Darwin.exit(EXIT_SUCCESS)
case .version:
    print("opticianctl \(bundledVersion())")
    Darwin.exit(EXIT_SUCCESS)
case .showSkill:
    print(branded(CrispControlSkill.text), terminator: "")
    Darwin.exit(EXIT_SUCCESS)
case let .installSkill(agent):
    installSkill(for: agent)
case let .failure(message): fail(message, code: 2)
}
do {
    let client = try connectToCrisp(
        receiveTimeoutSeconds: CrispControlCLIModel.receiveTimeoutSeconds(for: request.command)
    )
    defer { Darwin.close(client) }
    try CrispControlSocket.write(CrispControlModel.encode(request, sorted: true), to: client)
    let response: Data
    do {
        response = try receive(from: client)
    } catch {
        switch request.command {
        case .setHDR:
            fail("HDR response timed out or was lost; \(CrispControlModel.hdrUncertainRecovery)", code: 1)
        case .toggleDisplay:
            fail("toggle response timed out or was lost; the display may already have changed state, "
                 + "run 'display list' before retrying", code: 1)
        case .setVirtualDisplay, .createVirtualDisplay, .reconfigureVirtualDisplay, .removeVirtualDisplay:
            fail("virtual display response timed out or was lost; it may already have changed state, "
                 + "run 'virtual list' before retrying", code: 1)
        default:
            throw error
        }
    }
    let decoded = try? JSONDecoder().decode(CrispControlResponse.self, from: response)
    switch CrispControlCLIModel.classify(decoded) {
    case .success:
        if jsonOutput {
            FileHandle.standardOutput.write(response)
        } else if let text = decoded.map({ CrispControlText.render($0, for: request.command) }), !text.isEmpty {
            print(text)
        }
        Darwin.exit(EXIT_SUCCESS)
    case .serverFailure:
        if jsonOutput {
            FileHandle.standardOutput.write(response)
            Darwin.exit(3)
        }
        fail(decoded?.error ?? "", code: 3)
    case .invalid:
        throw Failure("server returned invalid response")
    }
} catch {
    fail(error.localizedDescription, code: 1)
}
