//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation


/// Ids that are calculated from texts, so that the same texts always lead to the same id.
package enum DerivedID {
    /// The first half of the SHA-256 hash of the texts, joined with line feeds and encoded in UTF-8, as hexadecimal digits.
    ///
    /// This implements "Ids" in `docs/fhir-scheduler/data-format.md`. It must never change, because stored resources and files use these ids.
    package static func make(from texts: [String]) -> String {
        SHA256.hash(data: Data(texts.joined(separator: "\n").utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
