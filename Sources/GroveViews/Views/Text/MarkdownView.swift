//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2025 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import GroveFoundation
public import SwiftUI
#if Textual
import Textual
#endif


/// Displays a Markdown document, with optional support for dynamic and interactive content.
///
/// You use this view to display [`MarkdownDocument`](../../../GroveFoundation/GroveFoundation.docc/GroveFoundation.md).
///
/// - Note: The `MarkdownView` intentionally does not wrap its contents in a `ScrollView`.
///     Instead, the parent view should ensure that a `MarkdownView` is always placed within a `ScrollView`.
///
/// The `MarkdownView` applies the SwiftUI's `id(_:)` modifier to all blocks with a nonnil `id`, enabling apps to programmatically navigate to specific sections within the document via a `ScrollViewProxy`.
///
/// ## Topics
///
/// ### Initializers
/// - ``init(markdownDocument:dividerRule:customElementViewProvider:)``
/// - ``CustomElementViewProvider``
/// - ``DividerRule``
///
/// ### Legacy Initializers
/// - ``init(markdown:state:)``
/// - ``init(asyncMarkdown:state:)``
@available(iOS 18, macOS 15, watchOS 11, *)
public struct MarkdownView<CustomElementView: View>: View {
    /// Allows injecting views representing custom elements into the ``MarkdownView``
    public typealias CustomElementViewProvider = @MainActor (
        _ blockIdx: Int,
        _ element: MarkdownDocument.CustomElement
    ) -> CustomElementView

    /// Defines when the ``MarkdownView`` places `Divider`s between its sections.
    ///
    /// When rendering a [`MarkdownDocument`](../../../GroveFoundation/GroveFoundation.docc/GroveFoundation.md),
    /// the ``MarkdownView`` internally turns each of the `MarkdownDocument`'s [`Block`](../../../GroveFoundation/GroveFoundation.docc/GroveFoundation.md)s into a separate SwiftUI `View`.
    ///
    /// In some cases, you might want to have a `Divider` placed between two blocks, e.g. to visually separate interactive elements from the surrounding Markdown.
    ///
    /// For example, the following ``DividerRule`` places `Divider`s around custom elements:
    /// ```swift
    /// /// Places dividers after all markdown blocks that precede a customElement block, and after all customElement blocks,
    /// /// thereby ensuring that all customElement blocks are surrounded by Dividers, without there being any duplicates.
    /// let rule = DividerRule { idx, block -> Bool in
    ///     let next = document.blocks[idx + 1]
    ///     return block.isMarkdown && next.isCustomElement || block.isCustomElement
    /// }
    /// ```
    ///
    /// - Note: This API isn't the only way of placing `Divider`s; for more complex scenarios you could for example also use the ``CustomElementViewProvider``
    ///     to provide additional Views other than just the main content you wish to have rendered for a custom tag.
    public struct DividerRule {
        /// The `MarkdownView` will never place any dividers
        @inlinable public static var never: Self {
            .init { _, _ in false }
        }

        /// The `MarkdownView` will always place dividers
        @inlinable public static var always: Self {
            .init { _, _ in true }
        }

        @usableFromInline
        let shouldInsertDividerAfter: @MainActor (_ blockIdx: Int, _ block: borrowing MarkdownDocument.Block) -> Bool

        /// Creates a `DividerRule` that uses a custom, dynamic condition.
        ///
        /// - Parameters:
        ///   - shouldInsertDividerAfter: A predicate that returns `true` if a divider should be placed after the block at `blockIdx`.
        ///     - blockIdx: the index of the block in question
        ///     - block: the block in question
        @inlinable
        public init(_ shouldInsertDividerAfter: @escaping @MainActor (_ blockIdx: Int, _ block: borrowing MarkdownDocument.Block) -> Bool) {
            self.shouldInsertDividerAfter = shouldInsertDividerAfter
        }
    }

    private enum LoadingState {
        case pending(() async -> Data, viewStateBinding: Binding<ViewState>)
        case loaded(MarkdownDocument)
    }


    @Environment(\.multilineTextAlignment) private var textAlignment
    @Environment(\.markdownHeadings) private var headings

    private let dividerRule: DividerRule
    private let customElementViewProvider: CustomElementViewProvider
    @State private var loadingState: LoadingState

    private var frameAlignment: Alignment {
        switch textAlignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    @_documentation(visibility: internal)
    public var body: some View {
        Group {
            switch loadingState {
            case .pending:
                ProgressView()
                    .padding()
            case .loaded(let document):
                let blocks = document.blocks
                VStack(spacing: 12) {
                    ForEach(Array(blocks.indices), id: \.self) { blockIdx in
                        let block = blocks[blockIdx]
                        view(for: block, at: blockIdx, in: document)
                            .id(block.id)
                        let isLast = blockIdx >= blocks.endIndex - 1
                        if !isLast && dividerRule.shouldInsertDividerAfter(blockIdx, block) {
                            Divider()
                        }
                    }
                }
            }
        }
        .task {
            switch loadingState {
            case .loaded:
                break
            case let .pending(markdownData, viewStateBinding):
                viewStateBinding.wrappedValue = .processing
                do {
                    let document = try MarkdownDocument(processing: await markdownData())
                    loadingState = .loaded(document)
                    viewStateBinding.wrappedValue = .idle
                } catch {
                    viewStateBinding.wrappedValue = .error(AnyLocalizedError(error: error))
                    // SAFETY: we statically know this text, and we know that it will parse successfully.
                    loadingState = .loaded(try! MarkdownDocument( // swiftlint:disable:this force_try
                        processing: String(localized: "MARKDOWN_LOADING_ERROR", bundle: .module)
                    ))
                }
            }
        }
    }

    private init(loadingState: LoadingState, dividerRule: DividerRule, customElementViewProvider: @escaping CustomElementViewProvider) {
        self._loadingState = .init(initialValue: loadingState)
        self.dividerRule = dividerRule
        self.customElementViewProvider = customElementViewProvider
    }

    /// Creates a new MarkdownView
    ///
    /// - parameter document: The [`MarkdownDocument`](../../../GroveFoundation/GroveFoundation.docc/GroveFoundation.md) the view should display
    /// - parameter dividerRule: Defines when the view should place a `Divider` between two sections. Defaults to ``DividerRule/never``.
    /// - parameter customElementViewProvider: A `ViewBuilder` closure that provides backing views for custom elements in the Markdown which cannot be handled by the ``MarkdownView`` itself.
    public init(
        document: MarkdownDocument,
        dividerRule: DividerRule = .never,
        @ViewBuilder _ customElementViewProvider: @escaping CustomElementViewProvider
    ) {
        self.init(
            loadingState: .loaded(document),
            dividerRule: dividerRule,
            customElementViewProvider: customElementViewProvider
        )
    }


    /// Creates a new MarkdownView.
    ///
    /// - parameter document: The [`MarkdownDocument`](../../../GroveFoundation/GroveFoundation.docc/GroveFoundation.md) the view should display.
    /// - parameter dividerRule: Defines when the view should place a `Divider` between two sections. Defaults to ``DividerRule/never``.
    public init(
        document: MarkdownDocument,
        dividerRule: DividerRule = .never
    ) where CustomElementView == EmptyView {
        self.init(document: document, dividerRule: dividerRule) { _, _ in
            EmptyView()
        }
    }


    @ViewBuilder
    private func view(for block: MarkdownDocument.Block, at idx: Int, in document: MarkdownDocument) -> some View {
        switch block {
        case .markdown(id: _, let content):
            text(for: content, baseUrl: document.baseUrl)
                .frame(maxWidth: .infinity, alignment: frameAlignment)
        case .customElement(let element):
            customElementViewProvider(idx, element)
        }
    }

    private func text(for markdown: String, baseUrl: URL?) -> some View {
        #if Textual
        StructuredText(markdown: markdown, baseURL: baseUrl)
            .textual.imageAttachmentLoader(.image(relativeTo: baseUrl))
            .textual.headingStyle(MarkdownHeadingStyle(headings: headings))
            .textual.paragraphStyle(MarkdownParagraphStyle())
        #else
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        return Text((try? AttributedString(markdown: markdown, options: options, baseURL: baseUrl)) ?? AttributedString(markdown))
        #endif
    }
}


// MARK: Backwards Compatibility

@available(iOS 18, macOS 15, watchOS 11, *)
extension MarkdownView {
    /// Creates a new MarkdownView
    ///
    /// - parameter markdownDocument: The [`MarkdownDocument`](../../../GroveFoundation/GroveFoundation.docc/GroveFoundation.md) the view should display
    /// - parameter dividerRule: Defines when the view should place a `Divider` between two sections. Defaults to ``DividerRule/never``.
    /// - parameter customElementViewProvider: A `ViewBuilder` closure that provides backing views for custom elements in the Markdown which cannot be handled by the ``MarkdownView`` itself.
    @available(*, deprecated, renamed: "init(document:dividerRule:_:)")
    public init(
        markdownDocument: MarkdownDocument,
        dividerRule: DividerRule = .never,
        @ViewBuilder customElementViewProvider: @escaping CustomElementViewProvider
    ) {
        self.init(
            loadingState: .loaded(markdownDocument),
            dividerRule: dividerRule,
            customElementViewProvider: customElementViewProvider
        )
    }

    /// Creates a new MarkdownView.
    ///
    /// - parameter markdownDocument: The [`MarkdownDocument`](../../../GroveFoundation/GroveFoundation.docc/GroveFoundation.md) the view should display.
    /// - parameter dividerRule: Defines when the view should place a `Divider` between two sections. Defaults to ``DividerRule/never``.
    @available(*, deprecated, renamed: "init(document:dividerRule:)")
    public init(
        markdownDocument: MarkdownDocument,
        dividerRule: DividerRule = .never
    ) where CustomElementView == EmptyView {
        self.init(markdownDocument: markdownDocument, dividerRule: dividerRule) { _, _ in
            EmptyView()
        }
    }

    /// Creates a ``MarkdownView`` that displays the content of a markdown file as an UTF-8 representation that is loaded asynchronously.
    /// - Parameters:
    ///   - asyncMarkdown: An async closure to load the markdown in an UTF-8 representation.
    ///   - state: A `Binding` to observe the ``ViewState`` of the ``MarkdownView``.
    @available(
        *,
         deprecated,
         renamed: "init(markdownDocument:dividerRule:)",
         message: "Support for asynchronous loading of the markdown `Data` will be removed in a future release and should be moved into clients if they wish to retain this behaviour."
         // swiftlint:disable:previous line_length
    )
    public init(
        asyncMarkdown: @escaping () async -> Data,
        state: Binding<ViewState> = .constant(.idle)
    ) where CustomElementView == EmptyView {
        self.init(
            loadingState: .pending(asyncMarkdown, viewStateBinding: state),
            dividerRule: .never,
            customElementViewProvider: { _, _ in EmptyView() }
        )
    }

    /// Creates a ``MarkdownView`` that displays the content of a markdown file
    /// - Parameters:
    ///   - markdown: A `Data` instance containing the markdown file in an UTF-8 representation.
    ///   - state: A `Binding` to observe the ``ViewState`` of the ``MarkdownView``.
    @available(
        *,
         deprecated,
         renamed: "init(markdownDocument:dividerRule:)",
         message: "Support for asynchronous loading of the markdown `Data` will be removed in a future release and should be moved into clients if they wish to retain this behaviour."
         // swiftlint:disable:previous line_length
    )
    public init(
        markdown: Data,
        state: Binding<ViewState> = .constant(.idle)
    ) where CustomElementView == EmptyView {
        self.init(
            asyncMarkdown: { markdown },
            state: state
        )
    }
}
