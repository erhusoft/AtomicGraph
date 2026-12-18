import Foundation

/// Runs only the planned portion of a flow against a virtual clock and simulated return expressions.
struct FlowSimulator {
    enum Status: String { case idle, running, waiting, failed, cancelled }
    enum Input: Equatable { case none, offset(x: Double, y: Double) }
    enum Presentation: String { case page, sheet, popover }

    struct ScreenState: Equatable {
        let id: String
        let presentation: Presentation
    }

    struct Trace: Equatable {
        enum Kind { case event, action, logic, clock, error }
        let time: Double
        let message: String
        let kind: Kind
    }

    private struct Trigger {
        let id: String
        let screen: String?
        let context: Context
    }

    private struct Timer {
        let event: String
        let interval: Double
        let repeats: Bool
        var next: Double
        var tick = 1
    }

    private enum Iterations {
        case count(Int), list([FlowScalar])

        var count: Int {
            switch self {
            case .count(let value): value
            case .list(let values): values.count
            }
        }

        func value(at index: Int) -> FlowValue {
            switch self {
            case .count: .number(Double(index))
            case .list(let values): FlowValue(values[index])
            }
        }
    }

    private typealias Context = [String: FlowValue]

    private enum Work {
        case list(FlowDesign.Container, index: Int, Context)
        case iteration(FlowDesign.Container, Iterations, index: Int, Context)
        case finishAnimation(FlowDesign.Container, deadline: Double, Context)
        case completeAnimation(FlowDesign.Container, Context)
    }

    private static let operationLimit = 2_000
    private static let loopLimit = 500
    private static let pendingLimit = 128
    private static let traceLimit = 500
    private static let durationLimit = 3_600.0
    private static let clockLimit = 86_400.0
    private let design: FlowDesign
    private let flow: UserFlow
    private let steps: [FlowDesign.Container: [FlowDesign.Node]]
    private let screens: [String: UserFlow.Screen]
    private let events: [String: (screen: String, event: UserFlow.Event)]
    private let sharedStubs: [FlowFunctionReference: Set<String>]
    private var work: [Work] = []
    private var pending: [Trigger] = []
    private var timers: [Timer] = []
    private var waitingUntil: Double?
    private var ended: Status?
    private var operations = 0

    private(set) var time = 0.0
    private(set) var variables: [String: FlowValue] = [:]
    private(set) var trace: [Trace] = []
    private(set) var navigation: [ScreenState] = []
    private(set) var alert: String?
    private(set) var activeAnimations = 0

    var activeScreen: String? { navigation.last?.id }
    var screenName: String? { activeScreen.flatMap { screens[$0]?.name } }
    var availableTriggers: [UserFlow.Event] {
        activeScreen.flatMap { screens[$0]?.events.filter { $0.isPlanned || !$0.steps.isEmpty } } ?? []
    }
    var nextTimer: Double? { timers.map(\.next).min() }
    var nextChange: Double? { [waitingUntil, nextTimer].compactMap { $0 }.min() }
    var status: Status {
        if let ended { return ended }
        if let waitingUntil, waitingUntil > time { return .waiting }
        return work.isEmpty && pending.isEmpty ? .idle : .running
    }

    init(design: FlowDesign, flow: UserFlow) {
        self.design = design
        self.flow = flow
        steps = Dictionary(grouping: design.nodes, by: \.container)
        screens = Dictionary(flow.screens.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        events = Dictionary(flow.screens.flatMap { screen in screen.events.map { ($0.id, (screen.id, $0)) } },
                            uniquingKeysWith: { first, _ in first })
        var stubs: [FlowFunctionReference: Set<String>] = [:]
        for node in design.nodes {
            guard let reference = node.action?.function, let expression = node.call?.stub, !expression.isEmpty else { continue }
            let key = flow.functions.resolve(reference).choice?.reference ?? reference
            stubs[key, default: []].insert(expression)
        }
        sharedStubs = stubs
        reset()
    }

    mutating func reset(startingAt startScreen: String? = nil) {
        time = 0
        variables = [:]
        navigation = []
        trace = []
        alert = nil
        clearWork()
        ended = nil
        do {
            variables = try FlowVariable.initialValues(design.variables ?? [])
            if let start = startScreen ?? flow.startScreen ?? flow.launches.first?.to ?? flow.entryScreens.first?.id ?? flow.screens.first?.id,
               screens[start] != nil {
                navigation = [ScreenState(id: start, presentation: .page)]
                append("Start · \(name(of: start))", kind: .event)
                try enter(start)
            }
        } catch {
            fail(error)
        }
    }

    mutating func fire(_ id: String, input: Input = .none) {
        guard status != .waiting, status != .running else { return }
        guard let trigger = events[id], trigger.screen == activeScreen else {
            append("Trigger unavailable on the active screen.", kind: .error)
            return
        }
        guard trigger.event.presentation?.disabled != true else {
            append("Disabled trigger · \(trigger.event.title)", kind: .event)
            return
        }
        if trigger.event.kind == "onTimer" {
            append("Advance the virtual clock to fire this timer.", kind: .clock)
            return
        }
        do {
            let context = try triggerContext(kind: trigger.event.kind, input: input)
            ended = nil
            operations = 0
            try start(Trigger(id: id, screen: trigger.screen, context: context))
        } catch {
            fail(error)
        }
    }

    mutating func clearAlert() {
        if alert != nil { append("Dismissed simulated alert", kind: .action) }
        alert = nil
    }

    mutating func cancel() {
        clearWork()
        ended = .cancelled
        append("Simulation stopped", kind: .event)
    }

    mutating func advanceToNextWork() {
        guard let waitingUntil else { return }
        advance(by: max(0, waitingUntil - time))
    }

    mutating func advanceToNextTimer() {
        guard let next = timers.map(\.next).min() else { return }
        advance(by: max(0, next - time))
    }

    mutating func advance(by seconds: Double) {
        guard ended == nil else { return }
        guard seconds.isFinite, seconds >= 0, seconds <= Self.durationLimit, time + seconds <= Self.clockLimit else {
            fail(FlowExpressionError("Virtual clock limit exceeded."))
            return
        }
        if status == .idle { operations = 0 }
        time += seconds
        if let waitingUntil, time >= waitingUntil { self.waitingUntil = nil }
        if seconds > 0 { append("Clock advanced to \(UserFlow.seconds(time))", kind: .clock) }
        do {
            while let index = timers.indices.filter({ timers[$0].next <= time }).min(by: { timers[$0].next < timers[$1].next }) {
                let timer = timers[index]
                try enqueue(Trigger(id: timer.event, screen: activeScreen, context: ["timerTick": .number(Double(timer.tick))]))
                if timer.repeats {
                    timers[index].next += timer.interval
                    timers[index].tick += 1
                } else {
                    timers.remove(at: index)
                }
            }
        } catch {
            fail(error)
        }
    }

    mutating func step() {
        guard status == .running else { return }
        do {
            if work.isEmpty {
                try start(pending.removeFirst())
                return
            }
            let job = work.removeLast()
            try useOperation()
            switch job {
            case let .list(container, index, context):
                guard let nodes = steps[container], nodes.indices.contains(index) else { return }
                if index + 1 < nodes.count { work.append(.list(container, index: index + 1, context)) }
                try execute(nodes[index], context: context)
            case let .iteration(container, iterations, index, context):
                append("Loop · iteration \(index + 1) of \(iterations.count)", kind: .logic)
                if index + 1 < iterations.count { work.append(.iteration(container, iterations, index: index + 1, context)) }
                var local = context
                local["loopIndex"] = .number(Double(index))
                local["loopValue"] = iterations.value(at: index)
                run(container, context: local)
            case let .finishAnimation(container, deadline, context):
                work.append(.completeAnimation(container, context))
                if time < deadline { waitingUntil = deadline }
            case let .completeAnimation(container, context):
                activeAnimations -= 1
                append("Animate · On Complete", kind: .logic)
                run(container, context: context)
            }
        } catch {
            fail(error)
        }
    }

    private mutating func start(_ next: Trigger) throws {
        guard let trigger = events[next.id], next.screen == nil || activeScreen == next.screen,
              trigger.event.presentation?.disabled != true else { return }
        try useOperation()
        let input = next.context.keys.sorted().map { "\($0)=\(next.context[$0]?.description ?? "")" }.joined(separator: " · ")
        append("Trigger · \(trigger.event.title)" + (input.isEmpty ? "" : " · " + input), kind: .event)
        if !trigger.event.sourceSteps.isEmpty { append("Only the planned steps of this trigger are simulated.", kind: .event) }
        run(.init(event: next.id), context: next.context)
    }

    private mutating func execute(_ node: FlowDesign.Node, context: Context) throws {
        if node.presentation?.disabled == true {
            append("Skipped disabled step" + (node.presentation?.name.map { " · " + $0 } ?? ""), kind: .logic)
            return
        }
        let body = FlowDesign.Container(event: node.event, parent: node.id)
        do {
            switch node.content {
            case .action(let action):
                try execute(action, node: node, context: context)
            case .condition(let expression):
                guard case .boolean(let value) = try evaluate(expression, context) else {
                    throw FlowExpressionError("Condition expects a boolean value.")
                }
                append("Condition · \(value ? "Then" : "Else") · \(expression)", kind: .logic)
                run(.init(event: node.event, parent: node.id, branch: value ? .then : .otherwise), context: context)
            case .delay(let seconds):
                let interval = try node.delayExpression.map { try duration($0, context) } ?? checkedDuration(seconds)
                append("Delay · \(UserFlow.seconds(interval))", kind: .logic)
                run(body, context: context)
                if interval > 0 { waitingUntil = time + interval }
            case .loop(let expression):
                let iterations = try loop(try evaluate(expression, context))
                append("Loop · \(iterations.count) iterations", kind: .logic)
                if iterations.count > 0 { work.append(.iteration(body, iterations, index: 0, context)) }
            case .animate(let expression, let curve):
                let seconds = try duration(expression, context)
                let completion = FlowDesign.Container(event: node.event, parent: node.id, branch: .onComplete)
                activeAnimations += 1
                append("Animate · \(curve.title) · \(UserFlow.seconds(seconds))", kind: .logic)
                work.append(.finishAnimation(completion, deadline: time + seconds, context))
                run(body, context: context)
            }
        } catch {
            let label = node.presentation?.name ?? node.action?.kind.title
            throw FlowExpressionError(label.map { "\($0) · \(error.localizedDescription)" } ?? error.localizedDescription)
        }
    }

    private mutating func execute(_ action: FlowAction, node: FlowDesign.Node, context: Context) throws {
        switch action {
        case .openPage(let target, let style):
            try open(target, as: .page, label: style.title)
        case .openSheet(let target, let detent, _, _):
            try open(target, as: .sheet, label: detent.title)
        case .popover(let target):
            try open(target, as: .popover, label: "Popover")
        case .dismissPage:
            try dismiss([.page])
        case .dismissSheet:
            try dismiss([.sheet, .popover])
        case .goToURL(let url):
            append("Simulated URL · \(url)", kind: .action)
        case .showAlert(let title):
            alert = title
            append("Simulated alert · \(title)", kind: .action)
        case .setVariable(let name, let expression):
            try setVariable(name, to: evaluate(expression, context))
        case .callFunction(let reference):
            guard let reference else { throw FlowExpressionError("Choose a function first.") }
            try call(reference, settings: node.call ?? .init(), context: context)
        }
    }

    private mutating func call(_ reference: FlowFunctionReference, settings: FlowCallSettings, context: Context) throws {
        let signature = reference.signature
        let expressions = settings.arguments ?? []
        guard expressions.count == signature.inputs.count else {
            throw FlowExpressionError("Configure all \(signature.inputs.count) arguments for \(signature.qualifiedName).")
        }
        let arguments = try expressions.map { try evaluate($0, context) }
        var local = context
        for (index, value) in arguments.enumerated() { local["arg\(index + 1)"] = value }
        let resolved = flow.functions.resolve(reference)
        let key = resolved.choice?.reference ?? reference
        let defaults = sharedStubs[key] ?? []
        let stub: String
        if let explicit = settings.stub, !explicit.isEmpty {
            stub = explicit
        } else if defaults.count == 1, let shared = defaults.first {
            stub = shared
        } else if defaults.count > 1 {
            throw FlowExpressionError("Multiple simulated returns exist for \(signature.qualifiedName). Set one for this call.")
        } else {
            throw FlowExpressionError("Configure a simulated return for \(signature.qualifiedName). Use null for a void return.")
        }
        let result = try evaluate(stub, local)
        let printedArguments = arguments.map { String($0.description.prefix(128)) }.joined(separator: ", ")
        append("Simulated call · \(signature.qualifiedName)(\(printedArguments)) → \(result)", kind: .action)
        if resolved.choice == nil {
            append("Using the saved simulated return for a function unavailable in this map.", kind: .event)
        }
        if let variable = settings.resultVariable { try setVariable(variable, to: result) }
    }

    private func evaluate(_ expression: String, _ context: Context) throws -> FlowValue {
        try FlowExpression.evaluate(expression, variables: variables.merging(context, uniquingKeysWith: { _, local in local }))
    }

    private mutating func setVariable(_ name: String, to value: FlowValue) throws {
        guard variables[name] != nil else {
            throw FlowExpressionError(name.isEmpty ? "Choose a project variable." : "Unknown project variable “\(name)”.")
        }
        variables[name] = value
        append("Set \(name) = \(value)", kind: .action)
    }

    private func duration(_ expression: String, _ context: Context) throws -> Double {
        guard case .number(let value) = try evaluate(expression, context) else {
            throw FlowExpressionError("Duration expects a number in seconds.")
        }
        return try checkedDuration(value)
    }

    private func checkedDuration(_ value: Double) throws -> Double {
        guard value.isFinite, value >= 0, value <= Self.durationLimit else {
            throw FlowExpressionError("Duration must be between 0 and 3,600 seconds.")
        }
        return value
    }

    private func loop(_ value: FlowValue) throws -> Iterations {
        switch value {
        case .array(let items) where items.count <= Self.loopLimit: return .list(items)
        case .number(let count) where count >= 0 && count <= Double(Self.loopLimit) && count.rounded() == count:
            return .count(Int(count))
        default: throw FlowExpressionError("Loop expects a list or a whole count of 0–\(Self.loopLimit) iterations.")
        }
    }

    private func triggerContext(kind: String, input: Input) throws -> Context {
        guard kind == "onDrag" || kind == "onScroll" else { return [:] }
        guard case let .offset(x, y) = input, x.isFinite, y.isFinite else {
            throw FlowExpressionError("Enter two numeric gesture displacements.")
        }
        let prefix = kind == "onDrag" ? "drag" : "scroll"
        return [prefix + "X": .number(x), prefix + "Y": .number(y)]
    }

    private mutating func open(_ id: String?, as presentation: Presentation, label: String) throws {
        guard let id, screens[id] != nil else { throw FlowExpressionError("Choose a screen available in this flow.") }
        if let current = activeScreen { try leave(current) }
        navigation.append(.init(id: id, presentation: presentation))
        append("Open \(name(of: id)) · \(label)", kind: .action)
        try enter(id)
    }

    private mutating func dismiss(_ allowed: Set<Presentation>) throws {
        let layer = allowed.contains(.page)
            ? navigation.indices.last.flatMap { navigation[$0].presentation == .page ? $0 : nil }
            : navigation.lastIndex(where: { allowed.contains($0.presentation) })
        guard let layer, layer > 0, let activeScreen else {
            append("No matching presentation to dismiss", kind: .action)
            return
        }
        try leave(activeScreen)
        navigation.removeSubrange(layer...)
        if let screen = self.activeScreen {
            append("Return to \(name(of: screen))", kind: .action)
            try enter(screen)
        }
    }

    private mutating func leave(_ screen: String) throws {
        for event in screens[screen]?.events ?? [] where event.kind == "onDisappear" && !event.steps.isEmpty {
            try enqueue(Trigger(id: event.id, screen: nil, context: [:]))
        }
    }

    private mutating func enter(_ screen: String) throws {
        timers = []
        for event in screens[screen]?.events ?? [] where event.presentation?.disabled != true {
            switch event.kind {
            case "onAppear", "task":
                if !event.steps.isEmpty { try enqueue(Trigger(id: event.id, screen: screen, context: [:])) }
            case "onTimer":
                let settings = event.input ?? .init()
                guard settings.interval.isFinite, settings.interval >= 0.01, settings.interval <= Self.durationLimit else {
                    append("Invalid timer interval · \(event.title)", kind: .error)
                    continue
                }
                timers.append(Timer(event: event.id, interval: settings.interval, repeats: settings.repeats,
                                    next: time + settings.interval))
            default:
                break
            }
        }
    }

    func name(of id: String) -> String { screens[id]?.name ?? id }

    private mutating func run(_ container: FlowDesign.Container, context: Context) {
        if steps[container]?.isEmpty == false { work.append(.list(container, index: 0, context)) }
    }

    private mutating func enqueue(_ trigger: Trigger) throws {
        guard pending.count < Self.pendingLimit else { throw FlowExpressionError("Too many pending triggers. Advance the clock in smaller increments.") }
        pending.append(trigger)
    }

    private mutating func useOperation() throws {
        operations += 1
        guard operations <= Self.operationLimit else {
            throw FlowExpressionError("Simulation stopped at its \(Self.operationLimit)-step limit.")
        }
    }

    private mutating func append(_ message: String, kind: Trace.Kind) {
        if trace.count == Self.traceLimit { trace.removeFirst() }
        trace.append(Trace(time: time, message: String(message.prefix(650)), kind: kind))
    }

    private mutating func clearWork() {
        work = []
        pending = []
        timers = []
        waitingUntil = nil
        activeAnimations = 0
        operations = 0
    }

    private mutating func fail(_ error: Error) {
        clearWork()
        ended = .failed
        append(error.localizedDescription, kind: .error)
    }
}
