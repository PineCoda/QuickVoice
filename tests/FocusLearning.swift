import Foundation

private func boundedFixture(_ field: NSString, _ key: CFString, _ input: AXValue, _ out: inout CFTypeRef?) -> AXError {
    var range = CFRange()
    precondition(AXValueGetValue(input, .cfRange, &range))
    let data = attributes.withLock { state in
        state.reads += 1
        return state
    }
    precondition(field == "field" && data.front && !data.hidden)
    precondition(range.location == 2 && range.length == data.slice.utf16.count, "read outside the inserted span")
    if key as String == "AXStringForRange" {
        if data.scenario == "document" { return .parameterizedAttributeUnsupported }
        if data.negative == "missingSlice" { return .cannotComplete }
        out = data.slice as NSString
    } else {
        precondition(data.scenario == "document" && key as String == "AXAttributedStringForRange")
        out = NSAttributedString(string: data.slice)
    }
    return .success
}

extension FocusFixture {
    static func learnableFields() async {
        let original = "叶家军，叶家军，叶家军。益菌，益菌，益菌"
        let edited = "岳家军，岳家军，岳家军。义军，义军，义军"
        let first = TermEdit(source: "叶家军", target: "岳家军")
        let second = TermEdit(source: "益菌", target: "义军")
        func open(_ scenario: String, policy: InputPolicy = .standard) async -> InsertedRange {
            attributes.withLock { state in
                state = FieldState(scenario: scenario, pos: 2, count: 5)
                if scenario == "plural" { state.plural = true }
            }
            let reader = InsertedRange(42, policy: policy)
            let ready = await reader.arm()
            let result = await reader.destination()
            precondition(ready && result.verified, scenario)
            attributes.withLock {
                $0.slice = original
                $0.pos = 2
                $0.length = 3
                $0.count = 5 + original.utf16.count
            }
            return reader
        }
        let scenarios = [
            "search", "plural", "singleOnly", "textOnly", "wrapWeb", "wrapSearch", "windowChain",
            "nested", "document", "webEdit", "selectionWritable",
        ]
        for scenario in scenarios {
            let reader = await open(scenario, policy: scenario == "webEdit" ? .safari : .standard)
            let early = await reader.check(original)
            precondition(early == .selecting, scenario)
            attributes.withLock {
                $0.slice = edited
                $0.pos = 2 + edited.utf16.count
                $0.length = 0
            }
            let sample = await reader.check(original)
            guard case .edit(let changes, let cursor) = sample else { preconditionFailure(scenario) }
            var window = LearningWindow()
            window.observe(changes, cursor: cursor, at: .zero)
            let ready = window.ready(at: .seconds(2))
            precondition(ready == [first, first, first, second, second, second], scenario)
            let commit = await reader.commit(ready) { nil }
            guard case .saved(.promoted, let progress) = commit else { preconditionFailure(scenario) }
            let db = PersonalLexicon.shared
            precondition(progress.promoted == 2 && db.reload() && Set(db.active) == Set([first, second]))
            precondition(db.remove(first) && db.remove(second))
        }
        print(
            "PASS", scenarios.count, "synthetic field shapes from arm to exact local slices, six edits and disk reload")
        let failures = [
            "disabled", "explicitReadOnly", "hidden", "window", "blur", "protected", "foreign", "switchBack",
            "front", "multiple", "out", "different", "rootProtected", "rootReadonly", "rootWindow", "rootDisabled",
        ]
        for failure in failures {
            let reader = await open(failure.hasPrefix("root") ? "wrapWeb" : "search")
            let selection = await reader.check(original)
            precondition(selection == .selecting)
            let reads = attributes.withLock { state in
                state.negative = failure
                state.length = 0
                state.pos = 2 + edited.utf16.count
                state.slice = edited
                switch failure {
                case "protected": state.hidden = true
                case "front": state.front = false
                case "multiple": state.ranges = 2
                case "out": state.pos = 1
                case "different": state.field = "other"
                default: break
                }
                return state.reads
            }
            let stopped = await reader.check(original)
            guard case .stop = stopped else { preconditionFailure(failure) }
            precondition(attributes.withLock { $0.reads == reads }, failure)
        }
        for item in ["selectableOnly", "noReplacement"] {
            attributes.withLock { $0 = FieldState(scenario: item) }
            let reader = InsertedRange(42)
            let result = await reader.arm()
            precondition(!result && attributes.withLock { $0.reads == 0 })
        }
        print(
            "PASS", failures.count, "focus, wrapper and range vetoes plus two non-editable controls without a text read"
        )
    }
}
