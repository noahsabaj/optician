import Foundation
import CoreGraphics
@preconcurrency import ColorSync

struct ICCProfile: Identifiable, Equatable {
    let name: String
    let path: URL
    var id: URL { path }
    /// Safe to assign as a display's ColorSync profile: only RGB monitor ("mntr") or working-space ("spac")
    /// profiles. Printer, scanner, CMYK and LUT profiles crash WindowServer building the display transform
    /// (Safe Mode to recover), so never offer them. A file that cannot be read is none either.
    let isDisplayProfile: Bool

    init(url: URL) {
        let profile = ColorSyncProfileCreateWithURL(url as CFURL, nil)?.takeRetainedValue()
        name = profile.flatMap(Self.description) ?? url.deletingPathExtension().lastPathComponent
        path = url
        let header = profile.flatMap(Self.headerSignatures)
        isDisplayProfile = header?.colorSpace == "RGB" && ["mntr", "spac"].contains(header?.deviceClass)
    }

    static func == (lhs: ICCProfile, rhs: ICCProfile) -> Bool {
        lhs.path == rhs.path
    }

    static func description(of profile: ColorSyncProfile) -> String? {
        ColorSyncProfileCopyDescriptionString(profile)?.takeRetainedValue() as String?
    }

    /// Reads the ICC header's device-class (bytes 12-15) and data-color-space (16-19) signatures, e.g.
    /// ("mntr", "RGB"); empty when not printable ASCII, nil if the header is short.
    private static func headerSignatures(of profile: ColorSyncProfile) -> (deviceClass: String, colorSpace: String)? {
        guard let data = ColorSyncProfileCopyHeader(profile)?.takeRetainedValue() as Data?, data.count >= 20 else { return nil }
        func sig(_ range: Range<Int>) -> String {
            // 4CC fields come back host-endian, so on a little-endian Mac their bytes are
            // reversed ("rtnm" for "mntr"); reverse to recover the ASCII signature.
            let bytes = Array([UInt8](data[range]).reversed())
            guard bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }),
                  let str = String(bytes: bytes, encoding: .ascii) else { return "" }
            return str.trimmingCharacters(in: .whitespaces)
        }
        return (sig(12..<16), sig(16..<20))
    }
}

final class ColorProfileService: @unchecked Sendable {
    static let shared = ColorProfileService()
    private init() {}

    // MARK: - Profile Enumeration

    /// Display-assignable ICC profiles for `displayUUID`, matching macOS's own Displays list: standard RGB
    /// profiles plus only this display's factory profile.
    private func enumerateProfiles(for displayUUID: String) async -> [ICCProfile] {
        await Task.detached(priority: .userInitiated) {
            var profiles: [ICCProfile] = []
            let searchURLs: [URL] = [
                URL(fileURLWithPath: "/Library/ColorSync/Profiles"),
                URL(fileURLWithPath: "/System/Library/ColorSync/Profiles"),
                URL(fileURLWithPath: NSHomeDirectory())
                    .appendingPathComponent("Library/ColorSync/Profiles")
            ]

            var seenPaths = Set<URL>()
            let fm = FileManager.default

            for dir in searchURLs {
                guard let enumerator = fm.enumerator(
                    at: dir,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }

                while let url = enumerator.nextObject() as? URL {
                    guard !seenPaths.contains(url) else { continue }
                    let ext = url.pathExtension.lowercased()
                    guard ext == "icc" || ext == "icm" else { continue }
                    seenPaths.insert(url)
                    profiles.append(ICCProfile(url: url))
                }
            }

            return profiles
                .filter { $0.isDisplayProfile }
                .filter { profile in
                    // A per-display factory profile (.../ColorSync/Profiles/Displays/) shows
                    // only for the display whose UUID is in its filename.
                    let path = profile.path.path
                    guard path.contains("/ColorSync/Profiles/Displays/") else { return true }
                    return path.range(of: displayUUID, options: .caseInsensitive) != nil
                }
                .sorted {
                    $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
        }.value
    }

    /// What a display can be given and which of it is in use, matched by path: the registry URL and FileManager's can
    /// differ in percent-encoding, and a selection shows unset unless the path matches.
    @MainActor
    func profiles(for display: DisplayInfo) async -> (list: [ICCProfile], selected: URL?) {
        let list = await enumerateProfiles(for: display.displayUUID)
        let current = currentProfileURL(for: display.displayID)
        return (list, list.first { $0.path.path == current?.path }?.path ?? current)
    }

    // MARK: - Current Color Info

    func currentColorSpaceName(for displayID: CGDirectDisplayID) -> String {
        // CGColorSpace.name exists only for named system spaces; a display's
        // space is an unnamed ICC profile, so ask ColorSync for the profile
        // description (the name System Settings shows, e.g. "Color LCD").
        if let profile = ColorSyncProfileCreateWithDisplayID(displayID)?.takeRetainedValue(),
           let desc = ICCProfile.description(of: profile), !desc.isEmpty { return desc }
        let colorSpace = CGDisplayCopyColorSpace(displayID)
        guard let cfName = colorSpace.name else { return "Unknown" }
        return humanReadable(cfName as String)
    }

    private func humanReadable(_ name: String) -> String {
        if name == (CGColorSpace.displayP3 as String) { return "Display P3" }
        if name == (CGColorSpace.sRGB as String) { return "sRGB IEC61966-2.1" }
        if name == (CGColorSpace.adobeRGB1998 as String) { return "Adobe RGB (1998)" }
        if name == (CGColorSpace.genericRGBLinear as String) { return "Generic RGB Linear" }
        if name == (CGColorSpace.extendedSRGB as String) { return "Extended sRGB" }
        if name == (CGColorSpace.linearSRGB as String) { return "Linear sRGB" }
        if name == (CGColorSpace.extendedLinearSRGB as String) { return "Extended Linear sRGB" }
        if name == (CGColorSpace.genericGrayGamma2_2 as String) { return "Generic Gray Gamma 2.2" }
        if name.hasPrefix("kCGColorSpace") {
            return String(name.dropFirst("kCGColorSpace".count))
        }
        return name
    }

    // MARK: - Current Profile URL

    /// How ColorSync names a display. kColorSyncDisplayDeviceClass and kColorSyncDeviceDefaultProfileID are
    /// Unmanaged<CFString>? in the current SDK; takeUnretainedValue() borrows them.
    private func device(of displayID: CGDirectDisplayID) -> (uuid: CFUUID, deviceClass: CFString, profileKey: CFString)? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
              let deviceClass = kColorSyncDisplayDeviceClass?.takeUnretainedValue(),
              let profileKey = kColorSyncDeviceDefaultProfileID?.takeUnretainedValue() else { return nil }
        return (uuid, deviceClass, profileKey)
    }

    func currentProfileURL(for displayID: CGDirectDisplayID) -> URL? {
        guard let device = device(of: displayID),
              let info = ColorSyncDeviceCopyDeviceInfo(device.deviceClass, device.uuid)?.takeRetainedValue() as NSDictionary?
        else { return nil }

        // Active mode key from FactoryProfiles[DeviceDefaultProfileID]: a String on some displays ("HDMI
        // HD"), a Number on others (the built-in registers mode 1), so keep it opaque.
        let factoryProfiles = info["FactoryProfiles"] as? NSDictionary
        guard let activeMode = factoryProfiles?[device.profileKey] else { return nil }

        let custom = (info["CustomProfiles"] as? NSDictionary)?[activeMode]
        let factory = (factoryProfiles?[activeMode] as? NSDictionary)?["DeviceProfileURL"]
        for value in [custom, factory] {
            if let url = value as? NSURL { return url as URL }
            if let str = value as? String { return URL(string: str) }
        }
        return nil
    }

    // MARK: - Profile Switching

    @discardableResult
    func setProfile(_ profile: ICCProfile, for displayID: CGDirectDisplayID) -> Bool {
        guard profile.isDisplayProfile, let device = device(of: displayID) else { return false }
        let profileInfo: NSDictionary = [device.profileKey: profile.path as NSURL]
        return ColorSyncDeviceSetCustomProfiles(device.deviceClass, device.uuid, profileInfo as CFDictionary)
    }
}
