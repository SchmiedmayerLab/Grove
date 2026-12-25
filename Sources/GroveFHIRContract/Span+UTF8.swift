//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


extension Span<UInt8> {
    /// Whether the bytes in `range` are valid UTF-8, decided in place.
    func isValidUTF8(in range: Range<Int>) -> Bool {
        extracting(range).withUnsafeBufferPointer { buffer in
            var decoder = UTF8()
            var iterator = buffer.makeIterator()
            while true {
                switch decoder.decode(&iterator) {
                case .scalarValue: continue
                case .emptyInput: return true
                case .error: return false
                }
            }
        }
    }

    /// The string the bytes in `range` spell, which must be valid UTF-8.
    func string(in range: Range<Int>) -> String {
        extracting(range).withUnsafeBufferPointer { String(decoding: $0, as: UTF8.self) }
    }
}
