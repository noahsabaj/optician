// Runtime-floor probe for issue #22: checks the private API Crisp touches, on whatever macOS it runs
// on. The compile floor is 14.0, but a symbol missing at runtime fails at FIRST CALL, not at launch;
// this resolves each one and prints a PASS/FAIL table instead. The functions come from the source:
//
//   names=$( (git grep -hoE '"(CGS|SLS|DisplayServices|CoreDisplay_)[A-Za-z0-9_]+"' -- Crisp | tr -d '"'
//     sed -nE 's/^extern .* ((CGS|SLS|IOAV)[A-Za-z0-9_]+)\(.*/\1/p' Crisp/Crisp-Bridging-Header.h) | sort -u)
//
// Build (any Mac):  swiftc -O -target arm64-apple-macos14.0 scripts/runtime-floor-probe.swift -o runtime-floor-probe
// Run inside the target-OS VM or machine:  ./runtime-floor-probe $names
// Exit code: number of FAILs (0 = floor holds).
import AppKit

var failures = 0

func check(_ name: String, _ ok: Bool, note: String = "") {
    let mark = ok ? "PASS" : "FAIL"
    if !ok { failures += 1 }
    print("[\(mark)] \(name)\(note.isEmpty ? "" : "  (\(note))")")
}

func framework(_ path: String) {
    check("dlopen \(path)", dlopen("/System/Library/\(path)", RTLD_LAZY) != nil)
}

let version = ProcessInfo.processInfo.operatingSystemVersion
print("macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")
print(String(repeating: "-", count: 60))

// MARK: Functions
for name in ["DisplayServices", "SkyLight", "CoreBrightness", "MonitorPanel"] {
    framework("PrivateFrameworks/\(name).framework/\(name)")
}
framework("Frameworks/CoreDisplay.framework/CoreDisplay")
for symbol in CommandLine.arguments.dropFirst() { check(symbol, dlsym(dlopen(nil, RTLD_LAZY), symbol) != nil) }

// MARK: CoreBrightness (Night Shift / True Tone)
let cbClient = NSClassFromString("CBBlueLightClient") as? NSObject.Type
check("class CBBlueLightClient", cbClient != nil)
if let cls = cbClient {
    let inst = cls.init()
    check("CBBlueLightClient responds setStatusNotificationBlock:",
          inst.responds(to: NSSelectorFromString("setStatusNotificationBlock:")))
    check("CBBlueLightClient responds getBlueLightStatus:",
          inst.responds(to: NSSelectorFromString("getBlueLightStatus:")))
}
check("class CBTrueToneClient", NSClassFromString("CBTrueToneClient") != nil)
// Informational only: absent even on macOS 26 and optional-chained in
// CoreBrightnessService, so a miss is a degraded path, not a floor break.
print("[info] class NSGlobalPreferenceTransition: \(NSClassFromString("NSGlobalPreferenceTransition") != nil ? "present" : "absent")")

// MARK: MonitorPanel (HDR mode toggle, display presets)
let mpMgr = NSClassFromString("MPDisplayMgr") as? NSObject.Type
check("class MPDisplayMgr", mpMgr != nil)
if let mgr = mpMgr?.init() {
    let displays = mgr.value(forKey: "displays") as? [NSObject]
    check("MPDisplayMgr.displays KVC", displays != nil, note: "\(displays?.count ?? 0) displays")
    if let d = displays?.first {
        // responds(to: getter) instead of valueForKey: an undefined key throws
        // NSUnknownKeyException, which Swift cannot catch, and the probe must
        // report, not crash. Keys mirror DisplayPresetService/BrightnessBoostService.
        for key in ["displayID", "hasHDRModes", "preferHDRModes", "hasPresets", "presets", "activePreset"] {
            check("MPDisplay getter \(key)", d.responds(to: NSSelectorFromString(key)))
        }
        check("MPDisplay responds setPreferHDRModes:", d.responds(to: NSSelectorFromString("setPreferHDRModes:")))
        check("MPDisplay responds setActivePreset:", d.responds(to: NSSelectorFromString("setActivePreset:")))
        if let preset = (d.value(forKey: "presets") as? [NSObject])?.first {
            for key in ["isValid", "presetName", "presetIndex"] {
                check("MPDisplayPreset getter \(key)", preset.responds(to: NSSelectorFromString(key)))
            }
        } else {
            print("[info] no presets on first display; preset-key checks skipped")
        }
    } else {
        check("MPDisplay per-display checks", false, note: "no MPDisplays enumerated")
    }
}

// MARK: Classes: virtual displays, color modes, the banner's glass
for cls in ["CGVirtualDisplayDescriptor", "CGVirtualDisplayMode", "CGVirtualDisplaySettings", "CGVirtualDisplay",
            "CADisplay", "CAFilter", "CABackdropLayer", "CASDFLayer", "CASDFElementLayer", "CASDFOutputEffect"] {
    check("class \(cls)", NSClassFromString(cls) != nil)
}

// MARK: Public but load-bearing: gamma table round trip on the main display
let mainID = CGMainDisplayID()
var r = [CGGammaValue](repeating: 0, count: 256)
var g = r; var b = r; var count: UInt32 = 0
let readErr = CGGetDisplayTransferByTable(mainID, 256, &r, &g, &b, &count)
check("CGGetDisplayTransferByTable", readErr == .success)
let writeErr = CGSetDisplayTransferByTable(mainID, count, &r, &g, &b)
check("CGSetDisplayTransferByTable (identity rewrite)", writeErr == .success)

print(String(repeating: "-", count: 60))
print(failures == 0 ? "FLOOR HOLDS: all checks passed" : "\(failures) FAILURES")
exit(Int32(failures))
