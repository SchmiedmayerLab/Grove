//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2024 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if MLX
public import GroveLLMLocal
import GroveViews
import MLXLLM
public import SwiftUI


/// Provides an onboarding view for downloading locally executed Grove LLMs to the device.
/// 
/// It can be combined with the GroveViews `ManagedNavigationStack` to create an easy onboarding flow within the application.
///
/// The ``LLMLocalDownloadView/init(model:downloadDescription:action:)-(_,LocalizedStringResource,_)`` initializer accepts a download description displayed in the view, the `LLMLocalModel` representing the model to be downloaded, and an action closure to move onto the next (onboarding) step.
///
/// The heavy lifting of downloading and storing the model is done by the ``LLMLocalDownloadManager`` which exposes the current downloading state view the ``LLMLocalDownloadManager/state`` property of type ``LLMLocalDownloadManager/DownloadState``.
///
/// ### Usage
///
/// ```swift
/// struct LLMLocalDownloadApp: View {
///     var body: some View {
///         ManaagedNavigationStack {
///             LLMLocalOnboardingDownloadView()
///         }
///     }
/// }
///
/// struct LLMLocalOnboardingDownloadView: View {
///     @Environment(ManagedNavigationStack.Path.self) private var onboardingNavigationPath
///
///     var body: some View {
///         LLMLocalDownloadView(
///             model: .llama3_8B_4bit,
///             downloadDescription: "The Llama3 8B model will be downloaded"
///         ) {
///             onboardingNavigationPath.nextStep()
///         }
///     }
/// }
/// ```
@available(iOS 18, macOS 15, watchOS 11, *)
public struct LLMLocalDownloadView: View {
    /// The ``LLMLocalDownloadManager`` manages the download and storage of the models.
    @State private var downloadManager: LLMLocalDownloadManager
    /// The action that should be performed when pressing the primary button of the view.
    private let action: () async throws -> Void
    /// Description of the to-be-downloaded model shown in the ``LLMLocalDownloadView``.
    private let downloadDescription: Text
    // periphery:ignore - read through its projected value
    /// Indicates the state of the view, get's derived from the ``LLMLocalDownloadManager/state``.
    @State private var viewState: ViewState = .idle

    
    public var body: some View {
        PageView(
            content: {
                VStack {
                    informationView
                    
                    if !modelExist {
                        downloadButton
                        
                        if isDownloading {
                            downloadProgressView
                        }
                    } else {
                        Group {
                            switch downloadManager.state {
                            case .downloaded:
                                Text("LLM_DOWNLOADED_DESCRIPTION", bundle: .module)
                            default:
                                Text("LLM_ALREADY_DOWNLOADED_DESCRIPTION", bundle: .module)
                            }
                        }
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 16)
                        .bold()
                        .italic()
                    }
                    
                    Spacer()
                }
                .transition(.opacity)
                .animation(.easeInOut, value: isDownloading || modelExist)
            }, footer: {
                PageActions(.init("LLM_DOWNLOAD_NEXT_BUTTON", bundle: .atURL(from: .module))) {
                    try await self.action()
                }
                .disabled(!modelExist)
            }
        )
            .map(state: downloadManager.state, to: $viewState)
            .viewStateAlert(state: $viewState)
            .navigationBarBackButtonHidden(isDownloading)
            .onAppear {
                // Earlier versions did not download all configuration files, such as separate chat templates.
                downloadManager.addMissingConfiguration()
            }
    }
    
    /// Presents information about the model download.
    @MainActor @ViewBuilder private var informationView: some View {
        PageHeader(
            title: .init("LLM_DOWNLOAD_TITLE", bundle: .atURL(from: .module)),
            subtitle: .init("LLM_DOWNLOAD_SUBTITLE", bundle: .atURL(from: .module))
        )
        Spacer()
        Image(systemName: "shippingbox")
            .font(.system(size: 100))
            .foregroundColor(.accentColor)
            .accessibilityHidden(true)
        downloadDescription
            .multilineTextAlignment(.center)
            .padding(.vertical, 16)
    }
    
    /// Button which starts the download of the model.
    @MainActor private var downloadButton: some View {
        Button {
            downloadManager.startDownload()
        } label: {
            Text("LLM_DOWNLOAD_BUTTON", bundle: .module)
                .bold()
                .frame(maxWidth: .infinity)
        }
        .actionButtonStyle(.primary)
        .controlSize(.large)
        .disabled(isDownloading)
        .padding(.vertical)
    }
    
    /// A progress view indicating the state of the download
    @MainActor private var downloadProgressView: some View {
        VStack(alignment: .center) {
            ProgressView(value: downloadProgress, total: 100.0)
                .progressViewStyle(LinearProgressViewStyle())
                .padding()
            Text("Downloaded \(String(format: "%.0f", downloadProgress))% of 100%.", bundle: .module)
                .padding(.top, 5)
        }
    }
    
    /// A `Bool` flag indicating if the model is currently being downloaded
    @MainActor private var isDownloading: Bool {
        if case .downloading = self.downloadManager.state {
            return true
        }
        
        return false
    }
    
    /// Represents the download progress of the model in percent (from 0 to 100)
    @MainActor private var downloadProgress: Double {
        if case .downloading(let progress) = self.downloadManager.state {
            return progress.fractionCompleted * 100
        } else if case .downloaded = self.downloadManager.state {
            return 100.0
        }
        
        return 0.0
    }
    
    /// A `Bool` flag indicating if the model already exists on the device
    private var modelExist: Bool {
        self.downloadManager.modelExist
    }
    
    
    /// Creates a ``LLMLocalDownloadView`` that presents an onboarding view that helps with downloading the necessary LLM files from remote servers.
    ///
    /// - Parameters:
    ///   - model: An `LLMLocalModel` representing the model to download.
    ///   - downloadDescription: Localized description of the to-be-downloaded model shown in the ``LLMLocalDownloadView``.
    ///   - action: The action that should be performed when pressing the primary button of the view.
    public init(
        model: LLMLocalModel,
        downloadDescription: LocalizedStringResource,
        action: @escaping () async throws -> Void
    ) {
        self._downloadManager = State(
            wrappedValue: LLMLocalDownloadManager(model: model)
        )
        self.downloadDescription = Text(downloadDescription)
        self.action = action
    }
    
    /// Creates a ``LLMLocalDownloadView`` that presents an onboarding view that helps with downloading the necessary LLM files from remote servers.
    ///
    /// - Parameters:
    ///   - model: An `LLMLocalModel` representing the model to download.
    ///   - downloadDescription: Description of the to-be-downloaded model shown in the ``LLMLocalDownloadView``.
    ///   - action: The action that should be performed when pressing the primary button of the view.
    @_disfavoredOverload
    public init<S: StringProtocol>(
        model: LLMLocalModel,
        downloadDescription: S,
        action: @escaping () async throws -> Void
    ) {
        self._downloadManager = State(
            wrappedValue: LLMLocalDownloadManager(model: model)
        )
        self.downloadDescription = Text(verbatim: String(downloadDescription))
        self.action = action
    }
}


#if DEBUG
@available(iOS 18, macOS 15, watchOS 11, *)
#Preview {
    LLMLocalDownloadView(
        model: .llama3_2_3B_4bit,
        downloadDescription: LocalizedStringResource("LLM_DOWNLOAD_DESCRIPTION", bundle: .atURL(from: .module)),
        action: {}
    )
}
#endif
#endif
