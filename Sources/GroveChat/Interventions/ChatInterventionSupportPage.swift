//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveViews
public import SwiftUI


/// Shows the support page that ``ChatInterventions`` asks for, if this is the view to show it.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct ChatInterventionSupportPagePresenter: ViewModifier {
    let interventions: ChatInterventions

    @State private var presenter = ChatInterventions.Presenter()
    /// The action the participant chose, which waits for the page to be gone.
    @State private var completion: (@MainActor () -> Void)?

    private var presentation: Binding<ChatInterventions.Presentation?> {
        let presentation = interventions.presentation(for: presenter)
        return Binding {
            presentation
        } set: { newValue in
            // When another view takes the page over, this one has not closed it.
            if newValue == nil, let presentation, interventions.presentation(for: presenter)?.id == presentation.id {
                interventions.close(presentation)
            }
        }
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: presentation) {
                completion?()
                completion = nil
            } content: { presentation in
                ChatInterventionSupportPage(presentation: presentation) { completion in
                    self.completion = completion
                    interventions.close(presentation)
                }
            }
            .onAppear {
                interventions.add(presenter)
            }
            .onDisappear {
                interventions.remove(presenter)
            }
    }
}


/// Tells the participant who can help them, with everything to call, text or open one tap away.
@available(iOS 18, macOS 15, watchOS 11, *)
private struct ChatInterventionSupportPage: View {
    let presentation: ChatInterventions.Presentation
    /// Closes the page and then runs the closure.
    let close: @MainActor (_ completion: @escaping @MainActor () -> Void) -> Void

    private var page: ChatIntervention.SupportPage {
        presentation.page
    }

    private var tint: Color? {
        presentation.intervention.urgency == .urgent ? presentation.intervention.urgency.color : nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: presentation.intervention.systemImage)
                        .font(.system(size: 44))
                        .foregroundStyle(presentation.intervention.urgency.color)
                        .accessibilityHidden(true)
                    Text(page.title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(page.message)
                    actions
                        .padding(.vertical, 8)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    DismissButton()
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 420)
        #endif
    }

    private var actions: some View {
        VStack(spacing: 12) {
            ForEach(Array(page.actions.enumerated()), id: \.offset) { index, action in
                if index == 0 {
                    button(for: action)
                        .buttonStyle(.borderedProminent)
                        .tint(tint)
                } else {
                    button(for: action)
                        .buttonStyle(.bordered)
                }
            }
        }
        .controlSize(.large)
    }

    @ViewBuilder
    private func button(for action: ChatIntervention.Action) -> some View {
        switch action.kind {
        case .open(let url):
            Link(destination: url) {
                label(for: action)
            }
        case .perform(let perform):
            Button {
                close(perform)
            } label: {
                label(for: action)
            }
        }
    }

    private func label(for action: ChatIntervention.Action) -> some View {
        Label {
            Text(action.title)
        } icon: {
            Image(systemName: action.systemImage)
                .accessibilityHidden(true)
        }
        .fontWeight(.semibold)
        .frame(maxWidth: .infinity)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension View {
    /// Shows the support page of an intervention over this view.
    ///
    /// A chat with the ``SwiftUICore/View/chatInterventions(_:chatID:)`` modifier already does. Apply this one to the other screens
    /// where a participant may be when a message turns out to need help, for example the one they return to from the chat. Also
    /// apply it to what covers the chat, such as a sheet, because a page can't come up from behind it.
    ///
    /// ### Usage
    ///
    /// ```swift
    /// NavigationStack {
    ///     ChatsList()
    /// }
    /// .chatInterventionSupportPage(interventions)
    /// ```
    ///
    /// Several views on screen can have the modifier. Only the one that appeared last shows the page. If none is on screen, the
    /// page waits for the next one.
    ///
    /// - Parameter interventions: The app's interventions.
    public func chatInterventionSupportPage(_ interventions: ChatInterventions) -> some View {
        modifier(ChatInterventionSupportPagePresenter(interventions: interventions))
    }
}


#if DEBUG
@available(iOS 18, macOS 15, watchOS 11, *)
#Preview {
    @Previewable @State var interventions = ChatInterventions()
    Color.clear
        .chatInterventionBanners(interventions)
        .chatInterventionSupportPage(interventions)
        .task {
            interventions.raise(.preview, inChat: "chat")
        }
}
#endif
