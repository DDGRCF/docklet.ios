import SwiftUI

struct RuntimeForm: View {
    let chat: RemoteChat
    let item: Fields
    let draft: RequestDraft

    private var questions: [Fields] { item.rows("questions") }
    private var id: String { item.string("request_id") }
    private var complete: Bool {
        !questions.isEmpty && questions.allSatisfy { question in
            let key = question.string("id")
            let count = (draft.selections[key]?.count ?? 0) + (typed(key).isEmpty ? 0 : 1)
            return count > 0 && (question.flag("multi_select") || count == 1)
        }
    }

    private func typed(_ key: String) -> String {
        (draft.custom[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        if RuntimeSurface.claims(item) {
            if let surface = RuntimeSurface(item) {
                SurfaceFields(chat: chat, surface: surface, draft: draft).id(surface.requestID)
            } else {
                Label("无法验证这份表单，请取消请求并重新生成。", systemImage: "exclamationmark.triangle")
            }
        } else {
            ordinaryQuestions
        }
        if item.flag("dismissible") {
            Button("取消此请求", role: .destructive) { chat.reply(to: id, response: ["cancel": Fields()]) }
                .disabled(chat.busy || !chat.canWrite || chat.requests.first?.string("request_id") != id)
        }
    }

    @ViewBuilder private var ordinaryQuestions: some View {
        Section { requestTitle }
        if item.number("kind") == 2 {
            ForEach(questions.indices, id: \.self) { i in questionForm(questions[i]) }
            Button("提交回答") {
                let answers: [Fields] = questions.map { question in
                    let key = question.string("id")
                    return ["question_id": key, "selected_values": Array(draft.selections[key] ?? []), "custom_text": typed(key)]
                }
                chat.reply(to: id, response: ["answers": ["items": answers]])
            }.disabled(!complete || chat.busy)
        }
    }

    private var requestTitle: some View {
        let detail = item.string("detail")
        return VStack(alignment: .leading, spacing: 8) {
            Text(item.string("title").isEmpty ? NSLocalizedString("工作站请求", comment: "") : item.string("title"))
                .font(.title2.weight(.semibold))
            if !detail.isEmpty {
                Text(verbatim: detail).font(.callout).lineSpacing(4).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func questionForm(_ question: Fields) -> some View {
        let key = question.string("id")
        let options = question.rows("options")
        let multiple = question.flag("multi_select")
        return Section(question.string("header")) {
            Text(question.string("question"))
            ForEach(options.indices, id: \.self) { i in
                let option = options[i]
                let value = option.string("id")
                let chosen = draft.selections[key]?.contains(value) == true
                Button {
                    if chosen { draft.selections[key]?.remove(value) }
                    else if multiple { draft.selections[key, default: []].insert(value) }
                    else { draft.selections[key] = [value]; draft.custom[key] = "" }
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(option.string("label"))
                            if !option.string("description").isEmpty {
                                Text(option.string("description")).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if chosen { Image(systemName: "checkmark") }
                    }
                }
            }
            if question.flag("allow_custom_answer") || options.isEmpty {
                TextField("自定义回答", text: Binding(get: { draft.custom[key] ?? "" }, set: { newValue in
                    draft.custom[key] = newValue
                    if !multiple && !typed(key).isEmpty { draft.selections[key] = [] }
                }), axis: .vertical)
            }
        }
    }
}

/// 原生控件只收集白名单中声明的值，提交前重新核对当前请求。
private struct SurfaceFields: View {
    let chat: RemoteChat
    let surface: RuntimeSurface
    let draft: RequestDraft
    @State private var expired = false

    private var now: Int { Int(Date.now.timeIntervalSince1970 * 1000) }
    private var active: Bool {
        chat.canWrite && !chat.busy && !expired && now < surface.deadline &&
            chat.requests.first?.string("request_id") == surface.requestID
    }

    private func submit(_ button: String) {
        guard active, let current = chat.requests.first, RuntimeSurface(current) == surface,
              let answers = surface.answers(button, selections: draft.selections, custom: draft.custom, now: now) else { return }
        chat.reply(to: surface.requestID, response: ["answers": ["items": answers]])
    }

    var body: some View {
        Section {
            ForEach(surface.components.indices, id: \.self) { i in
                component(surface.components[i])
            }
            .listRowSeparator(.hidden)
        }
        .disabled(!active)
        Section {
            if expired || now >= surface.deadline {
                Label("表单已过期", systemImage: "clock")
            } else {
                ForEach(surface.buttons) { button in
                    Button { submit(button.id) } label: {
                        Text(verbatim: button.label).fontWeight(.medium)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .disabled(!active || surface.answers(button.id, selections: draft.selections, custom: draft.custom, now: now) == nil)
                    .accessibilityIdentifier("surfaceAction-" + button.id)
                }
            }
        }
        .task(id: surface.deadline) {
            while !Task.isCancelled {
                let remaining = surface.deadline - now
                if remaining <= 0 { expired = true; return }
                do { try await Task.sleep(for: .milliseconds(min(remaining, 900_000))) }
                catch { return }
            }
        }
    }

    @ViewBuilder private func component(_ element: RuntimeSurface.Component) -> some View {
        switch element {
        case let .text(value, variant):
            Text(verbatim: value)
                .font(variant == "h2" ? .title2.weight(.semibold) : (variant == "caption" ? .footnote : .body))
                .foregroundStyle(variant == "caption" ? Color.secondary : Color.primary)
                .textSelection(.enabled)
        case .divider:
            Divider()
        case let .field(id, label, multiple, options):
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: label).font(.headline)
                if options.isEmpty {
                    TextField("", text: Binding(get: { draft.custom[id] ?? "" }, set: { draft.custom[id] = $0 }), axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(1...6)
                        .accessibilityLabel(Text(verbatim: label))
                        .accessibilityIdentifier("surfaceText-" + id)
                    if (draft.custom[id]?.utf8.count ?? 0) > 4096 {
                        Text("回答不能超过 4096 字节。").font(.footnote).foregroundStyle(.red)
                    }
                } else {
                    ForEach(options) { option in
                        choice(option, for: id, multiple: multiple)
                    }
                }
            }
        }
    }

    private func choice(_ option: RuntimeSurface.Option, for key: String, multiple: Bool) -> some View {
        let selected = draft.selections[key]?.contains(option.id) == true
        let mark = multiple ? (selected ? "checkmark.square.fill" : "square") : (selected ? "largecircle.fill.circle" : "circle")
        return Button {
            if multiple {
                if selected { draft.selections[key]?.remove(option.id) }
                else { draft.selections[key, default: []].insert(option.id) }
            } else { draft.selections[key] = [option.id] }
        } label: {
            HStack {
                Image(systemName: mark).foregroundStyle(SidekickStyle.accent)
                Text(verbatim: option.label)
                Spacer()
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("surfaceChoice-" + key + "-" + option.id)
    }
}
