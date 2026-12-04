import SwiftUI
import UIKit
import AirRemote

/// The iPhone's keyboard, typing on the Flip. There is no text field: each key goes across as it
/// is pressed, so what was typed lives in the app on the glasses, and Delete deletes there.
struct KeyboardProxy: UIViewRepresentable {
    @Binding var active: Bool
    let send: ([String: Any]) -> Void

    func makeUIView(context: Context) -> KeyCatcher {
        let view = KeyCatcher()
        view.send = send
        view.dismissed = { active = false }
        return view
    }

    func updateUIView(_ view: KeyCatcher, context: Context) {
        view.send = send
        view.dismissed = { active = false }
        // Asked for after layout, or a view not yet in a window can't take the keyboard.
        DispatchQueue.main.async {
            if active, !view.isFirstResponder { view.becomeFirstResponder() }
            if !active, view.isFirstResponder { view.resignFirstResponder() }
        }
    }
}

final class KeyCatcher: UIView, UIKeyInput {
    var send: ([String: Any]) -> Void = { _ in }
    var dismissed: () -> Void = {}

    // The Flip's app does its own correcting, if any: the iPhone's would type behind its back.
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .sentences
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardAppearance: UIKeyboardAppearance = .dark
    var returnKeyType: UIReturnKeyType = .go

    override var canBecomeFirstResponder: Bool { true }

    /// Always true, so Delete is sent even though nothing is held here.
    var hasText: Bool { true }

    func insertText(_ text: String) {
        if text == "\n" {
            send(RemoteWire.key("enter"))
        } else {
            send(RemoteWire.text(text))
        }
    }

    func deleteBackward() { send(RemoteWire.key("delete")) }

    override func resignFirstResponder() -> Bool {
        let done = super.resignFirstResponder()
        if done { dismissed() }
        return done
    }
}
