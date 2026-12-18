import Foundation

/// The task list an agent keeps while it works: one line on what it's about to do, and its steps.
///
/// It's read from the calls that maintain it, which reach Perch like any other tool call: the
/// Claude app's `update_plan` and `wrap_up`, and Claude Code's own `TodoWrite`.
struct AgentPlan: Equatable {
    enum StepState: String {
        case pending
        case inProgress = "in_progress"
        case completed
    }

    struct Step: Equatable {
        var text: String
        var state: StepState
    }

    /// "I'll find the bug first, then…", when the agent wrote one.
    var intro: String?
    var steps: [Step]

    /// What's left: the step it's on, then the ones after it.
    var remaining: [Step] {
        steps.filter { $0.state == .inProgress } + steps.filter { $0.state == .pending }
    }

    /// Whether `tool` only keeps the plan, so it says nothing about what the agent is doing.
    static func isPlanTool(_ tool: String) -> Bool {
        tool == "TodoWrite" || isUpdate(tool) || isWrapUp(tool)
    }

    private static func isUpdate(_ tool: String) -> Bool { tool.hasPrefix("mcp__") && tool.hasSuffix("__update_plan") }
    static func isWrapUp(_ tool: String) -> Bool { tool.hasPrefix("mcp__") && tool.hasSuffix("__wrap_up") }

    /// `plan` after a call to one of the plan tools.
    static func updating(_ plan: AgentPlan?, tool: String, input: [String: Any]) -> AgentPlan? {
        if isWrapUp(tool) { return nil }
        if tool == "TodoWrite" {
            let steps = steps(in: input["todos"])
            return steps.isEmpty ? nil : AgentPlan(intro: plan?.intro, steps: steps)
        }

        if input["items"] != nil {
            let intro = (input["intro"] as? String).map(singleLine).flatMap { $0.isEmpty ? nil : $0 }
            return AgentPlan(intro: intro ?? plan?.intro, steps: steps(in: input["items"]))
        }
        guard var plan else { return nil }
        if input["advance"] as? Bool == true {
            for index in plan.steps.indices where plan.steps[index].state == .inProgress {
                plan.steps[index].state = .completed
            }
            if let next = plan.steps.firstIndex(where: { $0.state == .pending }) {
                plan.steps[next].state = .inProgress
            }
        }
        // Counted from 1.
        for number in input["done"] as? [Int] ?? [] where plan.steps.indices.contains(number - 1) {
            plan.steps[number - 1].state = .completed
        }
        if let number = input["start"] as? Int, plan.steps.indices.contains(number - 1) {
            plan.steps[number - 1].state = .inProgress
        }
        return plan
    }

    private static func steps(in value: Any?) -> [Step] {
        (value as? [[String: Any]] ?? []).compactMap { item in
            guard let text = item["content"] as? String, !text.isEmpty else { return nil }
            return Step(text: singleLine(text), state: (item["status"] as? String).flatMap(StepState.init) ?? .pending)
        }
    }

    private static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
