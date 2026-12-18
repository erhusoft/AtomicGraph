import Foundation

/// What a planned trigger does when it runs, one of an ordered list: open or dismiss a screen, go to a URL or show an
/// alert, or call a function from the map. Actions that take a target start with none until one is chosen.
enum FlowAction: Codable, Equatable, Sendable {
    /// How Open Page shows its screen.
    enum PageStyle: String, Codable, CaseIterable, Sendable {
        case push, fullScreen, overFullScreen

        var title: String {
            switch self {
            case .push: "Push"
            case .fullScreen: "Full screen"
            case .overFullScreen: "Over full screen"
            }
        }

        /// As an arrow's label: `push`, `full screen`.
        var label: String {
            switch self {
            case .push: "push"
            case .fullScreen: "full screen"
            case .overFullScreen: "over full screen"
            }
        }
    }

    /// The heights a sheet rests at.
    enum Detent: String, Codable, CaseIterable, Sendable {
        case medium, large, both

        var title: String {
            switch self {
            case .medium: "Medium"
            case .large: "Large"
            case .both: "Medium and large"
            }
        }

        var label: String {
            switch self {
            case .medium: "medium"
            case .large: "large"
            case .both: "medium + large"
            }
        }
    }

    case openPage(target: String?, style: PageStyle)
    case openSheet(target: String?, detent: Detent, grabber: Bool, swipeToDismiss: Bool)
    case popover(target: String?)
    case dismissPage
    case dismissSheet
    case goToURL(url: String)
    case showAlert(title: String)
    case callFunction(function: FlowFunctionReference?)
    case setVariable(name: String, expression: String)

    /// The type of an action, without its parameters: what the library offers and the details name.
    enum Kind: String, Codable, CaseIterable, Sendable {
        case openPage, openSheet, popover, dismissPage, dismissSheet, goToURL, showAlert, callFunction, setVariable

        var title: String {
            switch self {
            case .openPage: "Open Page"
            case .openSheet: "Open Sheet"
            case .popover: "Popover"
            case .dismissPage: "Dismiss Page"
            case .dismissSheet: "Dismiss Sheet"
            case .goToURL: "Go To URL"
            case .showAlert: "Show Alert"
            case .callFunction: "Call Function"
            case .setVariable: "Set Variable"
            }
        }

        /// An SF Symbol.
        var symbol: String {
            switch self {
            case .openPage: "arrow.right.square"
            case .openSheet: "rectangle.bottomhalf.inset.filled"
            case .popover: "bubble.middle.top"
            case .dismissPage: "arrow.uturn.left.square"
            case .dismissSheet: "chevron.down.square"
            case .goToURL: "safari"
            case .showAlert: "exclamationmark.bubble"
            case .callFunction: "function"
            case .setVariable: "equal.square"
            }
        }

        /// It shows or hides a screen.
        var isNavigation: Bool {
            switch self {
            case .openPage, .openSheet, .popover, .dismissPage, .dismissSheet: true
            case .goToURL, .showAlert, .callFunction, .setVariable: false
            }
        }

        /// It opens a screen, chosen as its target.
        var takesTarget: Bool { self == .openPage || self == .openSheet || self == .popover }

        /// A new action of this type: no target, the most common options.
        var defaultAction: FlowAction {
            switch self {
            case .openPage: .openPage(target: nil, style: .push)
            case .openSheet: .openSheet(target: nil, detent: .medium, grabber: true, swipeToDismiss: true)
            case .popover: .popover(target: nil)
            case .dismissPage: .dismissPage
            case .dismissSheet: .dismissSheet
            case .goToURL: .goToURL(url: "https://")
            case .showAlert: .showAlert(title: "Alert")
            case .callFunction: .callFunction(function: nil)
            case .setVariable: .setVariable(name: "", expression: "true")
            }
        }

        /// One sentence on what it does.
        var summary: String {
            switch self {
            case .openPage: "Shows a screen: pushed, or over the whole screen."
            case .openSheet: "Shows a screen in a sheet from the bottom."
            case .popover: "Shows a screen in a popover."
            case .dismissPage: "Goes back from this screen to the one that showed it."
            case .dismissSheet: "Closes the sheet this screen is in."
            case .goToURL: "Opens a URL."
            case .showAlert: "Shows an alert."
            case .callFunction: "Plans a call to an imported function."
            case .setVariable: "Assigns the result of an expression to a project variable."
            }
        }
    }

    var kind: Kind {
        switch self {
        case .openPage: .openPage
        case .openSheet: .openSheet
        case .popover: .popover
        case .dismissPage: .dismissPage
        case .dismissSheet: .dismissSheet
        case .goToURL: .goToURL
        case .showAlert: .showAlert
        case .callFunction: .callFunction
        case .setVariable: .setVariable
        }
    }

    var function: FlowFunctionReference? {
        if case .callFunction(let function) = self { return function }
        return nil
    }

    /// The screen it opens, once chosen.
    var target: String? {
        switch self {
        case .openPage(let target, _), .openSheet(let target, _, _, _), .popover(let target): target
        default: nil
        }
    }

    /// The same action opening `target`; an action that opens no screen stays as it is.
    func withTarget(_ target: String?) -> FlowAction {
        switch self {
        case .openPage(_, let style): .openPage(target: target, style: style)
        case let .openSheet(_, detent, grabber, swipe): .openSheet(target: target, detent: detent, grabber: grabber, swipeToDismiss: swipe)
        case .popover: .popover(target: target)
        default: self
        }
    }

    /// The small label of the arrow it draws: `push`, `sheet · medium`, `popover`, `dismiss sheet`; `nil` when it
    /// draws none.
    var styleLabel: String? {
        switch self {
        case .openPage(_, let style): style.label
        case .openSheet(_, let detent, _, _): "sheet · " + detent.label
        case .popover: "popover"
        case .dismissPage: "dismiss page"
        case .dismissSheet: "dismiss sheet"
        case .goToURL, .showAlert, .callFunction, .setVariable: nil
        }
    }

    /// Its row on a card: `Open Sheet → LoginScreen · medium`, `Show Alert · "Wrong password"`.
    func title(screenName: (String) -> String?, functions: FlowFunctionCatalog? = nil, compact: Bool = false) -> String {
        func name(_ target: String?) -> String { target.flatMap { screenName($0) } ?? "no screen" }
        switch self {
        case let .openPage(target, style): return "Open Page → \(name(target)) · \(style.label)"
        case let .openSheet(target, detent, _, _): return "Open Sheet → \(name(target)) · \(detent.label)"
        case .popover(let target): return "Popover → \(name(target))"
        case .dismissPage: return "Dismiss Page"
        case .dismissSheet: return "Dismiss Sheet"
        case .goToURL(let url): return "Go To URL · \(url)"
        case .showAlert(let title): return "Show Alert · \"\(title)\""
        case .setVariable(let name, let expression):
            return name.isEmpty ? "Set Variable · choose a variable" : "Set \(name) = \(expression)"
        case .callFunction(let function):
            let label = compact ? "Call" : Kind.callFunction.title
            guard let function else { return "\(label) · choose a function" }
            let title = function.signature.title
            switch functions?.resolve(function) {
            case .missing: return "\(label) · Function unavailable · \(title)"
            case .ambiguous: return "\(label) · Ambiguous function · \(title)"
            case .available, nil: return "\(label) · \(title)"
            }
        }
    }

    /// What an old design's link from an event of `kind` (`sheet`, `NavigationLink`…) becomes.
    static func migrating(kind: String, target: String?) -> FlowAction {
        switch kind {
        case "sheet": .openSheet(target: target, detent: .medium, grabber: true, swipeToDismiss: true)
        case "fullScreenCover": .openPage(target: target, style: .fullScreen)
        case "popover": .popover(target: target)
        default: .openPage(target: target, style: .push)
        }
    }
}
