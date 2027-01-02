//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(UIKit)
import GroveViews
import PencilKit
import SwiftUI


@available(iOS 18, macOS 15, watchOS 11, *)
struct AnnotateImageSheet: View {
    nonisolated private static let editorCoordinateSpace = "AnnotationEditor"
    private static let imageMargin = CGFloat(12)
    private static let overlaySpacing = CGFloat(12)
    private static let overlayPadding = CGFloat(8)

    @Environment(\.dismiss) private var dismiss
    @Environment(\.questionnaireLanguage) private var language

    let task: Questionnaire.Task
    let config: AnnotateImageConfig
    let image: UIImage
    @Binding var response: QuestionnaireResponses.ImageAnnotation

    @State private var selectedRegion: AnnotateImageConfig.Region?
    @State private var isErasing = false
    @State private var history = AnnotationHistoryController()
    @State private var editorHeight = CGFloat.zero
    @State private var promptBottom = CGFloat.zero
    @State private var regionPickerTop = CGFloat.zero

    var body: some View {
        NavigationStack {
            ZStack {
                AnnotationEditorCanvas(
                    image: image,
                    tool: tool,
                    isDrawingEnabled: isErasing || selectedRegion != nil,
                    drawing: $response.drawing,
                    contentInsets: contentInsets,
                    overlayInsets: overlayInsets,
                    history: history
                )
                VStack(spacing: 0) {
                    AnnotationSheetHeader(title: task.title.resolved(in: language), subtitle: task.subtitle.resolved(in: language))
                        .padding(.horizontal, Self.imageMargin)
                        .onGeometryChange(
                            for: CGFloat.self,
                            of: { $0.frame(in: .named(Self.editorCoordinateSpace)).maxY }
                        ) { promptBottom = $0 }
                    Spacer(minLength: 0)
                    AnnotationRegionPicker(regions: config.regions, selectedRegion: $selectedRegion, isErasing: $isErasing)
                        .onGeometryChange(
                            for: CGFloat.self,
                            of: { $0.frame(in: .named(Self.editorCoordinateSpace)).minY }
                        ) { regionPickerTop = $0 }
                }
                .padding(.vertical, Self.overlayPadding)
                .allowsHitTesting(true)
            }
            .coordinateSpace(name: Self.editorCoordinateSpace)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { editorHeight = $0 }
            .navigationTitle(Text("Annotate Image", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .makeBackgroundMatchFormBackground()
            .toolbar {
                toolbarContent
            }
        }
        .interactiveDismissDisabled()
        .onAppear(perform: selectOnlyRegion)
    }

    private var tool: any PKTool {
        if isErasing {
            return AnnotationDrawingStyle.eraser(for: image)
        }
        return selectedRegion.map { AnnotationDrawingStyle.tool(for: $0, image: image) } ?? PKInkingTool(.crayon)
    }

    /// How far the prompt and the region picker reach into the editor.
    private var overlayInsets: UIEdgeInsets {
        UIEdgeInsets(
            top: promptBottom,
            left: 0,
            bottom: regionPickerTop > 0 ? max(editorHeight - regionPickerTop, 0) : 0,
            right: 0
        )
    }

    private var contentInsets: UIEdgeInsets {
        UIEdgeInsets(
            top: overlayInsets.top + Self.overlaySpacing,
            left: Self.imageMargin,
            bottom: regionPickerTop > 0 ? overlayInsets.bottom + Self.overlaySpacing : 0,
            right: Self.imageMargin
        )
    }

    /// Undo and Redo stay on the leading side. Close and Done share one trailing item,
    /// so the drawing becoming empty does not move Undo or Redo.
    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        if history.canUndo || history.canRedo {
            ToolbarItemGroup(placement: .topBarLeading) {
                Button(action: history.undo) {
                    Label(LocalizedStringResource("Undo", bundle: .module), systemImage: "arrow.uturn.backward")
                }
                .disabled(!history.canUndo)
                Button(action: history.redo) {
                    Label(LocalizedStringResource("Redo", bundle: .module), systemImage: "arrow.uturn.forward")
                }
                .disabled(!history.canRedo)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if response.drawing.isEmpty {
                Button(action: dismiss.callAsFunction) {
                    Label(LocalizedStringResource("Close", bundle: .module), systemImage: "xmark")
                }
                .accessibilityIdentifier("CloseImageAnnotationEditor")
            } else if #available(iOS 26, macOS 26, *) {
                Button(role: .confirm, action: dismiss.callAsFunction) {
                    Label(LocalizedStringResource("Done", bundle: .module), systemImage: "checkmark")
                }
            } else {
                Button(action: dismiss.callAsFunction) {
                    Label(LocalizedStringResource("Done", bundle: .module), systemImage: "checkmark")
                }
                .buttonStyleGlassProminent()
            }
        }
    }

    private func selectOnlyRegion() {
        if selectedRegion == nil {
            selectedRegion = config.regions.first
        }
    }
}
#endif
