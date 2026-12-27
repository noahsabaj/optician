import XCTest

final class CombinedBrightnessMathTests: XCTestCase {
    // Short forms of the calls: `max` is the display's maximum percent, `nits` the display's rated nits and
    // `of` the reference's.
    private typealias Math = CombinedBrightnessMath

    private func target(_ combined: Double, max: Double = 100, nits: Double? = nil, of reference: Double? = nil) -> Double {
        Math.targetBrightness(combined: combined, maxBrightness: max, displayMaxNits: nits, referenceMaxNits: reference)
    }

    private func control(_ brightness: Double, max: Double = 100, nits: Double? = nil, of reference: Double? = nil) -> Double {
        Math.controlValue(brightness: brightness, maxBrightness: max, displayMaxNits: nits, referenceMaxNits: reference)
    }

    private func softwareTarget(_ combined: Double, max: Double = 100, nits: Double? = nil, of reference: Double? = nil) -> Double {
        Math.forcedSoftwareTargetBrightness(
            combined: combined, maxBrightness: max, displayMaxNits: nits, referenceMaxNits: reference)
    }

    private func softwareControl(_ brightness: Double, nits: Double? = nil, of reference: Double? = nil) -> Double {
        Math.forcedSoftwareControlValue(brightness: brightness, displayMaxNits: nits, referenceMaxNits: reference)
    }

    func testCombinedValueMapsToReferenceNits() {
        XCTAssertEqual(Math.targetNits(combined: 50, referenceMaxNits: 400), 200, accuracy: 0.001)
    }

    func testExternalUsesItsOwnAbsoluteLuminanceRange() {
        XCTAssertEqual(target(50, nits: 300, of: 400), 66.667, accuracy: 0.001)
    }

    func testExternalValueConvertsBackToReferenceScale() {
        XCTAssertEqual(control(66.667, nits: 300, of: 400), 50, accuracy: 0.001)
    }

    func testLowExternalRangeAccountsForStackedDDCAndGammaDimming() {
        let brightness = target(2, nits: 400, of: 400)
        XCTAssertEqual(brightness, sqrt(30), accuracy: 0.001)
        XCTAssertEqual(control(brightness, nits: 400, of: 400), 2, accuracy: 0.001)
    }

    func testBuiltinUsesLinearNitsInsteadOfNativeSliderPercent() {
        XCTAssertEqual(Math.builtinLinearTarget(combined: 50, referenceMaxNits: 400, builtinMaxNits: 600, adjustment: 1),
                       1.0 / 3.0, accuracy: 0.001)
    }

    /// Gamma covers the way from the monitor's darkest backlight to black, and nothing above it.
    func testGammaDimsOnlyBelowTheBlendThreshold() {
        XCTAssertEqual(CombinedBrightnessMath.gammaShare(ofDDC: 0), 0)
        XCTAssertEqual(CombinedBrightnessMath.gammaShare(ofDDC: 7.5), 50)
        XCTAssertEqual(CombinedBrightnessMath.gammaShare(ofDDC: 15), 100)
        XCTAssertEqual(CombinedBrightnessMath.gammaShare(ofDDC: 80), 100)
    }

    /// A factor from disk stays in the range of its slider, and reads as an equal match when it is no number.
    func testFineTuningIsClampedToItsRange() {
        XCTAssertEqual(CombinedBrightnessMath.validAdjustment(0.75), 0.75)
        XCTAssertEqual(CombinedBrightnessMath.validAdjustment(0), 0.1)
        XCTAssertEqual(CombinedBrightnessMath.validAdjustment(9), 1.5)
        XCTAssertEqual(CombinedBrightnessMath.validAdjustment(.nan), 1)
    }

    func testBuiltinFineTuningScalesAbsoluteTarget() {
        XCTAssertEqual(Math.builtinLinearTarget(combined: 50, referenceMaxNits: 400, builtinMaxNits: 600, adjustment: 0.75),
                       0.25, accuracy: 0.001)
    }

    func testAbsoluteAutoBrightnessInvertsCombinedMapping() {
        XCTAssertEqual(
            Math.externalBrightnessMatchingBuiltin(
                builtinLinear: 1.0 / 3.0, builtinMaxNits: 600, externalMaxNits: 400, builtinAdjustment: 1),
            50, accuracy: 0.001)
    }

    func testAbsoluteAutoBrightnessUsesGammaCurveOnSoftwareRoute() {
        // 200 of 400 nits: half the luminance is sqrt(0.5) of the gamma factor, not 50%.
        XCTAssertEqual(
            Math.externalBrightnessMatchingBuiltin(
                builtinLinear: 1.0 / 3.0, builtinMaxNits: 600, externalMaxNits: 400, builtinAdjustment: 1, softwareRoute: true),
            sqrt(0.5) * 100, accuracy: 0.001)
    }

    func testMissingMetadataFallsBackToProportionalSDRMapping() {
        XCTAssertEqual(target(50), 50, accuracy: 0.001)
        // Extra Brightness expands maxBrightness past 100%, but Combined 0...100%
        // stays in the normal SDR range instead of scaling into boost.
        XCTAssertEqual(target(50, max: 200), 50, accuracy: 0.001)
        XCTAssertEqual(target(100, max: 200), 100, accuracy: 0.001)
    }

    func testExtraBrightnessPreservesLuminanceMatching() {
        XCTAssertEqual(target(50, max: 200, nits: 300, of: 400), 66.667, accuracy: 0.001)
        XCTAssertEqual(control(66.667, max: 200, nits: 300, of: 400), 50, accuracy: 0.001)
    }

    func testExtraBrightnessControlValueUsesSDRScaleAndClampsBoost() {
        XCTAssertEqual(control(100, max: 200), 100, accuracy: 0.001)
        XCTAssertEqual(control(150, max: 200), 100, accuracy: 0.001)
    }

    func testForcedSoftwareWithoutMetadataStaysInSDRWithExtraBrightness() {
        XCTAssertEqual(softwareTarget(25, max: 200), 50, accuracy: 0.001)
        XCTAssertEqual(softwareTarget(100, max: 200), 100, accuracy: 0.001)
    }

    func testNonFiniteCombinedTargetReturnsZero() {
        XCTAssertEqual(target(.nan, max: 200), 0, accuracy: 0.001)
    }

    func testForcedSoftwareTargetTakesSquareRootOfLuminanceFraction() {
        XCTAssertEqual(softwareTarget(25, nits: 400, of: 400), 50, accuracy: 0.001)
    }

    func testForcedSoftwareTargetScalesByNitsAndKeepsEndpoints() {
        // sqrt((200 / 400) / (300 / 400)) * 100: a dimmer panel runs a higher percent.
        XCTAssertEqual(softwareTarget(50, nits: 300, of: 400), 81.65, accuracy: 0.01)
        // The display tops out at its own max, like the DDC mapping.
        XCTAssertEqual(softwareTarget(100, nits: 300, of: 400), 100, accuracy: 0.001)
        XCTAssertEqual(softwareTarget(0, nits: 300, of: 400), 0, accuracy: 0.001)
    }

    func testForcedSoftwareTargetIsMonotonic() {
        var previous = -1.0
        for step in 0...20 {
            let percent = softwareTarget(Double(step) * 5, nits: 400, of: 400)
            XCTAssertGreaterThanOrEqual(percent, previous)
            previous = percent
        }
    }

    /// Also with a dimmer panel, which saturates at its 300-nit ceiling (75 of the 400-nit scale).
    func testForcedSoftwareControlValueInvertsTargetMapping() {
        for (nits, ceiling) in [(400.0, 100.0), (300, 75)] {
            for combined in [0.0, 3, 15, 30, 50, 77, 100] {
                let percent = softwareTarget(combined, nits: nits, of: 400)
                XCTAssertEqual(softwareControl(percent, nits: nits, of: 400), min(combined, ceiling), accuracy: 0.001,
                               "\(combined) on \(nits) nits")
            }
        }
    }

    func testForcedSoftwareControlValueSquaresTheGammaFactor() {
        XCTAssertEqual(softwareControl(50, nits: 400, of: 400), 25, accuracy: 0.001)
    }

    func testForcedSoftwareMappingKeepsCurveWithoutNitsMetadata() {
        // The square root belongs to the gamma route, not to the metadata:
        // 1:1 scale fallback instead of the DDC-linear mapping.
        XCTAssertEqual(softwareTarget(25), 50, accuracy: 0.001)
        XCTAssertEqual(softwareControl(50), 25, accuracy: 0.001)
    }

    // MARK: - Multi-Display Group Mapping (#366)

    private func state(_ brightness: Double, max: Double = 100, nits: Double?, builtin: Bool = false,
                       gamma: Bool = false) -> Math.DisplayState {
        .init(isBuiltin: builtin, brightness: brightness, maxBrightness: max, nominalMaxNits: nits, usesGammaCurve: gamma)
    }

    private func groupTarget(_ combined: Double, _ state: Math.DisplayState, nits: Double?, matching: Bool = true) -> Math.DisplayTarget {
        Math.groupTarget(combined: combined, for: state, referenceMaxNits: nits, matchByLuminance: matching,
                         builtinAdjustment: 1.0, supportsBuiltinLinear: true)
    }

    func testGroupLuminanceMatchingMatchesBuiltinAndExternalsWithinSDR() {
        let builtin = state(150, max: 200, nits: 500, builtin: true), external = state(50, nits: 300)
        let nits = Math.referenceMaxNits(for: [builtin, external], matchByLuminance: true)
        XCTAssertEqual(nits ?? 0, 300, accuracy: 0.001)
        XCTAssertEqual(Math.groupControlValue(for: [builtin, external], matchByLuminance: true), 50, accuracy: 0.001)

        // Stepping up to 100% caps externals at 100% and keeps the built-in at matched SDR linear nits.
        XCTAssertEqual(groupTarget(100, external, nits: nits), .brightness(100))
        XCTAssertEqual(groupTarget(100, builtin, nits: nits), .builtinLinear(0.6))
    }

    func testGroupWithoutLuminanceMatchingSetsSamePercentageOnEveryDisplay() {
        let states = [state(40, max: 200, nits: 500, builtin: true), state(60, nits: 300), state(80, nits: 400, gamma: true)]
        let nits = Math.referenceMaxNits(for: states, matchByLuminance: false)
        XCTAssertNil(nits)
        // Externals average (60 + 80) / 2 = 70% without applying the gamma square when matching is off.
        XCTAssertEqual(Math.groupControlValue(for: states, matchByLuminance: false), 70, accuracy: 0.001)

        // Every screen (built-in, DDC external, software external) takes the exact same percentage.
        for state in states {
            XCTAssertEqual(groupTarget(75, state, nits: nits, matching: false), .brightness(75), "\(state)")
        }
    }

    func testGroupLuminanceMatchingUsesGammaCurveForSoftwareExternal() {
        let ddc = state(50, nits: 400), software = state(50, nits: 400, gamma: true)
        let nits = Math.referenceMaxNits(for: [ddc, software], matchByLuminance: true)
        XCTAssertEqual(nits ?? 0, 400, accuracy: 0.001)
        // DDC 50% -> 50 combined, software 50% -> 25 combined (0.5^2); average = 37.5.
        XCTAssertEqual(Math.groupControlValue(for: [ddc, software], matchByLuminance: true), 37.5, accuracy: 0.001)
        XCTAssertEqual(groupTarget(25, ddc, nits: nits), .brightness(25))
        XCTAssertEqual(groupTarget(25, software, nits: nits), .brightness(50))
    }

    func testEstimatedBuiltinPercentConvertsLinearTargetToPercentDomain() {
        for (linear, percent) in [(0.0, 0.0), (1.0, 100.0), (-0.5, 0.0), (1.5, 100.0), (.nan, 0.0)] {
            XCTAssertEqual(Math.estimatedBuiltinPercent(forLinear: linear), percent, accuracy: 0.001, "\(linear)")
        }

        // Built-in 500 nits matched to a 301-nit external at Combined 100% -> linear 0.602.
        // Stepping up from the percent estimate lands at 81.25%, not 6.25% (raw linear 0.602).
        XCTAssertEqual(matchedCeiling, sqrt(301.0 / 500.0) * 100.0, accuracy: 0.001)
        XCTAssertEqual(BrightnessKeySteps.next(from: matchedCeiling, up: true), 81.25, accuracy: 0.001)
    }

    private let matchedCeiling = Math.estimatedBuiltinPercent(forLinear: 301.0 / 500.0)

    private func keyMode(_ levels: [Double], max: [Double] = [200, 100, 100], ceilings: [Double], group: Double = 100,
                         up: Bool) -> Math.MultiDisplayKeyMode {
        Math.multiDisplayKeyMode(levels: levels, maxLevels: max, combinedCeilings: ceilings, groupValue: group, up: up, fine: false)
    }

    func testMidFadeHandoffAtCombinedTopStaysInPerDisplayMode() {
        // Externals targeting 100% (in-flight) while built-in has stepped past the
        // luminance-matched ceiling toward Extra Brightness must keep groupValue at 100%
        // so the next key repeat does not bounce back into Combined.
        let states = [state(81.25, max: 200, nits: 500, builtin: true), state(100, nits: 301), state(100, nits: nil)]
        let group = Math.groupControlValue(for: states, matchByLuminance: true)
        XCTAssertEqual(group, 100.0, accuracy: 0.001)
        XCTAssertEqual(keyMode(states.map(\.brightness), ceilings: [matchedCeiling, 100, 100], group: group, up: true), .stepSubset([0]))
    }

    func testMultiDisplayKeyModeStepsOnlyBoostedDisplaysDownFirst() {
        let matched = [matchedCeiling, 100, 100], unmatched = [100.0, 100, 100]
        // Below 100% with no boosted screen stays on Combined.
        XCTAssertEqual(keyMode([80, 50], max: [200, 100], ceilings: [100, 100], group: 50, up: true), .combined)
        // Up at Combined 100%: only the display with remaining headroom rises.
        XCTAssertEqual(keyMode([77.6, 100, 100], ceilings: matched, up: true), .stepSubset([0]))
        // Up when every display is already at its max falls back to stepAll (shows max HUD).
        XCTAssertEqual(keyMode([200, 100, 100], ceilings: matched, up: true), .stepAll)
        // Down from Extra Brightness (200%) with externals at 100%: step built-in alone first.
        XCTAssertEqual(keyMode([200, 100, 100], ceilings: matched, up: false), .stepSubset([0]))
        // Down at 100% SDR (still above the ~77.6% luminance-matched ceiling): built-in steps alone.
        XCTAssertEqual(keyMode([100, 100, 100], ceilings: matched, up: false), .stepSubset([0]))
        // Down at 81.25% (next step 75% crosses below ~77.6% ceiling): rejoins Combined smoothly.
        XCTAssertEqual(keyMode([81.25, 100, 100], ceilings: matched, up: false), .combined)
        // Match by luminance OFF (ceilings = [100, 100, 100]): 106.25% steps built-in alone to 100%,
        // then 100% rejoins Combined so all displays dim together.
        XCTAssertEqual(keyMode([106.25, 100, 100], ceilings: unmatched, up: false), .stepSubset([0]))
        XCTAssertEqual(keyMode([100, 100, 100], ceilings: unmatched, up: false), .combined)
        // Boosted display while group is below 100% preserves stepping all displays independently (#382).
        XCTAssertEqual(keyMode([150, 50], max: [200, 100], ceilings: [100, 100], group: 50, up: true), .stepAll)
        XCTAssertEqual(keyMode([150, 50], max: [200, 100], ceilings: [100, 100], group: 50, up: false), .stepAll)
    }
}
