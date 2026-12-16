import SwiftUI

enum RequestCardMetrics {
    /// Height of the card below the notch.
    static func height(for request: AgentRequests.Request?) -> CGFloat {
        switch request?.kind {
        case .permission(_, let command, let detail, _):
            let lines = CGFloat(min(max(command.split(separator: "\n").count, Int(ceil(Double(command.count) / 78))), 4))
            return 18 * lines + 22 + (detail == nil ? 0 : 20) + 12 + 36 + 22
        case .questions(let qs):
            let q = qs.first
            let rows = CGFloat(q?.options.count ?? 0)
            return 26 + rows * 42 + 44 + 14
        case .finished:
            return 62 + 46 + 16
        case nil:
            return 80
        }
    }
}

struct RequestsPageView: View {
    @EnvironmentObject var requests: AgentRequests

    var body: some View {
        VStack(spacing: 0) {
            if let r = requests.current {
                TopStrip {
                    HStack(spacing: 8) {
                        AgentGlyph(kind: r.agent, size: 22, active: true)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(r.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                            Text(subtitle(r)).font(.system(size: 10.5)).foregroundStyle(Theme.secondary).lineLimit(1)
                        }
                    }
                } trailing: {
                    HStack(spacing: 8) {
                        if requests.queue.count > 1 {
                            Text("1 of \(requests.queue.count)")
                                .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.secondary)
                        }
                        Countdown(request: r)
                    }
                }

                Group {
                    switch r.kind {
                    case .permission(let tool, let command, let detail, let canAlways):
                        PermissionCard(request: r, tool: tool, command: command, detail: detail, canAlwaysAllow: canAlways)
                    case .questions(let qs):
                        QuestionCard(request: r, questions: qs)
                    case .finished(let message):
                        FinishedCard(request: r, message: message)
                    }
                }
                .id(r.id)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                .padding(.horizontal, 26)
            }
            Spacer(minLength: 0)
        }
    }

    private func subtitle(_ r: AgentRequests.Request) -> String {
        switch r.kind {
        case .permission(let tool, _, _, _): "wants to \(tool) · \(r.project)"
        case .questions: "has a question · \(r.project)"
        case .finished: "finished · \(r.project)"
        }
    }
}

/// Ring showing how long until the decision goes back to Claude's own prompt.
private struct Countdown: View {
    let request: AgentRequests.Request
    var body: some View {
        if let deadline = request.deadline, !request.composing {
            let total = max(deadline.timeIntervalSince(request.created), 1)
            let left = max(deadline.timeIntervalSinceNow, 0)
            HStack(spacing: 5) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.15), lineWidth: 2)
                    Circle().trim(from: 0, to: left / total)
                        .stroke(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.5), value: left)
                }
                .frame(width: 13, height: 13)
                Text("\(Int(left.rounded(.up)))s").font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .monospacedDigit().foregroundStyle(Theme.secondary)
            }
            .help("Then \(request.agent.shortName) asks you in its own window as usual")
        }
    }
}

// MARK: - Permission

private struct PermissionCard: View {
    @EnvironmentObject var requests: AgentRequests
    let request: AgentRequests.Request
    let tool: String
    let command: String
    let detail: String?
    let canAlwaysAllow: Bool
    @State private var note = ""
    @FocusState private var noteFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(command.isEmpty ? "—" : command)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(.white)
                    .lineLimit(4).truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.08)))

            HStack(spacing: 8) {
                TextField("", text: $note, prompt: Text("Or tell \(request.agent.shortName) what to do instead…").foregroundStyle(Theme.tertiary))
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .focused($noteFocused)
                    .onSubmit { if !note.isEmpty { requests.deny(request.id, message: note) } }
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(Capsule().fill(Theme.surface))
                    .onChange(of: noteFocused) { _, f in requests.setComposing(request.id, f || !note.isEmpty) }

                ActionButton(title: note.isEmpty ? "Deny" : "Send", symbol: note.isEmpty ? "xmark" : "arrow.up",
                             style: .secondary) { requests.deny(request.id, message: note) }
                if canAlwaysAllow {
                    ActionButton(title: "Always", symbol: "checkmark.seal", style: .secondary) {
                        requests.allow(request.id, always: true)
                    }
                    .help("Allow, and don't ask again for this in the future (Claude Code's suggested rule)")
                }
                ActionButton(title: "Allow", symbol: "checkmark", style: .primary) { requests.allow(request.id) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Allow (⌘↩)")
            }
            Button("Answer in \(request.agent.shortName) instead") { requests.release(request.id) }
                .buttonStyle(.plain).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary)
        }
    }
}

// MARK: - Questions

private struct QuestionCard: View {
    @EnvironmentObject var requests: AgentRequests
    let request: AgentRequests.Request
    let questions: [AgentRequests.Question]
    @State private var index = 0
    @State private var picked: [Int: Set<String>] = [:]
    @State private var other: [Int: String] = [:]
    @FocusState private var otherFocused: Bool

    private var q: AgentRequests.Question { questions[min(index, questions.count - 1)] }
    private var isLast: Bool { index >= questions.count - 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                if let header = q.header {
                    Text(header.uppercased()).font(.system(size: 9.5, weight: .bold)).foregroundStyle(Theme.tertiary)
                }
                Text(q.question).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                Spacer()
                if questions.count > 1 {
                    Text("\(index + 1)/\(questions.count)").font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                }
            }
            VStack(spacing: 4) {
                ForEach(Array(q.options.enumerated()), id: \.offset) { i, option in
                    OptionRow(option: option, number: i + 1, selected: picked[index, default: []].contains(option.label),
                              multi: q.multiSelect) { choose(option.label) }
                }
            }
            HStack(spacing: 8) {
                TextField("", text: Binding(get: { other[index] ?? "" }, set: { other[index] = $0 }),
                          prompt: Text("Something else…").foregroundStyle(Theme.tertiary))
                    .textFieldStyle(.plain).font(.system(size: 12))
                    .focused($otherFocused)
                    .onSubmit(next)
                    .padding(.horizontal, 10).frame(height: 30)
                    .background(Capsule().fill(Theme.surface))
                    .onChange(of: otherFocused) { _, f in requests.setComposing(request.id, f) }
                Button("Answer in \(request.agent.shortName)") { requests.release(request.id) }
                    .buttonStyle(.plain).font(.system(size: 10.5)).foregroundStyle(Theme.tertiary)
                ActionButton(title: isLast ? "Send" : "Next", symbol: isLast ? "arrow.up" : "chevron.right",
                             style: .primary, action: next)
                    .disabled(answer(for: index) == nil)
                    .opacity(answer(for: index) == nil ? 0.5 : 1)
            }
        }
    }

    private func choose(_ label: String) {
        if q.multiSelect {
            picked[index, default: []].formSymmetricDifference([label])
        } else {
            picked[index] = [label]
            other[index] = nil
            // One quick question: send straight away.
            if questions.count == 1 { next() }
        }
    }

    private func answer(for i: Int) -> String? {
        let typed = (other[i] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        let labels = questions[i].options.map(\.label).filter { picked[i, default: []].contains($0) }
        return labels.isEmpty ? nil : labels.joined(separator: ", ")
    }

    private func next() {
        guard answer(for: index) != nil else { return }
        if !isLast { withAnimation(Theme.spring) { index += 1 }; return }
        var answers: [String: String] = [:]
        for (i, question) in questions.enumerated() { if let a = answer(for: i) { answers[question.question] = a } }
        requests.answer(request.id, answers: answers)
    }
}

private struct OptionRow: View {
    let option: AgentRequests.Question.Option
    let number: Int
    let selected: Bool
    let multi: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: multi ? (selected ? "checkmark.square.fill" : "square")
                                        : (selected ? "largecircle.fill.circle" : "circle"))
                    .font(.system(size: 13)).foregroundStyle(selected ? Theme.accentColor : Theme.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                    if let d = option.detail {
                        Text(d).font(.system(size: 10.5)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                }
                Spacer()
                if number <= 9 {
                    Text("⌘\(number)").font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.tertiary)
                }
            }
            .padding(.horizontal, 10).frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Theme.accentColor.opacity(0.2) : (hovering ? Theme.surface : Color.white.opacity(0.04))))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .keyboardShortcut(KeyEquivalent(Character("\(min(number, 9))")), modifiers: .command)
    }
}

// MARK: - Finished → reply

private struct FinishedCard: View {
    @EnvironmentObject var requests: AgentRequests
    let request: AgentRequests.Request
    let message: String
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message.isEmpty ? "\(request.agent.shortName) finished its turn." : message)
                .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.8))
                .lineLimit(3)
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .topLeading)
            HStack(spacing: 8) {
                TextField("", text: $text, prompt: Text("Reply to \(request.agent.shortName)…").foregroundStyle(Theme.tertiary))
                    .textFieldStyle(.plain).font(.system(size: 13))
                    .focused($focused)
                    .onSubmit { requests.reply(request.id, text: text) }
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(Capsule().fill(Theme.surface))
                    .overlay(Capsule().strokeBorder(focused ? Theme.accentColor.opacity(0.7) : Theme.stroke))
                    .onChange(of: focused) { _, f in requests.setComposing(request.id, f || !text.isEmpty) }
                    .onChange(of: text) { _, t in if !t.isEmpty { requests.setComposing(request.id, true) } }
                ActionButton(title: "Done", symbol: nil, style: .secondary) { requests.release(request.id) }
                ActionButton(title: "Send", symbol: "arrow.up", style: .primary) { requests.reply(request.id, text: text) }
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    .opacity(text.trimmingCharacters(in: .whitespaces).isEmpty ? 0.5 : 1)
            }
        }
    }
}

// MARK: - Shared

private struct ActionButton: View {
    enum Style { case primary, secondary }
    let title: String
    let symbol: String?
    let style: Style
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 10.5, weight: .bold)) }
                Text(title).font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).frame(height: 30)
            .background(Capsule().fill(style == .primary ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.surfaceHover)))
        }
        .buttonStyle(.plain)
        .hoverLift()
    }
}

// MARK: - Beside the notch

struct RequestWingLeading: View {
    let request: AgentRequests.Request
    var body: some View {
        HStack(spacing: 6) {
            AgentGlyph(kind: request.agent, size: 18, active: true)
            Text(request.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).truncationMode(.tail)
        }
    }
}

struct RequestWingTrailing: View {
    @EnvironmentObject var requests: AgentRequests
    let request: AgentRequests.Request

    var body: some View {
        switch request.kind {
        case .permission(let tool, _, _, _):
            HStack(spacing: 6) {
                Text(tool.capitalizedFirst + "?").font(.system(size: 11, weight: .semibold)).foregroundStyle(.orange)
                    .lineLimit(1)
                MiniButton(symbol: "xmark", color: Color.white.opacity(0.18)) { requests.deny(request.id) }
                    .help("Deny")
                MiniButton(symbol: "checkmark", color: .green) { requests.allow(request.id) }
                    .help("Allow")
            }
        case .questions:
            Label("Question", systemImage: "questionmark.bubble.fill")
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.orange)
        case .finished:
            Label("Reply", systemImage: "arrowshape.turn.up.left.fill")
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.secondary)
        }
    }
}

private struct MiniButton: View {
    let symbol: String
    let color: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .heavy)).foregroundStyle(.white)
                .frame(width: 20, height: 20).background(Circle().fill(color))
        }
        .buttonStyle(.plain)
        .hoverLift()
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
