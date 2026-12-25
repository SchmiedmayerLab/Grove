//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// Describes the files in the directory of a downloaded model.
@available(iOS 18, macOS 15, watchOS 11, *)
package enum LLMLocalModelFiles {
    /// The directory with the partial files of a download, which exists until the download has finished.
    package static let downloadDirectoryName = ".download"
    
    /// Checks if the files in the directory of a model are sufficient to load it.
    ///
    /// - Parameter fileNames: The names of all items in the directory of the model.
    /// - Returns: `false` if a download is unfinished or if a required file or a numbered part of the weights is missing.
    package static func areComplete(_ fileNames: [String]) -> Bool {
        guard !fileNames.contains(downloadDirectoryName),
              Set(fileNames).isSuperset(of: ["config.json", "tokenizer.json", "tokenizer_config.json"]),
              fileNames.contains(where: { $0.hasSuffix(".safetensors") }) else {
            return false
        }
        // Large weights are split into parts, such as `model-00001-of-00002.safetensors`.
        let parts = fileNames.compactMap { $0.wholeMatch(of: /(.+)-\d+-of-(\d+)\.safetensors/)?.output }
        return Dictionary(grouping: parts) { "\($0.1)-of-\($0.2)" }
            .values
            .allSatisfy { $0.count == Int($0[0].2) }
    }
}
