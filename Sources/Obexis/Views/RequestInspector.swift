import SwiftUI

/// Details for the selected request, laid out like Chrome's Headers / Payload / Timing tabs.
struct RequestInspector: View {
    let request: NetRequest?

    enum Pane: String, CaseIterable, Identifiable {
        case headers = "Headers"
        case payload = "Payload"
        case timing = "Timing"
        var id: String { rawValue }
    }

    @State private var pane: Pane = .headers

    var body: some View {
        if let request {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        StatusPill(request: request)
                        Text(request.method)
                            .font(.caption.weight(.semibold).monospaced())
                            .foregroundStyle(.secondary)
                        Text(request.resourceKind.rawValue)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(request.name)
                        .font(.headline)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Picker("", selection: $pane) {
                        ForEach(Pane.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding(.top, 4)
                }
                .padding(12)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch pane {
                        case .headers: headers(request)
                        case .payload: payload(request)
                        case .timing: timing(request)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else {
            ContentUnavailableView("No Request Selected", systemImage: "network",
                                   description: Text("Click a request in any column to see its details."))
        }
    }

    // MARK: - Panes

    @ViewBuilder
    private func headers(_ request: NetRequest) -> some View {
        InspectorSection("General") {
            KeyValueGrid(rows: generalRows(request))
        }
        if request.hasDetails {
            InspectorSection("Response Headers", count: request.responseHeaders.count) {
                if request.responseHeaders.isEmpty {
                    placeholder(request.state == .pending ? "Waiting for response…" : "None")
                } else {
                    KeyValueGrid(rows: request.responseHeaders.map { ($0.name, $0.value ?? "") })
                }
            }
            InspectorSection("Request Headers", count: request.requestHeaders.count) {
                if request.requestHeaders.isEmpty {
                    placeholder("None captured")
                } else {
                    KeyValueGrid(rows: request.requestHeaders.map { ($0.name, $0.value ?? "") })
                }
            }
        } else {
            Text("Captured with Full Details off: request and response headers weren't collected.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func generalRows(_ request: NetRequest) -> [(String, String)] {
        var rows: [(String, String)] = [
            ("Request URL", request.url),
            ("Request Method", request.method),
        ]
        if let status = request.statusCode {
            rows.append(("Status Code", request.statusLine.map { "\(status) · \($0)" } ?? "\(status)"))
        } else {
            rows.append(("Status", request.state == .failed ? "(failed)" : "(pending)"))
        }
        if let error = request.error { rows.append(("Error", error)) }
        if let redirect = request.redirectURL { rows.append(("Redirected To", redirect)) }
        if let ip = request.remoteIP { rows.append(("Remote Address", ip)) }
        if request.fromCache { rows.append(("Served From", "cache")) }
        rows.append(("Type", request.type))
        if let initiator = request.initiator { rows.append(("Initiator", initiator)) }
        rows.append(("Frame", request.frameId == 0 ? "main frame" : "frame \(request.frameId)"))
        if let policy = request.responseHeaders.first(where: { $0.name.lowercased() == "referrer-policy" })?.value {
            rows.append(("Referrer Policy", policy))
        }
        return rows
    }

    @ViewBuilder
    private func payload(_ request: NetRequest) -> some View {
        if !request.hasDetails {
            InspectorSection("Payload", subtitle: "not captured (Full Details off)") {
                EmptyView()
            }
        } else {
            let query = URLComponents(string: request.url)?.queryItems ?? []
            if !query.isEmpty {
                InspectorSection("Query String Parameters", count: query.count) {
                    KeyValueGrid(rows: query.map { ($0.name, $0.value ?? "") })
                }
            }
            if let body = request.requestBody {
                if let form = body.form {
                    InspectorSection("Form Data") {
                        KeyValueGrid(rows: form.sorted { $0.key < $1.key }.flatMap { key, values in values.map { (key, $0) } })
                    }
                }
                if body.text != nil || body.base64 != nil {
                    PayloadBodyView(requestID: request.id, payload: body, subtitle: sizeNote(body))
                }
                if let error = body.error {
                    InspectorSection("Request Payload") { placeholder(error) }
                }
            }
            if query.isEmpty && request.requestBody == nil {
                placeholder("This request has no query string or body.")
            }
            placeholder("Response bodies aren't available to Chrome extensions.")
                .padding(.top, 4)
        }
    }

    @ViewBuilder
    private func timing(_ request: NetRequest) -> some View {
        InspectorSection("Timing") {
            KeyValueGrid(rows: timingRows(request))
        }
        if let end = request.endTime {
            TimingBar(start: request.startTime, responseStart: request.responseStartTime, end: end)
                .frame(height: 10)
        }
    }

    private func timingRows(_ request: NetRequest) -> [(String, String)] {
        let started = Date(timeIntervalSince1970: request.startTime / 1000)
        var rows = [("Started", started.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3))))]
        if let responseStart = request.responseStartTime {
            rows.append(("Waiting for Server", ms(responseStart - request.startTime)))
            if let end = request.endTime { rows.append(("Content Download", ms(end - responseStart))) }
        }
        if let duration = request.duration {
            rows.append(("Total", ms(duration)))
        } else {
            rows.append(("Total", "(pending)"))
        }
        return rows
    }

    // MARK: - Helpers

    private func ms(_ value: Double) -> String {
        value >= 1000 ? String(format: "%.2f s", value / 1000) : String(format: "%.1f ms", value)
    }

    private func sizeNote(_ body: WireBody) -> String? {
        guard let size = body.size else { return nil }
        let formatted = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        return body.truncated == true ? "\(formatted), truncated" : formatted
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}

private struct InspectorSection<Content: View>: View {
    let title: String
    var count: Int?
    var subtitle: String?
    @ViewBuilder var content: Content
    @State private var expanded = true

    init(_ title: String, count: Int? = nil, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.count = count
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            content
                .padding(.top, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack(spacing: 6) {
                Text(title).font(.subheadline.weight(.semibold))
                if let count { Text("(\(count))").font(.subheadline).foregroundStyle(.secondary) }
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

/// A request body, decoded (Base64, gzip, JSON) only when it's shown.
private struct PayloadBodyView: View {
    let requestID: String
    let payload: WireBody
    let subtitle: String?

    @State private var result: BodyDecoder.Result?
    @State private var showDecoded = true

    var body: some View {
        InspectorSection(payload.base64 != nil ? "Request Payload (binary)" : "Request Payload", subtitle: subtitle) {
            if let result {
                VStack(alignment: .leading, spacing: 6) {
                    if let decoded = result.decoded {
                        HStack(spacing: 8) {
                            Picker("", selection: $showDecoded) {
                                Text("Decoded").tag(true)
                                Text("Raw").tag(false)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                            if let note = result.note {
                                Text(note)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        CodeBlock(text: showDecoded ? decoded : result.raw)
                    } else {
                        CodeBlock(text: result.raw)
                    }
                }
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .task(id: requestID) {
            let payload = payload
            result = await Task.detached(priority: .userInitiated) { BodyDecoder.decode(payload) }.value
        }
    }
}

private struct KeyValueGrid: View {
    let rows: [(String, String)]

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 5) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    Text(row.0)
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.leading)
                        .frame(minWidth: 90, alignment: .leading)
                    Text(row.1)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 11.5, design: .monospaced))
            }
        }
    }
}

private struct CodeBlock: View {
    let text: String

    var body: some View {
        Text(text.count > 50_000 ? String(text.prefix(50_000)) + "\n…" : text)
            .font(.system(size: 11.5, design: .monospaced))
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
    }
}

private struct StatusPill: View {
    let request: NetRequest

    var body: some View {
        Text(label)
            .font(.caption.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.18)))
            .foregroundStyle(tint)
    }

    private var label: String {
        if request.state == .failed { return "Failed" }
        if let code = request.statusCode { return request.fromCache ? "\(code) cache" : "\(code)" }
        return "Pending"
    }

    private var tint: Color {
        if request.isError { return .red }
        guard let code = request.statusCode else { return .gray }
        switch code {
        case 200..<300: return .green
        case 300..<400: return .orange
        default: return .gray
        }
    }
}

private struct TimingBar: View {
    let start: Double
    let responseStart: Double?
    let end: Double

    var body: some View {
        GeometryReader { geometry in
            let total = max(end - start, 0.001)
            let waitFraction = ((responseStart ?? end) - start) / total
            HStack(spacing: 0) {
                Rectangle().fill(.green.opacity(0.7))
                    .frame(width: geometry.size.width * waitFraction)
                Rectangle().fill(.blue.opacity(0.7))
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
        }
        .help("Green: waiting for server · Blue: content download")
    }
}
