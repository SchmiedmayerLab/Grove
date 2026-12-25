//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2022 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if MLX
public import Foundation
public import GroveLLMLocal
import GroveViews
import Hub
import Observation
import os


/// Manages the download and storage of Large Language Models (LLM) to the local device.
///
/// One configures the ``LLMLocalDownloadManager`` via the ``LLMLocalDownloadManager/init(model:)`` initializer,
/// passing a download `URL` as well as a storage `URL` to the ``LLMLocalDownloadManager``.
/// The download of a model is started via ``LLMLocalDownloadManager/startDownload()`` and can be cancelled (early) via ``LLMLocalDownloadManager/cancelDownload()``.
/// 
/// The current state of the ``LLMLocalDownloadManager`` is exposed via the ``LLMLocalDownloadManager/state`` property which
/// is of type ``LLMLocalDownloadManager/DownloadState``, containing states such as ``LLMLocalDownloadManager/DownloadState/downloading(progress:)``
/// which includes the progress of the download or ``LLMLocalDownloadManager/DownloadState/downloaded`` which indicates that the download has finished.
@available(iOS 18, macOS 15, watchOS 11, *)
@Observable
public final class LLMLocalDownloadManager: NSObject, Sendable {
    /// An enum containing all possible states of the ``LLMLocalDownloadManager``.
    public enum DownloadState: Equatable, Sendable {
        case idle
        /// The model is being downloaded. The progress is the downloaded fraction of all bytes, from 0 to 1.
        case downloading(progress: Double)
        case downloaded
        case error(any LocalizedError)
        
        
        public static func == (lhs: LLMLocalDownloadManager.DownloadState, rhs: LLMLocalDownloadManager.DownloadState) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle): true
            // Observers are only notified about states that differ, so the progress has to be part of the comparison.
            case let (.downloading(lhs), .downloading(rhs)): lhs == rhs
            case (.downloaded, .downloaded): true
            case (.error, .error): true
            default: false
            }
        }
    }


    private static let logger = Logger(subsystem: "org.grovealliance", category: "GroveLLMLocalDownload")
    private static let weightFiles = ["*.safetensors"]
    private static let configurationFiles = ["*.json", "*.jinja"]
    
    /// The model to download.
    private let model: LLMLocalModel
    /// The `URLSessionDownloadTask` that handles the download of the model.
    @ObservationIgnored @MainActor private var downloadTask: Task<(), Never>?
    /// Indicates the current state of the ``LLMLocalDownloadManager``.
    @MainActor public var state: DownloadState = .idle


    /// Indicates if the model is already downloaded to storage.
    @ObservationIgnored public var modelExist: Bool {
        LLMLocalDownloadManager.modelExist(model: model)
    }


    /// Initializes a ``LLMLocalDownloadManager`` instance to manage the download of Large Language Model (LLM) files from remote servers.
    ///
    /// - Parameters:
    ///   - model: The Huggingface model ID of the LLM that needs to be downloaded.
    public init(model: LLMLocalModel) {
        self.model = model
    }


    /// Checks if a model is already downloaded to the local device.
    ///
    /// - Parameter model: The model to check for local existence.
    /// - Returns: A Boolean value indicating whether the model exists on the device.
    public static func modelExist(model: LLMLocalModel) -> Bool {
        LLMLocalSession.isModelDownloaded(model.hubID)
    }
    
    /// Starts the download of the specified model or continues an interrupted one.
    ///
    /// If the model is already downloaded, only configuration files that are missing on the device are added.
    @MainActor
    public func startDownload() {
        cancelDownload()
        
        if modelExist {
            state = .downloaded
            addMissingConfiguration()
            return
        }
        
        state = .downloading(progress: 0)
        downloadTask = Task(priority: .userInitiated) {
            let result: DownloadState
            do {
                try await downloadWithHub()
                result = .downloaded
            } catch {
                result = .error(
                    AnyLocalizedError(
                        error: error,
                        defaultErrorDescription: LocalizedStringResource(
                            "LLM_DOWNLOAD_FAILED_ERROR",
                            bundle: .atURL(from: .module)
                        )
                    )
                )
            }
            // `cancelDownload()` already reset the state, and another download may have started since.
            guard !Task.isCancelled else {
                return
            }
            downloadTask = nil
            state = result
        }
    }
    
    /// Cancels the download of a specified model via a `URLSessionDownloadTask`.
    @MainActor
    public func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        state = .idle
    }

    /// Adds configuration files that are missing on the device if the model is already downloaded.
    ///
    /// The files are loaded in the background without changing the ``state``.
    @MainActor
    func addMissingConfiguration() {
        guard modelExist, downloadTask == nil else {
            return
        }
        downloadTask = Task {
            await downloadMissingConfiguration()
        }
    }

    private func downloadWithHub() async throws {
        let downloadDirectory = LLMLocalSession.modelDirectory(for: model.hubID)
            .appending(component: LLMLocalModelFiles.downloadDirectoryName, directoryHint: .isDirectory)
        // This directory marks the model as incomplete until all files are present.
        try FileManager.default.createDirectory(at: downloadDirectory, withIntermediateDirectories: true)
        // The cache of the client keeps partial files, so that an interrupted download of a large file continues where it stopped.
        let hubApi = HubApi(downloadBase: .cachesDirectory, cache: .init(cacheDirectory: downloadDirectory), useOfflineMode: false)
        let filenames = try await hubApi.getFilenames(from: model.hubID, matching: Self.weightFiles + Self.configurationFiles)
        var files: [(name: String, size: Double)] = []
        for filename in filenames {
            let metadata = try await hubApi.getFileMetadata(from: model.hubID, matching: filename)
            files.append((filename, Double(metadata.first?.size ?? 0)))
        }
        // The client weights all files equally, although nearly all bytes of a model are in its weights.
        let totalSize = max(files.reduce(0) { $0 + $1.size }, 1)
        var completedSize = 0.0
        for file in files {
            let previousSize = completedSize
            try await hubApi.snapshot(from: model.hubID, matching: file.name) { progress in
                let fraction = (previousSize + progress.fractionCompleted * file.size) / totalSize
                Task { @MainActor in
                    guard self.downloadTask != nil else {
                        return
                    }
                    self.state = .downloading(progress: fraction)
                }
            }
            // A cancelled snapshot returns without an error.
            try Task.checkCancellation()
            completedSize += file.size
        }
        try FileManager.default.removeItem(at: downloadDirectory)
        // The repository of the model may lack files that are required to load it.
        guard modelExist else {
            throw LLMLocalError.modelNotFound
        }
    }
    
    /// Adds missing configuration files, such as a chat template that earlier versions did not download.
    ///
    /// The model stays usable if this fails, for example without a connection.
    private func downloadMissingConfiguration() async {
        let directory = LLMLocalSession.modelDirectory(for: model.hubID)
        do {
            let missingFiles = try await LLMLocalSession.hubApi
                .getFilenames(from: model.hubID, matching: Self.configurationFiles)
                .filter { !FileManager.default.fileExists(atPath: directory.appending(path: $0).path(percentEncoded: false)) }
            if !missingFiles.isEmpty {
                try await LLMLocalSession.hubApi.snapshot(from: model.hubID, matching: missingFiles)
            }
        } catch {
            Self.logger.warning("GroveLLMLocalDownload: Failed to check for missing configuration files: \(error)")
        }
    }
}
#endif
