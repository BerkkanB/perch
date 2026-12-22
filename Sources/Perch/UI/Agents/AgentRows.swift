import AppKit
import SwiftUI

private typealias Layout = NotchModel.List

extension AgentSession.State {
    /// Blue while working, orange while it needs you, green when done, cyan while only its
    /// background work goes on.
    var color: Color {
        switch self {
        case .background: Color.cyan
        case .working: Color.blue
        case .waiting: Palette.stayAwake
        case .done: Palette.good
        case .idle: Color.white.opacity(0.3)
        }
    }
}

/// The coding agent sessions: the most important one written out, the rest one line each.
struct AgentSessionList: View {
    @Environment(AppModel.self) private var app
    @Environment(\.agentListWidth) private var listWidth

    var body: some View {
        let (sessions, hidden) = app.agents.listedSessions()
        let names = app.agents.displayNames

        if let first = sessions.first {
            VStack(spacing: Layout.rowSpacing) {
                AgentSessionCard(session: first, name: names[first.id] ?? first.project)
                    .frame(height: Layout.sessionCardHeight(for: first, listWidth: listWidth), alignment: .top)

                ForEach(sessions.dropFirst()) { session in
                    AgentSessionRow(session: session, name: names[session.id] ?? session.project)
                        .frame(height: Layout.rowHeight)
                }

                if hidden > 0 || app.agents.showsAllSessions {
                    MoreSessionsRow(hidden: hidden)
                        .frame(height: Layout.moreRowHeight)
                }
            }
        }
    }
}

/// "+5 more ⌄": lists the rest, the older ones at rest; "Show less ⌃" folds them again.
private struct MoreSessionsRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.agentsInteractive) private var isInteractive
    let hidden: Int

    @State private var isHovered = false

    var body: some View {
        let showsAll = app.agents.showsAllSessions

        Button {
            withAnimation(Motion.hover) { app.agents.showsAllSessions.toggle() }
        } label: {
            HStack(spacing: 5) {
                Text(!showsAll ? "+\(hidden) more" : hidden > 0 ? "Show less (\(hidden) older not shown)" : "Show less")
                Image(systemName: showsAll ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
            .font(Ink.body)
            .foregroundStyle(isHovered ? Ink.primary : Ink.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.leading, Layout.rowInset + Layout.cardIndent)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(isInteractive)
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .help("Sessions at rest for over an hour, or that didn't fit")
    }
}

/// A session written out: project, your last prompt, what it's doing in its state color, and
/// Allow / Deny when it needs approval (or Claude's questions). Clicking it lists its agents and
/// steps under the readings.
struct AgentSessionCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.agentsInteractive) private var isInteractive
    let session: AgentSession
    let name: String

    private static let lineSpacing: CGFloat = 3

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: Self.lineSpacing) {
            HStack(spacing: Layout.cardIndent - AgentCharacter.size.width) {
                AgentMark(.manager(session.state), size: .card)
                    .frame(height: 22)
                MarqueeText(name, color: Ink.primary, size: 16)
                Spacer(minLength: 8)
                SessionMeta(session: session)
                    .fixedSize()
                OpenInAppButton(session: session)
            }

            Group {
                HStack(spacing: 4) {
                    // On its own, so the prompt scrolls the way its own language reads.
                    if session.lastPrompt != nil {
                        Text("You:").font(Ink.body).foregroundStyle(Ink.secondary).fixedSize()
                    }
                    MarqueeText(session.lastPrompt ?? "No prompt yet", color: Ink.secondary, size: 13)
                }
                MarqueeText(
                    session.statusText,
                    color: session.state == .idle ? Ink.secondary : session.state.color,
                    size: 13
                )
            }
            .padding(.leading, Layout.cardIndent)

            if let approval = session.approval {
                ApprovalBox(session: session, approval: approval)
                    .id(approval.id)
                    .padding(.leading, Layout.cardIndent)
                    .padding(.top, 8 - Self.lineSpacing)
                    .transition(.opacity)
            } else if let question = session.openQuestion {
                TurnQuestionBox(session: session, question: question)
                    .padding(.leading, Layout.cardIndent)
                    .padding(.top, 8 - Self.lineSpacing)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, Layout.rowInset)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(SessionBackground(state: session.state, fill: rowFill, cornerRadius: 14))
        .contentShape(Rectangle())
        .onTapGesture { app.sessionClicked(session) }
        .allowsHitTesting(isInteractive || session.approval != nil)
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .animation(.easeInOut(duration: 0.2), value: session.state)
        .help(session.state == .waiting ? "Answer in \(session.terminal?.appName ?? "its terminal")" : "Show its agents and steps")
    }

    private var rowFill: Color {
        isHovered || app.agents.selectedSessionID == session.id ? Ink.hover : .clear
    }
}

/// A worker at its laptop for each running subagent, and a terminal for each background script:
/// up to three in all, then "+2".
struct WorkerRow: View {
    let count: Int
    var scripts = 0
    var scale: CGFloat = 1

    private static let most = 3

    var body: some View {
        // A script always shows, even beside many workers.
        let terminals = min(scripts, max(Self.most - count, 1))
        let workers = min(count, Self.most - terminals)
        let hidden = count + scripts - workers - terminals

        HStack(spacing: 3 * scale) {
            ForEach(0..<workers, id: \.self) { _ in CharacterView(.worker, scale: scale) }
            ForEach(0..<terminals, id: \.self) { _ in CharacterView(.terminal, scale: scale) }
            if hidden > 0 {
                Text("+\(hidden)")
                    .font(.system(size: scale > 1 ? 15 : 11, weight: .semibold))
                    .foregroundStyle(Ink.secondary)
                    .fixedSize()
            }
        }
    }
}

/// One line per other session: its status mark, the name, what it's doing now, age.
struct AgentSessionRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.agentsInteractive) private var isInteractive
    let session: AgentSession
    let name: String

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: Layout.cardIndent - AgentCharacter.size.width) {
            AgentMark(.manager(session.state), size: .row)
            MarqueeText(name, color: Color.white.opacity(0.88), size: 15)
            Spacer(minLength: 8)
            GlanceLabel(session: session)
            // The button takes the age's place under the pointer.
            AgeText(since: session.ageFrom)
                .fixedSize()
                .opacity(isHovered && isInteractive ? 0 : 1)
                .overlay(alignment: .trailing) {
                    if isHovered { OpenInAppButton(session: session) }
                }
        }
        .padding(.horizontal, Layout.rowInset)
        .frame(maxHeight: .infinity)
        .background(SessionBackground(
            state: session.state, fill: isHovered || app.agents.selectedSessionID == session.id ? Ink.hover : .clear, cornerRadius: 12
        ))
        .contentShape(Rectangle())
        .onTapGesture { app.sessionClicked(session) }
        .allowsHitTesting(isInteractive)
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .help(session.statusText)
        .accessibilityAction(named: "Open in \(session.terminal?.appName ?? "its terminal")") { app.openInApp(session) }
    }
}

/// What's behind a session: lighter under the pointer, and if you turned it on, a faint glow around
/// it in its state color, a little stronger when it needs you. None at rest, nor in StandBy.
private struct SessionBackground: View {
    @Environment(AppModel.self) private var app
    let state: AgentSession.State
    let fill: Color
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let glows = app.prefs.sessionGlow && !app.isStandByShown

        ZStack {
            if glows, state != .idle {
                shape.fill(.black).shadow(color: state.color.opacity(strength), radius: 4)
            }
            shape.fill(fill)
        }
        // Room for the glow between neighboring rows.
        .padding(glows ? 3 : 0)
        .animation(.easeInOut(duration: 0.2), value: state)
    }

    private var strength: Double {
        switch state {
        case .waiting: 0.6
        case .working, .background: 0.45
        case .done, .idle: 0.25
        }
    }
}

/// "↗": opens the session in its app, whatever a click on the rest of its row does.
private struct OpenInAppButton: View {
    @Environment(AppModel.self) private var app
    @Environment(\.agentsInteractive) private var isInteractive
    let session: AgentSession

    @State private var isHovered = false

    var body: some View {
        if isInteractive {
            let label = "Open in \(session.terminal?.appName ?? "its terminal")"
            Button {
                app.openInApp(session)
            } label: {
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(isHovered ? Ink.primary : Ink.secondary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(isHovered ? Ink.chipSelected : Ink.chip))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .animation(Motion.hover, value: isHovered)
            .help(label)
            .accessibilityLabel(label)
        }
    }
}

/// "[auth-service] 27m". The button beside it says which app the session is in.
private struct SessionMeta: View {
    let session: AgentSession

    var body: some View {
        HStack(spacing: 6) {
            // A title doesn't say where it works; without one, the name is the project already.
            if session.title != nil { TagChip(text: session.project) }
            AgeText(since: session.ageFrom)
        }
    }
}

private extension AgentSession {
    /// How long it has been going, or once at rest, how long ago you used it.
    var ageFrom: Date { AgentCenter.isAtRest(self) ? updatedAt : startedAt }
}

/// "✎ middleware.ts" in the session's state color: what it's doing right now.
struct GlanceLabel: View {
    let session: AgentSession

    var body: some View {
        let glance = session.badgeGlance
        let color = session.state == .idle || session.state == .done ? Ink.secondary : session.state.color
        HStack(spacing: 5) {
            if let symbol = glance.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            MarqueeText(glance.text, color: color, size: 13)
        }
        .foregroundStyle(color)
        .contentTransition(.opacity)
        .animation(.easeOut(duration: 0.2), value: glance)
    }
}

/// How long ago something was: "now", "27m", "1h".
struct AgeText: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let age = context.date.timeIntervalSince(since)
            Text(age < 60 ? "now" : DurationFormat.tight(age))
                .font(Ink.body)
                .foregroundStyle(Ink.tertiary)
                .frame(minWidth: 30, alignment: .trailing)
        }
    }
}

extension EnvironmentValues {
    /// The notch opened for a request, so the shortcuts for its buttons work.
    @Entry var takesApprovalShortcuts = false
}

/// What the agent wants to run, with Allow and Deny, or Claude's questions with Submit.
/// "Answer in Ghostty" (or whichever app the agent runs in) leaves it to the agent's own prompt,
/// to type your own answer, say, and brings that app forward.
private struct ApprovalBox: View {
    @Environment(AppModel.self) private var app
    @Environment(\.agentsInteractive) private var isInteractive
    @Environment(\.agentListWidth) private var listWidth
    @Environment(\.takesApprovalShortcuts) private var takesShortcuts
    let session: AgentSession
    let approval: PendingApproval

    /// What to do instead of the tool call.
    @State private var reply = ""
    /// It has been up long enough to be what you meant to answer.
    @State private var takesAnswers = false

    var body: some View {
        let width = Layout.approvalWidth(listWidth: listWidth)

        VStack(alignment: .leading, spacing: 8) {
            if approval.questions.isEmpty {
                ToolRequest(approval: approval, width: width)
                AnswerField(prompt: "Or tell Claude what to do instead…", text: $reply) {
                    if !trimmedReply.isEmpty { decide(allow: false, reply: trimmedReply) }
                }
                .disabled(!isInteractive)
            } else {
                QuestionPages(approval: approval, width: width, onReturn: goOn)
                    .disabled(!isInteractive)
            }

            if !isInteractive {
                Text("Close StandBy to answer")
                    .font(Ink.body)
                    .foregroundStyle(Ink.secondary)
                    .frame(height: Layout.approvalButtonsHeight)
            } else {
                HStack(spacing: 8) {
                    AnswerInAppLink(terminal: session.terminal) { app.agents.answerInApp(session.id) }
                    Spacer(minLength: 0)
                    if !approval.isPutOff {
                        ApprovalButton(title: "Later", isProminent: false) {
                            if takesAnswers { app.agents.answerLater(session.id, request: approval.id) }
                        }
                        .help("Close the notch. The request waits in this list.")
                    }
                    if approval.questions.isEmpty {
                        if trimmedReply.isEmpty {
                            ApprovalButton(title: "Deny", isProminent: false) { decide(allow: false) }
                            ApprovalButton(title: "Allow", isProminent: true) { decide(allow: true) }
                        } else {
                            // With a reply typed, allowing would drop it.
                            ApprovalButton(title: "Deny and Send", isProminent: true) { decide(allow: false, reply: trimmedReply) }
                        }
                    } else {
                        ApprovalButton(title: "Skip", isProminent: false) { decide(allow: false) }
                        ApprovalButton(title: nextPage == nil ? "Submit" : "Next", isProminent: true, isEnabled: isAnswered, action: goOn)
                    }
                }
                .frame(height: Layout.approvalButtonsHeight)
            }
        }
        // Clicks between the options shouldn't fall through to the card and switch apps.
        .contentShape(Rectangle())
        .onTapGesture {}
        .task {
            try? await Task.sleep(for: Self.answerDelay)
            if !Task.isCancelled { takesAnswers = true }
        }
        .task(id: usesShortcuts) {
            guard usesShortcuts else { return app.stopApprovalShortcuts(for: approval) }
            try? await Task.sleep(for: Self.answerDelay)
            if !Task.isCancelled { app.startApprovalShortcuts(for: approval, of: session.id) }
        }
        .onDisappear { app.stopApprovalShortcuts(for: approval) }
    }

    /// A key or a click already on its way down when the request came up must not answer it unread:
    /// the second of a double click, say, on the request that was here before.
    private static let answerDelay: Duration = .milliseconds(500)

    private func decide(allow: Bool, reply: String? = nil) {
        if takesAnswers { app.agents.decide(session.id, request: approval.id, allow: allow, reply: reply) }
    }

    /// Not once something is typed, which a shortcut would drop.
    private var usesShortcuts: Bool {
        takesShortcuts && isInteractive && trimmedReply.isEmpty && approval.draft.typed.values.allSatisfy(\.isEmpty)
    }

    private var trimmedReply: String { reply.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Another question still without an answer; with none, the button sends them all.
    private var nextPage: Int? { approval.draft.nextPage(of: approval.questions) }

    /// The question on screen has an answer.
    private var isAnswered: Bool {
        approval.questions.indices.contains(approval.draft.page)
            && approval.draft.isAnswered(approval.questions[approval.draft.page])
    }

    private func goOn() {
        guard isAnswered, takesAnswers else { return }
        if let nextPage {
            withAnimation(Motion.selection) { app.agents.changeDraft(of: approval) { $0.page = nextPage } }
        } else {
            app.agents.answer(session.id, request: approval.id, selections: approval.draft.selections, typed: approval.draft.typed)
        }
    }
}

/// The question a turn ended with: what was done, the question, and the answers Claude suggests.
/// It's answered in the app, where a click sends one.
private struct TurnQuestionBox: View {
    @Environment(AppModel.self) private var app
    @Environment(\.agentsInteractive) private var isInteractive
    let session: AgentSession
    let question: TurnQuestion

    var body: some View {
        VStack(alignment: .leading, spacing: ApprovalStyle.turnGap) {
            if let recap = question.recap {
                Text(recap)
                    .font(.system(size: ApprovalStyle.descriptionSize))
                    .foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(question.question)
                .font(.system(size: ApprovalStyle.questionSize, weight: .medium))
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                MarqueeText(question.options.joined(separator: "   ·   "), color: Ink.secondary, size: 12.5)
                Spacer(minLength: 0)
                if isInteractive {
                    Group {
                        ApprovalButton(title: "Dismiss", isProminent: false) { app.agents.dismissQuestion(of: session.id) }
                        ApprovalButton(title: "Answer in \(session.terminal?.appName ?? "its app")", isProminent: true) {
                            app.openInApp(session)
                        }
                    }
                    .fixedSize()
                }
            }
            .frame(height: Layout.approvalButtonsHeight)
        }
        .contentShape(Rectangle())
        .onTapGesture {}
    }
}

/// A line to type an answer in. Return sends it.
private struct AnswerField: View {
    let prompt: String
    @Binding var text: String
    let onSubmit: () -> Void

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Ink.tertiary))
            .textFieldStyle(.plain)
            .font(.system(size: ApprovalStyle.labelSize))
            .foregroundStyle(Ink.primary)
            .onSubmit(onSubmit)
            .padding(.horizontal, ApprovalStyle.optionPadding.width)
            .frame(height: ApprovalStyle.fieldHeight)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
            .accessibilityLabel(prompt)
    }
}

/// The tool and its command, file or plan in full, scrolling when it's long.
private struct ToolRequest: View {
    let approval: PendingApproval
    let width: CGFloat

    var body: some View {
        let detail = Layout.detailHeight(approval.detail, width: width)

        VStack(alignment: .leading, spacing: ApprovalStyle.detailGap) {
            HStack(spacing: 8) {
                Text(approval.tool)
                    .font(.system(size: ApprovalStyle.codeSize, weight: .bold, design: .monospaced))
                    .foregroundStyle(Palette.stayAwake)
                if let summary = approval.summary {
                    Text(summary)
                        .font(.system(size: ApprovalStyle.codeSize))
                        .foregroundStyle(Ink.secondary)
                        .lineLimit(1)
                }
            }
            .frame(height: ApprovalStyle.toolLineHeight)

            if !approval.detail.isEmpty {
                FadingScroll(isOverflowing: detail.isOverflowing) {
                    Text(approval.detail)
                        .font(.system(size: ApprovalStyle.codeSize, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: detail.visible)
            }
        }
        .padding(ApprovalStyle.boxPadding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}

/// Claude's questions, one to a page like in Claude Code's own prompt, with a tab for each when
/// there are several. Every page is as tall as the tallest, so the buttons under it stay put.
private struct QuestionPages: View {
    @Environment(AppModel.self) private var app
    let approval: PendingApproval
    let width: CGFloat
    let onReturn: () -> Void

    @State private var turning: Task<Void, Never>?

    /// Long enough to see your pick before the page turns.
    private static let pause: Duration = .milliseconds(280)

    var body: some View {
        let questions = approval.questions
        let page = min(approval.draft.page, questions.count - 1)
        let question = questions[page]

        VStack(alignment: .leading, spacing: ApprovalStyle.tabsGap) {
            if questions.count > 1 {
                HStack(spacing: 6) {
                    ForEach(questions.indices, id: \.self) { index in
                        QuestionTab(
                            title: questions[index].header.isEmpty ? "Question \(index + 1)" : questions[index].header,
                            isShown: index == page,
                            isAnswered: approval.draft.isAnswered(questions[index])
                        ) {
                            turning?.cancel()
                            turn(to: index)
                        }
                    }
                }
                .frame(height: ApprovalStyle.tabsHeight)
            }

            FadingScroll(isOverflowing: Layout.questionHeight(question, width: width) > ApprovalStyle.maxQuestionHeight) {
                QuestionView(
                    question: question,
                    place: questions.count > 1 ? "\(page + 1) of \(questions.count)" : nil,
                    selected: approval.draft.selections[question.question] ?? [],
                    typed: Binding(
                        get: { approval.draft.typed[question.question] ?? "" },
                        set: { text in app.agents.changeDraft(of: approval) { $0.type(text, for: question) } }
                    ),
                    onPick: { pick($0, for: question) },
                    onReturn: onReturn
                )
            }
            .id(page)
            .transition(.opacity)
            .frame(height: Layout.pageHeight(questions, width: width), alignment: .top)
        }
        .onDisappear { turning?.cancel() }
    }

    private func turn(to page: Int) {
        withAnimation(Motion.selection) { app.agents.changeDraft(of: approval) { $0.page = page } }
    }

    /// With one answer to pick, that's all there is to do here, so the next question comes up by
    /// itself. The last one waits for Submit.
    private func pick(_ label: String, for question: AgentQuestion) {
        turning?.cancel()
        app.agents.changeDraft(of: approval) { $0.pick(label, for: question) }
        guard !question.multiSelect else { return }
        var draft = approval.draft
        draft.pick(label, for: question)
        guard let next = draft.nextPage(of: approval.questions) else { return }
        turning = Task {
            try? await Task.sleep(for: Self.pause)
            if !Task.isCancelled { turn(to: next) }
        }
    }
}

/// A question's short name, with a tick once it has an answer. Clicking it goes there.
private struct QuestionTab: View {
    let title: String
    let isShown: Bool
    let isAnswered: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if isAnswered {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Palette.stayAwake)
                }
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isShown || isHovered ? Ink.primary : Ink.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Capsule().fill(Color.white.opacity(isShown ? 0.16 : isHovered ? 0.09 : 0.05)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .animation(Motion.selection, value: isAnswered)
        .accessibilityLabel(title)
        .accessibilityValue(isAnswered ? "Answered" : "Not answered")
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }
}

/// "VERSION · PICK ONE" (or "2 OF 3 · PICK ONE" under tabs), the question, then its options as
/// radio buttons, or checkboxes when several can be picked.
private struct QuestionView: View {
    let question: AgentQuestion
    /// "2 of 3", when there are others.
    let place: String?
    let selected: Set<String>
    @Binding var typed: String
    let onPick: (String) -> Void
    let onReturn: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(caption)
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Ink.tertiary)
                .lineLimit(1)
                .frame(height: ApprovalStyle.captionHeight)

            Text(question.question)
                .font(.system(size: ApprovalStyle.questionSize, weight: .medium))
                .foregroundStyle(Ink.primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, ApprovalStyle.captionGap)

            VStack(spacing: ApprovalStyle.optionSpacing) {
                ForEach(Array(question.options.enumerated()), id: \.offset) { _, option in
                    OptionRow(option: option, isMultiSelect: question.multiSelect, isSelected: selected.contains(option.label)) {
                        onPick(option.label)
                    }
                }
                AnswerField(prompt: "Type your own answer…", text: $typed, onSubmit: onReturn)
            }
            .padding(.top, ApprovalStyle.optionsGap)
        }
    }

    private var caption: String {
        let hint = question.multiSelect ? "PICK ANY" : "PICK ONE"
        // The tab says the name already.
        let name = place ?? question.header
        return name.isEmpty ? hint : "\(name.uppercased()) · \(hint)"
    }
}

private struct OptionRow: View {
    let option: AgentQuestion.Option
    let isMultiSelect: Bool
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: ApprovalStyle.indicatorGap) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? Palette.stayAwake : Ink.tertiary)
                    .frame(width: ApprovalStyle.indicatorWidth)
                VStack(alignment: .leading, spacing: ApprovalStyle.descriptionGap) {
                    Text(option.label)
                        .font(.system(size: ApprovalStyle.labelSize, weight: .semibold))
                        .foregroundStyle(Ink.primary)
                    if !option.description.isEmpty {
                        Text(option.description)
                            .font(.system(size: ApprovalStyle.descriptionSize))
                            .foregroundStyle(Ink.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, ApprovalStyle.optionPadding.width)
            .padding(.vertical, ApprovalStyle.optionPadding.height)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(isSelected ? 0.13 : isHovered ? 0.08 : 0.04))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .animation(Motion.selection, value: isSelected)
    }

    private var symbol: String {
        if isMultiSelect { return isSelected ? "checkmark.square.fill" : "square" }
        return isSelected ? "largecircle.fill.circle" : "circle"
    }
}

/// A vertical scroll view that fades out at the bottom while there's more to scroll to.
private struct FadingScroll<Content: View>: View {
    let isOverflowing: Bool
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content
                .padding(.bottom, isOverflowing ? ApprovalStyle.fade : 0)
        }
        .scrollBounceBehavior(.basedOnSize)
        .mask {
            VStack(spacing: 0) {
                Color.black
                if isOverflowing {
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: ApprovalStyle.fade)
                }
            }
        }
    }
}

/// "[icon] Answer in Ghostty ↗", naming the app the agent runs in (the Claude app, VS Code, a
/// terminal), or "I'll answer" when Perch doesn't know it.
private struct AnswerInAppLink: View {
    let terminal: TerminalInfo?
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let appName = terminal?.appName

        Button(action: action) {
            HStack(spacing: 6) {
                if let icon = terminal?.appIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 16, height: 16)
                }
                Text(appName.map { "Answer in \($0)" } ?? "I'll answer")
                    .font(Ink.body)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if appName != nil {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9.5, weight: .semibold))
                }
            }
            .foregroundStyle(isHovered ? Ink.primary : Ink.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isHovered ? Ink.hover : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        // The hover background reaches past the text, so the text still lines up with the box above.
        .padding(.leading, -7)
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .help(appName.map { "Answer in Claude Code's own prompt in \($0)" } ?? "Leave this to Claude Code's own prompt")
    }
}

private struct ApprovalButton: View {
    let title: String
    let isProminent: Bool
    var isEnabled = true
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                // Never black on the dark capsule; the button style fades it when it's off.
                .foregroundStyle(isProminent && isEnabled ? Color.black : Ink.primary)
                .padding(.horizontal, 18)
                .frame(height: Layout.approvalButtonsHeight)
                .background(Capsule().fill(Color.white.opacity(fill)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .animation(Motion.hover, value: isHovered)
        .animation(Motion.selection, value: isEnabled)
    }

    private var fill: Double {
        guard isEnabled else { return 0.10 }
        return isProminent ? (isHovered ? 0.85 : 1) : (isHovered ? 0.18 : 0.12)
    }
}

// MARK: Sizes

/// The approval box's text sizes and spacing, shared by the views above and the heights below,
/// so the notch opens exactly as tall as its content.
private enum ApprovalStyle {
    static let codeSize: CGFloat = 12
    static let questionSize: CGFloat = 13.5
    static let labelSize: CGFloat = 13
    static let descriptionSize: CGFloat = 12

    static let boxPadding: CGFloat = 10
    static let toolLineHeight: CGFloat = 15
    static let detailGap: CGFloat = 6
    /// Longer commands and plans scroll.
    static let maxDetailHeight: CGFloat = 220

    static let captionHeight: CGFloat = 14
    static let captionGap: CGFloat = 3
    static let optionsGap: CGFloat = 8
    static let optionSpacing: CGFloat = 4
    static let optionPadding = CGSize(width: 10, height: 7)
    static let indicatorWidth: CGFloat = 16
    static let indicatorGap: CGFloat = 9
    static let turnGap: CGFloat = 8
    static let fieldHeight: CGFloat = 30
    static let descriptionGap: CGFloat = 1
    static let tabsHeight: CGFloat = 26
    static let tabsGap: CGFloat = 12
    /// Only a question longer than this scrolls: four options with three lines each still fit.
    static let maxQuestionHeight: CGFloat = 440

    static let fade: CGFloat = 18
}

extension NotchModel.List {
    /// How far the session card's lines and approval box sit in from its symbol.
    static let cardIndent: CGFloat = 36

    /// The written-out session: its lines, plus its approval or questions laid out at `listWidth`.
    static func sessionCardHeight(for session: AgentSession, listWidth: CGFloat) -> CGFloat {
        let base: CGFloat = 82
        let width = approvalWidth(listWidth: listWidth)
        guard let approval = session.approval else {
            guard let question = session.openQuestion else { return base }
            return base + 8 + turnQuestionHeight(question, width: width)
        }
        let content = approval.questions.isEmpty
            ? toolRequestHeight(approval, width: width) + 8 + ApprovalStyle.fieldHeight
            : (approval.questions.count > 1 ? ApprovalStyle.tabsHeight + ApprovalStyle.tabsGap : 0) + pageHeight(approval.questions, width: width)
        return base + 8 + content + 8 + approvalButtonsHeight
    }

    static func approvalWidth(listWidth: CGFloat) -> CGFloat {
        listWidth - 2 * rowInset - cardIndent
    }

    /// How tall a scrolling block is, and whether its content goes on past that.
    struct ScrollHeight {
        var visible: CGFloat
        var isOverflowing: Bool

        init(content: CGFloat, limit: CGFloat) {
            visible = min(content, limit)
            isOverflowing = content > limit
        }
    }

    private static func turnQuestionHeight(_ question: TurnQuestion, width: CGFloat) -> CGFloat {
        let recap = question.recap.map {
            textHeight($0, font: .systemFont(ofSize: ApprovalStyle.descriptionSize), width: width) + ApprovalStyle.turnGap
        } ?? 0
        return recap
            + textHeight(question.question, font: .systemFont(ofSize: ApprovalStyle.questionSize, weight: .medium), width: width)
            + ApprovalStyle.turnGap + approvalButtonsHeight
    }

    fileprivate static func toolRequestHeight(_ approval: PendingApproval, width: CGFloat) -> CGFloat {
        var height = 2 * ApprovalStyle.boxPadding + ApprovalStyle.toolLineHeight
        if !approval.detail.isEmpty {
            height += ApprovalStyle.detailGap + detailHeight(approval.detail, width: width).visible
        }
        return height
    }

    fileprivate static func detailHeight(_ detail: String, width: CGFloat) -> ScrollHeight {
        let font = NSFont.monospacedSystemFont(ofSize: ApprovalStyle.codeSize, weight: .regular)
        let content = textHeight(detail, font: font, width: width - 2 * ApprovalStyle.boxPadding)
        return ScrollHeight(content: content, limit: ApprovalStyle.maxDetailHeight)
    }

    /// Room for any of the questions, one at a time.
    fileprivate static func pageHeight(_ questions: [AgentQuestion], width: CGFloat) -> CGFloat {
        min(questions.map { questionHeight($0, width: width) }.max() ?? 0, ApprovalStyle.maxQuestionHeight)
    }

    fileprivate static func questionHeight(_ question: AgentQuestion, width: CGFloat) -> CGFloat {
        let questionFont = NSFont.systemFont(ofSize: ApprovalStyle.questionSize, weight: .medium)
        let labelFont = NSFont.systemFont(ofSize: ApprovalStyle.labelSize, weight: .semibold)
        let descriptionFont = NSFont.systemFont(ofSize: ApprovalStyle.descriptionSize)
        let textWidth = width - 2 * ApprovalStyle.optionPadding.width - ApprovalStyle.indicatorWidth - ApprovalStyle.indicatorGap

        let options = question.options.map { option -> CGFloat in
            var height = 2 * ApprovalStyle.optionPadding.height + textHeight(option.label, font: labelFont, width: textWidth)
            if !option.description.isEmpty {
                height += ApprovalStyle.descriptionGap + textHeight(option.description, font: descriptionFont, width: textWidth)
            }
            return height
        }
        return ApprovalStyle.captionHeight + ApprovalStyle.captionGap
            + textHeight(question.question, font: questionFont, width: width)
            + ApprovalStyle.optionsGap
            + options.reduce(0, +) + CGFloat(options.count) * ApprovalStyle.optionSpacing + ApprovalStyle.fieldHeight
    }

    /// The height `text` wraps to at `width`.
    private static func textHeight(_ text: String, font: NSFont, width: CGFloat) -> CGFloat {
        guard !text.isEmpty, width > 0 else { return 0 }
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return ceil(bounds.height)
    }
}

private struct AgentListWidthKey: EnvironmentKey {
    static let defaultValue = NotchModel.expandedWidth - 2 * NotchModel.List.panelInset
}

extension EnvironmentValues {
    /// The width the agent list is laid out at, which decides how tall long questions wrap to.
    var agentListWidth: CGFloat {
        get { self[AgentListWidthKey.self] }
        set { self[AgentListWidthKey.self] = newValue }
    }
}

/// "✦ 5h 11% 4h1m | 7d 2% 6h1m": Claude's 5-hour and weekly limits, used share and time to reset.
struct UsageReadout: View {
    let usage: AgentUsage

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 10) {
                if let window = usage.fiveHour, window.resetsAt > context.date {
                    reading("5h", window, now: context.date)
                }
                if let fiveHour = usage.fiveHour, fiveHour.resetsAt > context.date,
                   let sevenDay = usage.sevenDay, sevenDay.resetsAt > context.date {
                    Text("|").foregroundStyle(Ink.separator)
                }
                if let window = usage.sevenDay, window.resetsAt > context.date {
                    reading("7d", window, now: context.date)
                }
            }
        }
    }

    private func reading(_ label: String, _ window: AgentUsage.Window, now: Date) -> some View {
        HStack(spacing: 6) {
            Text(label).fontWeight(.bold).foregroundStyle(Ink.primary)
            Text("\(Int(window.usedPercent.rounded()))%").fontWeight(.bold).foregroundStyle(color(for: window.usedPercent))
            Text(DurationFormat.tight(window.resetsAt.timeIntervalSince(now))).foregroundStyle(Ink.secondary)
        }
    }

    private func color(for percent: Double) -> Color {
        if percent < 50 { return Palette.good }
        return percent < 80 ? Palette.warning : Palette.danger
    }
}

extension AgentUsage {
    /// Whether any window is still current.
    func isCurrent(at date: Date = .now) -> Bool {
        [fiveHour, sevenDay].contains { ($0?.resetsAt ?? .distantPast) > date }
    }
}
