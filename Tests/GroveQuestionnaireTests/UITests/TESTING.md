<!--

This source file is part of the Grove open-source project.

SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)

SPDX-License-Identifier: MIT

-->

# Questionnaire first-stroke test

Install Fastlane and the iOS 27.2 simulator runtime in Xcode.
From the repository root, run the lane with explicit dependency resolution on a clean checkout.

```sh
fastlane ios questionnaire_first_stroke resolve_packages:true
```

For repeat runs, use `fastlane ios questionnaire_first_stroke` to keep the dependency versions from the TestApp's local `Package.resolved`.
The lane runs the existing TestApp scheme on a temporary iPhone 18 Pro simulator and saves the XCTest result and Fastlane report under `.build/questionnaire-ui/`.
The regression compiles only for simulator destinations.
