import ShioriCore
import SwiftUI
import UIKit

/// A hardware keyboard shortcut of the reader, in paged and Webtoon mode alike.
enum ReaderKeyCommand: Equatable {
    case leftArrow, rightArrow, nextPage, previousPage, escape, bookmark

    /// `+1` / `-1` in reading order, `nil` for commands that do not turn pages. Arrows follow the page layout.
    func pageDelta(direction: ReadingDirection) -> Int? {
        switch self {
            case .leftArrow: direction == .rtl ? 1 : -1
            case .rightArrow: direction == .rtl ? -1 : 1
            case .nextPage: 1
            case .previousPage: -1
            case .escape, .bookmark: nil
        }
    }
}

/// Invisible first responder that turns key presses into `ReaderKeyCommand`s. Disable it while a sheet is up.
struct ReaderKeyboardBridge: UIViewRepresentable {
    var isEnabled = true
    /// A change takes the keyboard back from a chapter whose text was selected.
    var focusToken = false
    let onCommand: (ReaderKeyCommand) -> Void

    func makeUIView(context: Context) -> ReaderKeyCommandView {
        let view = ReaderKeyCommandView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ReaderKeyCommandView, context: Context) {
        view.onCommand = onCommand
        view.isEnabled = isEnabled
        view.focusToken = focusToken
    }
}

final class ReaderKeyCommandView: UIView {
    var onCommand: ((ReaderKeyCommand) -> Void)?
    var isEnabled = true {
        didSet {
            if isEnabled != oldValue {
                updateFirstResponder()
            }
        }
    }

    var focusToken = false {
        didSet {
            if focusToken != oldValue {
                updateFirstResponder()
            }
        }
    }

    override var canBecomeFirstResponder: Bool {
        isEnabled
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateFirstResponder()
    }

    /// Deferred: the responder chain cannot change in the middle of a SwiftUI update or a dismissal.
    private func updateFirstResponder() {
        DispatchQueue.main.async { [weak self] in
            guard let self, window != nil else { return }
            if isEnabled {
                if !isFirstResponder {
                    becomeFirstResponder()
                }
            } else if isFirstResponder {
                resignFirstResponder()
            }
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        guard isEnabled else { return [] }
        let inputs: [(String, UIKeyModifierFlags)] = [
            (UIKeyCommand.inputLeftArrow, []), (UIKeyCommand.inputRightArrow, []), (" ", []), (" ", .shift),
            (UIKeyCommand.inputEscape, []), ("d", .command), ("b", []),
        ]
        return inputs.map { input, modifiers in
            let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: #selector(handle(_:)))
            // Otherwise the focus system takes arrows and space.
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    @objc private func handle(_ command: UIKeyCommand) {
        // A definition has no Close shortcut of its own, and the page below must not move meanwhile.
        if let definition = TextLookUpInteraction.presentedDefinition {
            if command.input == UIKeyCommand.inputEscape {
                definition.dismiss(animated: true)
            }
            return
        }
        guard let input = command.input,
              let mapped = Self.command(input: input, modifiers: command.modifierFlags) else { return }
        onCommand?(mapped)
    }

    static func command(input: String, modifiers: UIKeyModifierFlags) -> ReaderKeyCommand? {
        switch input {
            case UIKeyCommand.inputLeftArrow: .leftArrow
            case UIKeyCommand.inputRightArrow: .rightArrow
            case " ": modifiers.contains(.shift) ? .previousPage : .nextPage
            case UIKeyCommand.inputEscape: .escape
            case "b": .bookmark
            case "d" where modifiers.contains(.command): .bookmark
            default: nil
        }
    }
}
