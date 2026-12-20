//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import SwiftUI


@available(iOS 18, macOS 15, watchOS 11, *)
private struct FocusesOnTap: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    let isFocused: FocusState<Bool>.Binding
    let isActive: Bool

    func body(content: Content) -> some View {
        #if canImport(UIKit) && !os(watchOS)
        content.background {
            if isActive && isEnabled {
                FieldTapArea {
                    isFocused.wrappedValue = true
                }
            }
        }
        #else
        content
        #endif
    }
}


#if canImport(UIKit) && !os(watchOS)
/// A tap on the window that ends editing, unless it lands on a field or on room that leads into one.
///
/// A SwiftUI gesture on the form fires for taps on its fields too, and a field tapped and told to resign
/// in the same instant keeps or loses the keyboard by chance. A recogniser can look at the touch first.
private struct KeyboardDismissingTap: UIViewRepresentable {
    func makeUIView(context: Context) -> WindowTapView {
        WindowTapView()
    }

    func updateUIView(_ uiView: WindowTapView, context: Context) {}
}


/// Room beside a field that hands its taps to the field.
///
/// A view of its own rather than a SwiftUI gesture, so the window's tap sees the touch land on it and leaves the
/// keyboard alone: a gesture would answer the same tap as the window, which would then take the keyboard away again.
private struct FieldTapArea: UIViewRepresentable {
    let action: @MainActor () -> Void

    func makeUIView(context: Context) -> FieldTapAreaView {
        FieldTapAreaView(action: action)
    }

    func updateUIView(_ uiView: FieldTapAreaView, context: Context) {
        uiView.action = action
    }
}


private final class FieldTapAreaView: UIView {
    var action: @MainActor () -> Void

    init(action: @escaping @MainActor () -> Void) {
        self.action = action
        super.init(frame: .zero)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc
    private func tapped() {
        action()
    }
}


/// Carries the recogniser onto whichever window it lands in, and takes it off again on the way out.
private final class WindowTapView: UIView, UIGestureRecognizerDelegate {
    private var recognizer: UITapGestureRecognizer?
    #if os(iOS)
    private var windowWidth: CGFloat?
    private weak var editingInput: (any UIView & UITextInput)?
    private weak var editingForm: UIScrollView?
    private var boundsObservation: NSKeyValueObservation?
    private var insetObservation: NSKeyValueObservation?
    private var revealScheduled = false
    private var endTracking: DispatchWorkItem?
    #endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        #if os(iOS)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardFrameChanges),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        #if os(iOS)
        stopTrackingEditor()
        windowWidth = window?.bounds.width
        #endif
        if let recognizer {
            recognizer.view?.removeGestureRecognizer(recognizer)
        }
        guard let window else {
            return
        }
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(tapped))
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = self
        window.addGestureRecognizer(recognizer)
        self.recognizer = recognizer
    }

    #if os(iOS)
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let window, windowWidth != window.bounds.width else {
            return
        }
        windowWidth = window.bounds.width
        stopTrackingEditor()
        let controller = sequence(first: self as UIResponder, next: \.next).first { $0 is UIViewController } as? UIViewController
        guard let controller, let input = focusedInput(in: controller.view), let parent = input.superview,
              let form = sequence(first: parent, next: \.superview)
                .first(where: { $0 is UICollectionView || $0 is UITableView }) as? UIScrollView else {
            return
        }
        editingInput = input
        editingForm = form
        let width = window.bounds.width
        let transition = controller.transitionCoordinator
        let duration = transition?.transitionDuration ?? UIView.inheritedAnimationDuration
        let waitsForTransition = transition?.animate(alongsideTransition: nil) { [weak self, weak input] _ in
            if let self, let input, editingInput === input, windowWidth == width {
                observeForm(transitionDuration: duration)
            }
        }
        if waitsForTransition != true {
            observeForm(transitionDuration: duration)
        }
    }

    private func focusedInput(in view: UIView) -> (any UIView & UITextInput)? {
        if view.isFirstResponder {
            return view as? (any UIView & UITextInput)
        }
        return view.subviews.lazy.compactMap { self.focusedInput(in: $0) }.first
    }

    @objc
    private func keyboardFrameChanges(_ notification: Notification) {
        if boundsObservation != nil {
            let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval ?? 0
            finishAfterLayout(animationDuration: duration)
        }
    }

    // The form can restore an old offset while the keyboard finishes the resize after the controller transition.
    private func observeForm(transitionDuration: TimeInterval) {
        guard let form = editingForm else {
            return
        }
        boundsObservation = form.observe(\.bounds) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scheduleReveal() }
        }
        insetObservation = form.observe(\.contentInset) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scheduleReveal() }
        }
        scheduleReveal()
        finishAfterLayout(animationDuration: transitionDuration)
    }

    private func finishAfterLayout(animationDuration: TimeInterval) {
        endTracking?.cancel()
        let finish = DispatchWorkItem { [weak self] in self?.stopTrackingEditor() }
        endTracking = finish
        // UIKit can report a zero-duration keyboard update while the form still has its old insets.
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1, animationDuration), execute: finish)
    }

    private func scheduleReveal() {
        guard !revealScheduled else {
            return
        }
        revealScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }
            revealScheduled = false
            guard let form = editingForm, !form.isTracking, !form.isDecelerating else {
                stopTrackingEditor()
                return
            }
            guard let input = editingInput, input.isFirstResponder, input.window === window,
                  let selection = input.selectedTextRange else {
                return
            }
            let caret = input.convert(input.caretRect(for: selection.end), to: form)
            let visible = form.bounds.inset(by: form.adjustedContentInset)
            guard !caret.isEmpty, visible.height > 0 else {
                return
            }
            let delta = caret.height > visible.height
                ? caret.midY - visible.midY
                : max(0, caret.maxY - visible.maxY) + min(0, caret.minY - visible.minY)
            guard abs(delta) >= 1 else {
                return
            }
            let minimum = -form.adjustedContentInset.top
            let maximum = max(minimum, form.contentSize.height - form.bounds.height + form.adjustedContentInset.bottom)
            let target = min(maximum, max(minimum, form.contentOffset.y + delta))
            if abs(target - form.contentOffset.y) >= 1 {
                form.contentOffset.y = target
            }
        }
    }

    private func stopTrackingEditor() {
        endTracking?.cancel()
        endTracking = nil
        boundsObservation = nil
        insetObservation = nil
        editingInput = nil
        editingForm = nil
    }
    #endif

    @objc
    private func tapped() {
        window?.endEditing(true)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        #if os(iOS)
        stopTrackingEditor()
        #endif
        var view = touch.view
        while let current = view {
            if current is any UITextInput || current is FieldTapAreaView {
                return false
            }
            view = current.superview
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    isolated deinit {
        if let recognizer {
            recognizer.view?.removeGestureRecognizer(recognizer)
        }
    }
}
#endif


@available(iOS 18, macOS 15, watchOS 11, *)
extension View {
    /// Lets the keyboard go the way the system's forms let it go: a tap anywhere else, a drag down the page, or
    /// Return on a single-line field. Apply it to the page's form.
    func dismissesKeyboardLikeAForm() -> some View {
        self
            .scrollDismissesKeyboard(.interactively)
            #if canImport(UIKit) && !os(watchOS)
            .background(KeyboardDismissingTap())
            #endif
    }

    /// Focuses the field that `isFocused` follows on a tap anywhere on the view, such as on the unit beside the field.
    ///
    /// A control on the view, such as a picker, keeps its own taps. A label lets them through only once it no longer
    /// takes hits itself (`allowsHitTesting(false)`). A disabled view takes no taps, so they go beside the field.
    func focusesOnTap(_ isFocused: FocusState<Bool>.Binding, isEnabled: Bool = true) -> some View {
        modifier(FocusesOnTap(isFocused: isFocused, isActive: isEnabled))
    }
}
