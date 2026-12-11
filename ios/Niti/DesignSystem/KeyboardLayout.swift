import SwiftUI
import UIKit

/// Listen on the scene window so the same interaction works inside sheets and navigation destinations.
struct KeyboardDismissObserver: UIViewRepresentable {
  func makeUIView(context: Context) -> KeyboardTapView { KeyboardTapView() }
  func updateUIView(_ uiView: KeyboardTapView, context: Context) {}
}

final class KeyboardTapView: UIView, UIGestureRecognizerDelegate {
  private weak var editingView: UIView?
  private weak var touchedWhileEditing: UIView?
  private lazy var tap = {
    let recognizer = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
    recognizer.delegate = self
    recognizer.cancelsTouchesInView = false
    recognizer.delaysTouchesBegan = false
    recognizer.delaysTouchesEnded = false
    return recognizer
  }()

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(editingBegan(_:)), name: name, object: nil)
    }
  }

  required init?(coder: NSCoder) { nil }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    tap.view?.removeGestureRecognizer(tap)
    window?.addGestureRecognizer(tap)
  }

  @objc private func editingBegan(_ notification: Notification) {
    guard let view = notification.object as? UIView, let window, view.window === window else { return }
    editingView = view
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    touchedWhileEditing = nil
    guard let field = editingView, field.isFirstResponder, field.window === window else { return false }
    var candidate = touch.view
    while let view = candidate {
      if view is UITextInput || view is UIControl { return false }
      candidate = view.superview
    }
    touchedWhileEditing = field
    return true
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

  @objc private func dismissKeyboard() {
    if let field = touchedWhileEditing, field.isFirstResponder { field.resignFirstResponder() }
    touchedWhileEditing = nil
  }
}

/// Covers the area behind the rounded system keyboard without moving the composer.
/// The keyboard layout guide follows interactive dismissal and keyboard-height changes.
private struct ComposerKeyboardBackdrop: UIViewRepresentable {
  func makeUIView(context: Context) -> KeyboardBackdropView { KeyboardBackdropView() }
  func updateUIView(_ view: KeyboardBackdropView, context: Context) {
    view.cover.overrideUserInterfaceStyle = context.environment.colorScheme == .dark ? .dark : .light
    view.cover.backgroundColor = UIColor(Palette.background)
  }
  static func dismantleUIView(_ view: KeyboardBackdropView, coordinator: ()) {
    view.removeCover()
  }
}

private final class KeyboardBackdropView: UIView {
  let cover = UIView()
  private weak var attachedWindow: UIWindow?
  private var coverConstraints: [NSLayoutConstraint] = []

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    cover.isUserInteractionEnabled = false
    cover.isOpaque = true
    cover.isAccessibilityElement = false
    cover.translatesAutoresizingMaskIntoConstraints = false
    cover.isHidden = true
    NotificationCenter.default.addObserver(self, selector: #selector(keyboardWillShow),
      name: UIResponder.keyboardWillShowNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(keyboardDidHide),
      name: UIResponder.keyboardDidHideNotification, object: nil)
  }

  required init?(coder: NSCoder) { nil }

  @objc private func keyboardWillShow() { cover.isHidden = false }
  @objc private func keyboardDidHide() { cover.isHidden = true }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard attachedWindow !== window else { return }
    removeCover()
    attachedWindow = window
    guard let window else { return }

    // Use the owning controller's guide: UIWindow's guide does not track keyboard frames.
    // The cover belongs to the scene window so it can extend beyond the composer bounds.
    var ancestor = superview
    while let candidate = ancestor, !(candidate.next is UIViewController) {
      ancestor = candidate.superview
    }
    guard let host = ancestor ?? window.rootViewController?.view else { return }
    window.addSubview(cover)
    let guide = host.keyboardLayoutGuide
    cover.isHidden = guide.layoutFrame.height <= host.safeAreaInsets.bottom
    coverConstraints = [
      cover.leadingAnchor.constraint(equalTo: window.leadingAnchor),
      cover.trailingAnchor.constraint(equalTo: window.trailingAnchor),
      cover.topAnchor.constraint(equalTo: guide.topAnchor),
      cover.bottomAnchor.constraint(equalTo: window.bottomAnchor),
    ]
    NSLayoutConstraint.activate(coverConstraints)
  }

  func removeCover() {
    cover.isHidden = true
    NSLayoutConstraint.deactivate(coverConstraints)
    coverConstraints = []
    cover.removeFromSuperview()
  }
}

private struct FixedActionFooter<Footer: View>: ViewModifier {
  @ViewBuilder var footer: () -> Footer
  @State private var footerHeight: CGFloat = 0

  func body(content: Content) -> some View {
    ZStack(alignment: .bottom) {
      content.safeAreaInset(edge: .bottom, spacing: 0) {
        Color.clear.frame(height: footerHeight).allowsHitTesting(false).accessibilityHidden(true)
      }
      VStack(spacing: 0) {
        Spacer(minLength: 0)
        footer()
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
      }
      .ignoresSafeArea(.keyboard, edges: .bottom)
    }
  }
}

extension View {
  /// Opaque app background behind the keyboard's transparent corners and home-indicator area.
  func keyboardBackdrop() -> some View {
    background { ComposerKeyboardBackdrop().allowsHitTesting(false).accessibilityHidden(true) }
  }

  func fixedActionFooter<Footer: View>(@ViewBuilder _ footer: @escaping () -> Footer) -> some View {
    modifier(FixedActionFooter(footer: footer))
  }
}
