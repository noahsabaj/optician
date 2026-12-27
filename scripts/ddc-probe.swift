// DDC from outside the app, with the app's own bytes and checks. Run it with the Crisp panel closed.
//   scripts/probe.sh ddc                                  reads VCP 0x10 three times per channel and writes nothing.
//                                                         Run this FIRST when a slider goes dead.
//   scripts/probe.sh ddc write <vendor:model> <value ...|burst>
//                                                         brightness writes 3 s apart, or a slider drag (61 writes, 50 ms)
//   scripts/probe.sh ddc stress <vendor:model> <vendor:model>
//                                                         20 rounds: 3 fast reads of the first, a write and a read of the
//                                                         second, to see one channel's garbage reach the other
// uses: Crisp/Utilities/IORegistry.swift Crisp/Models/DDCServiceMatcher.swift
// uses: Crisp/Models/DDCPacket.swift Crisp/Models/DDCInputSource.swift
import AppKit
import IOKit

struct Channel {
    let service: IOAVService
    let provider: String?
    let vendor: UInt32, model: UInt32, serial: UInt32
    let name: String
    var chip: UInt32 { DDCServiceMatcher.chipAddress(providerClass: provider) }
    var label: String { "vendor=\(vendor) model=\(model) serial=\(serial) (\(name))" }
    var id: String { "\(vendor):\(model)" }

    /// Twice, 10 ms before each copy, as DDCService does: some monitors act only on the second.
    func send(_ message: [UInt8]) -> IOReturn {
        var bytes = message, status = kIOReturnSuccess
        for _ in 0..<2 where status == kIOReturnSuccess {
            Thread.sleep(forTimeInterval: 0.01)
            status = IOAVServiceWriteI2C(service, chip, 0x51, &bytes, UInt32(bytes.count))
        }
        return status
    }

    /// The bytes of one reply and what the app makes of them.
    func read() -> (clean: Bool, text: String) {
        var reply = [UInt8](repeating: 0, count: 11)
        var status = send(DDCPacket.get(0x10))
        if status == kIOReturnSuccess {
            Thread.sleep(forTimeInterval: 0.05)
            status = IOAVServiceReadI2C(service, chip, 0x51, &reply, UInt32(reply.count))
        }
        guard status == kIOReturnSuccess else { return (false, "I2C error \(hex(status))") }
        let bytes = reply.map { String(format: "%02X", $0) }.joined(separator: " ")
        let checked = DDCPacket.reply(reply, to: 0x10)
        if case .value = checked { return (true, "\(bytes)  \(checked)") }
        return (false, "\(bytes)  \(checked)")
    }
}

func hex(_ status: IOReturn) -> String { "0x" + String(UInt32(bitPattern: status), radix: 16) }

/// The app's walk (DDCService.buildAVServiceMapByProximity): depth first, the nearest identity before a channel is its own.
func channels() -> [Channel] {
    var found: [Channel] = [], product: [String: Any] = [:]
    IORegistry.forEachService { entry in
        if let attributes: [String: Any] = IORegistry.property("DisplayAttributes", of: entry),
           let own = attributes["ProductAttributes"] as? [String: Any], own["LegacyManufacturerID"] != nil { product = own }
        guard IORegistry.className(of: entry) == "DCPAVServiceProxy" else { return }
        let location: String? = IORegistry.property("Location", of: entry)
        guard location == nil || location == "External",
              let service = IOAVServiceCreateWithService(kCFAllocatorDefault, entry)?.takeRetainedValue() else {
            print("  (skipped: location=\(location ?? "nil"))"); return
        }
        var parent: io_registry_entry_t = 0
        IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
        defer { IOObjectRelease(parent) }
        func number(_ key: String) -> UInt32 { IORegistry.uint32(product[key]) ?? 0 }
        found.append(Channel(
            service: service, provider: IORegistry.property("EPICProviderClass", of: parent),
            vendor: number("LegacyManufacturerID"), model: number("ProductID"), serial: number("SerialNumber"),
            name: product["ProductName"] as? String ?? "?"))
    }
    return found
}

let args = Array(CommandLine.arguments.dropFirst())
let all = channels()
@MainActor func channel(_ id: String?) -> Channel {
    guard let id, let match = all.first(where: { $0.id == id }) else {
        print("no channel \(id ?? "<vendor:model>"); found: \(all.map(\.id))"); exit(1)
    }
    return match
}

switch args.first {
case nil:
    print("=== CG external displays ===")
    for screen in NSScreen.screens {
        guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              CGDisplayIsBuiltin(id) == 0 else { continue }
        print("  id=\(id)  \(screen.localizedName)  vendor=\(CGDisplayVendorNumber(id)) model=\(CGDisplayModelNumber(id)) serial=\(CGDisplaySerialNumber(id))")
    }
    for (index, channel) in all.enumerated() {
        print("\n=== channel #\(index) \(channel.label) provider=\(channel.provider ?? "nil") address=0x\(String(channel.chip, radix: 16)) ===")
        for attempt in 1...3 {
            print("  [\(attempt)] \(channel.read().text)")
            Thread.sleep(forTimeInterval: 0.1)
        }
    }
case "write":
    let target = channel(args.dropFirst().first), burst = args.last == "burst"
    let sweep = [stride(from: 50, through: 20, by: -2), stride(from: 22, through: 80, by: 2), stride(from: 78, through: 50, by: -2)]
        .flatMap { $0.map { UInt16($0) } }
    let values = burst ? sweep : args.dropFirst(2).compactMap { UInt16($0) }
    guard !values.isEmpty else { print("usage: probe.sh ddc write <vendor:model> <value ... | burst>"); exit(1) }
    var acked = 0
    for value in values {
        let status = target.send(DDCPacket.set(0x10, value))
        acked += status == kIOReturnSuccess ? 1 : 0
        if !burst { print("  write \(value): \(status == kIOReturnSuccess ? "acked" : "FAILED \(hex(status))")") }
        Thread.sleep(forTimeInterval: burst ? 0.05 : 3)
    }
    print("\(acked)/\(values.count) acked")
case "stress":
    let noisy = channel(args.dropFirst().first), healthy = channel(args.dropFirst(2).first)
    let sweep: [UInt16] = [50, 46, 42, 38, 42, 46, 50, 54, 58, 62, 58, 54, 50, 46, 42, 46, 50, 54, 50, 50]
    var clean = 0
    for (round, value) in sweep.enumerated() {
        let garbage = (0..<3).filter { _ in Thread.sleep(forTimeInterval: 0.05); return !noisy.read().clean }.count
        let wrote = healthy.send(DDCPacket.set(0x10, value)) == kIOReturnSuccess
        Thread.sleep(forTimeInterval: 0.05)
        let after = healthy.read()
        clean += after.clean ? 1 : 0
        print("  [\(round + 1)] garbage=\(garbage)/3 write=\(wrote ? "acked" : "FAIL") read=\(after.clean ? "clean" : "BAD: \(after.text)")")
        Thread.sleep(forTimeInterval: 0.1)
    }
    print("second monitor clean \(clean)/\(sweep.count)")
default:
    print("usage: probe.sh ddc [write <vendor:model> <value ... | burst> | stress <vendor:model> <vendor:model>]"); exit(1)
}
