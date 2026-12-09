//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2022 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import GroveValidation
import SwiftUI
import XCTest


final class GroveValidationTests: XCTestCase {
    @MainActor
    func testValidationDebounce() async throws {
        let engine = ValidationEngine(rules: .nonEmpty)

        await withDiscardingTaskGroup { group in
            group.addTask {
                await engine.run()
            }

            try? await Task.sleep(for: .milliseconds(10))

            engine.submit(input: "Valid")
            XCTAssert(engine.inputValid)
            XCTAssert(engine.validationResults.isEmpty)

            engine.submit(input: "", debounce: true)
            XCTAssert(engine.inputValid)
            XCTAssert(engine.validationResults.isEmpty)

            try? await Task.sleep(for: .seconds(1))
            XCTAssert(!engine.inputValid)
            XCTAssertEqual(engine.validationResults.count, 1)

            engine.submit(input: "Valid", debounce: true)
            XCTAssert(engine.inputValid) // valid state is reported instantly
            XCTAssert(engine.validationResults.isEmpty)

            group.cancelAll()
        }
    }

    /// A captured state checks its own input, also while the engine's debounced validation of that input is still pending.
    @MainActor
    func testCapturedStateChecksCapturedInput() async throws {
        let engine = ValidationEngine(rules: .nonEmpty)
        let focus = FocusState<Bool>().projectedValue
        func capture(_ input: String) -> CapturedValidationState {
            CapturedValidationState(engine: engine, input: input, focus: focus)
        }

        await withDiscardingTaskGroup { group in
            group.addTask {
                await engine.run()
            }

            try? await Task.sleep(for: .milliseconds(10))

            // the engine never ran, so empty input counts as no input
            XCTAssertFalse(capture("").inputValid)

            // the engine hasn't validated the new input yet, but the captured state already knows that it is valid
            engine.submit(input: "Valid", debounce: true)
            XCTAssertFalse(engine.inputValid)
            XCTAssertTrue(capture("Valid").inputValid)
            XCTAssertTrue(ValidationContext(entries: [capture("Valid")]).allInputValid)

            try? await Task.sleep(for: .seconds(1))
            XCTAssertTrue(engine.inputValid)

            // the engine still reports the previous, valid input, but the captured state knows that the new input is invalid
            engine.submit(input: "", debounce: true)
            XCTAssertTrue(engine.inputValid)
            XCTAssertFalse(capture("").inputValid)
            XCTAssertFalse(ValidationContext(entries: [capture("")]).allInputValid)

            group.cancelAll()
        }
    }

    /// Empty input on an engine that never ran follows the `considerNoInputAsValid` configuration.
    @MainActor
    func testCapturedStateNoInput() {
        let engine = ValidationEngine(rules: .nonEmpty, configuration: .considerNoInputAsValid)
        let focus = FocusState<Bool>().projectedValue
        XCTAssertTrue(CapturedValidationState(engine: engine, input: "", focus: focus).inputValid)

        engine.runValidation(input: "")
        XCTAssertFalse(CapturedValidationState(engine: engine, input: "", focus: focus).inputValid)
    }
}
