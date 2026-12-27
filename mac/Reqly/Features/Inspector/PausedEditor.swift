import Presentation
import ReqlyModel
import SwiftUI

/// A request or a response held at a breakpoint, as you edit it before it goes on. The core's
/// paused edit, which the Windows and Linux apps edit too, says what the editor shows first, and
/// checks and makes the message to go on with, so the three apps take the same edits.
struct PausedDraft {
    /// The message as the editor first showed it.
    private let shown: PausedEdit
    var method: String
    var url: String
    var status: String
    var reason: String
    var headers: [EditableHeader]
    var body: String
    /// Each header as it was, to mark the ones you change.
    let originalHeaders: [UUID: HeaderField]
    /// Why the message can't go on as it is, after the last try.
    var problem: String?

    init(_ message: PausedMessage, breakpoint: String) {
        shown = PausedEdit(message, breakpoint: breakpoint)
        method = shown.method
        url = shown.url
        status = shown.status
        reason = shown.reason
        body = shown.body
        let editable = shown.headers.map { EditableHeader(name: $0.name, value: $0.value) }
        headers = editable
        originalHeaders = Dictionary(
            uniqueKeysWithValues: editable.map { ($0.id, HeaderField(name: $0.name, value: $0.value)) })
    }

    var original: PausedMessage { shown.original }
    /// The name of the breakpoint's rule.
    var breakpoint: String { shown.breakpoint }
    /// A body that isn't text. It goes on as it was.
    var binaryBody: Data? { shown.binaryBody }
    var part: MessagePart { original.part }

    func isEdited(_ header: EditableHeader) -> Bool {
        guard let original = originalHeaders[header.id] else { return true }
        return original.name != header.name || original.value != header.value
    }

    /// The message as you edited it, or `nil` with ``problem`` saying what to fix.
    mutating func edited() -> PausedMessage? {
        var edit = shown
        edit.method = method
        edit.url = url
        edit.status = status
        edit.reason = reason
        edit.headers = headers.map { PausedEdit.Header(name: $0.name, value: $0.value) }
        edit.body = body
        do {
            let message = try edit.edited()
            problem = nil
            return message
        } catch {
            problem = error.message
            return nil
        }
    }
}

/// The detail pane while the selected request or response waits at a breakpoint: what it
/// holds, ready to edit, and the choice to continue or cancel.
struct PausedEditor: View {
    @Environment(TrafficListModel.self) private var traffic
    let id: ExchangeID
    let summary: ExchangeSummary?

    private static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]

    var body: some View {
        if let draft = traffic.paused[id] {
            VStack(alignment: .leading, spacing: 0) {
                banner(draft)
                if let summary {
                    header(summary)
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if draft.part == .request {
                            requestLine
                        } else {
                            statusLine
                        }
                        headers
                        bodyEditor
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                actions(draft)
            }
        }
    }

    /// The draft being edited. It's gone once the exchange goes on, so the editor shows only
    /// while it's there.
    private var draft: Binding<PausedDraft> {
        Binding(
            get: { traffic.paused[id] ?? Self.gone },
            set: { if traffic.paused[id] != nil { traffic.paused[id] = $0 } }
        )
    }

    private static let gone = PausedDraft(
        .request(RequestHead(method: "GET", scheme: "http", host: "", port: 80, target: "/"), body: Data()),
        breakpoint: "")

    private func banner(_ draft: PausedDraft) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "pause.circle")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text("Paused by breakpoint “\(draft.breakpoint)”")
                    .font(.body.weight(.semibold))
                Text(waitingText(draft))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.12))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.accentColor.opacity(0.25)).frame(height: 1)
        }
    }

    private func waitingText(_ draft: PausedDraft) -> String {
        let waiting = "The \(draft.part.rawValue) is waiting. Edit it, then continue."
        let others = traffic.paused.count - 1
        switch others {
        case 0: return waiting
        case 1: return waiting + " 1 more is paused."
        default: return waiting + " \(others) more are paused."
        }
    }

    private func header(_ summary: ExchangeSummary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(summary.method)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                Text(summary.path)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text(summary.source.map { "\(summary.displayHost) · \($0.name)" } ?? summary.displayHost)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    private var requestLine: some View {
        DetailSection("Request") {
            HStack(spacing: 8) {
                Picker("Method", selection: draft.method) {
                    ForEach(methods, id: \.self) { method in
                        Text(method).tag(method)
                    }
                }
                .labelsHidden()
                .fixedSize()
                TextField("URL", text: draft.url)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
            }
        }
    }

    /// The common methods, and the request's own if it's another one.
    private var methods: [String] {
        let method = draft.wrappedValue.method
        return Self.methods.contains(method) ? Self.methods : [method] + Self.methods
    }

    private var statusLine: some View {
        DetailSection("Status") {
            HStack(spacing: 8) {
                TextField("Status", text: draft.status)
                    .font(.callout.monospaced())
                    .frame(width: 64)
                TextField("Reason", text: draft.reason)
            }
            .textFieldStyle(.roundedBorder)
        }
    }

    private var headers: some View {
        DetailSection("Headers", count: draft.wrappedValue.headers.count) {
            ForEach(draft.headers) { $header in
                HStack(spacing: 8) {
                    TextField("Name", text: $header.name)
                        .frame(width: 150)
                    TextField("Value", text: $header.value)
                        .font(.callout.monospaced())
                        .background(
                            draft.wrappedValue.isEdited(header) ? Color.accentColor.opacity(0.12) : .clear,
                            in: .rect(cornerRadius: 5))
                    Button("Remove Header", systemImage: "minus.circle") {
                        draft.wrappedValue.headers.removeAll { $0.id == header.id }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Remove Header")
                }
                .textFieldStyle(.roundedBorder)
                .font(.callout)
                .padding(.vertical, 3)
            }
            Button("Add Header", systemImage: "plus") {
                draft.wrappedValue.headers.append(EditableHeader(name: "", value: ""))
            }
            .buttonStyle(.borderless)
            .padding(.top, 6)
            Text("Reqly sets Content-Length from the body.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }

    private var bodyEditor: some View {
        DetailSection("Body") {
            if let binary = draft.wrappedValue.binaryBody {
                Text("This body isn't text: \(Format.bytes(binary.count)). It goes on as it is.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                TextEditor(text: draft.body)
                    .font(.callout.monospaced())
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 220)
                    .background(Color("CodeBackground"), in: .rect(cornerRadius: 10))
            }
        }
    }

    private func actions(_ draft: PausedDraft) -> some View {
        HStack(spacing: 8) {
            if let problem = draft.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            } else {
                Text("⌘↩ to continue")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel \(draft.part == .request ? "Request" : "Response")") {
                traffic.decide(id, .cancel)
            }
            Button("Continue", action: resume)
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func resume() {
        guard var edited = traffic.paused[id] else { return }
        if let message = edited.edited() {
            traffic.decide(id, .resume(message))
        } else {
            traffic.paused[id] = edited
        }
    }
}
