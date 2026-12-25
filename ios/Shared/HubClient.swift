import Foundation

public enum HubError: LocalizedError {
    case notConfigured
    case tailscaleOffline
    case unauthorized
    case server(Int, String)
    case invalidURL

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Pair your iPhone with the Mac Operator Hub first."
        case .tailscaleOffline:
            return "Can't reach Mac Hub. Turn on Tailscale and try again."
        case .unauthorized:
            return "Invalid Operator token. Re-pair in Pulse → Connection."
        case .server(_, let message):
            return message
        case .invalidURL:
            return "Hub URL is invalid."
        }
    }
}

public actor HubClient {
    public static let shared = HubClient()

    private let session: URLSession

    public init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 300
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)
    }

    private func makeRequest(
        path: String,
        method: String = "GET",
        body: Data? = nil,
        timeout: TimeInterval = 25,
        overrideBaseURL: String? = nil,
        overrideToken: String? = nil
    ) throws -> URLRequest {
        let base = (overrideBaseURL ?? OperatorConfig.hubURL).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let token = overrideToken ?? OperatorConfig.bearerToken
        guard !token.isEmpty else { throw HubError.notConfigured }
        guard let url = URL(string: base + path) else { throw HubError.invalidURL }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    private func mapNetworkError(_ error: Error) -> Error {
        if let hubErr = error as? HubError { return hubErr }
        if let urlErr = error as? URLError {
            switch urlErr.code {
            case .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet, .timedOut, .dnsLookupFailed:
                return HubError.tailscaleOffline
            default:
                return urlErr
            }
        }
        return error
    }

    private func sendJSON<T: Decodable>(
        _ type: T.Type,
        path: String,
        method: String = "GET",
        payload: [String: Any]? = nil,
        timeout: TimeInterval = 25,
        overrideBaseURL: String? = nil,
        overrideToken: String? = nil
    ) async throws -> T {
        let bodyData = try payload.map { try JSONSerialization.data(withJSONObject: $0) }
        let req = try makeRequest(
            path: path,
            method: method,
            body: bodyData,
            timeout: timeout,
            overrideBaseURL: overrideBaseURL,
            overrideToken: overrideToken
        )
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw HubError.server(0, "Invalid HTTP response")
            }
            if http.statusCode == 401 { throw HubError.unauthorized }
            if http.statusCode >= 400 {
                let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                    .flatMap { ($0["detail"] as? String) ?? ($0["error"] as? String) }
                    ?? "HTTP \(http.statusCode)"
                throw HubError.server(http.statusCode, msg)
            }
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw mapNetworkError(error)
        }
    }

    public func checkDevice(baseURL: String? = nil, token: String? = nil) async throws -> DeviceCheckResponse {
        try await sendJSON(
            DeviceCheckResponse.self,
            path: "/api/devices/check",
            timeout: 8,
            overrideBaseURL: baseURL,
            overrideToken: token
        )
    }

    public func fetchPulse() async throws -> PulseResponse {
        try await sendJSON(PulseResponse.self, path: "/api/pulse", timeout: 12)
    }

    public func fetchModels() async throws -> [ModelInfo] {
        try await sendJSON(ModelsResponse.self, path: "/api/models", timeout: 10).models
    }

    public func fetchProjects(includeAll: Bool = false, refresh: Bool = false) async throws -> ProjectsResponse {
        let qs = "?include_all=\(includeAll ? "true" : "false")&refresh=\(refresh ? "true" : "false")"
        return try await sendJSON(ProjectsResponse.self, path: "/api/projects\(qs)", timeout: 20)
    }

    public func createProject(
        name: String,
        parent: String,
        owner: String,
        visibility: String,
        createGitHub: Bool
    ) async throws -> CreateProjectResponse {
        try await sendJSON(
            CreateProjectResponse.self,
            path: "/api/projects",
            method: "POST",
            payload: [
                "name": name,
                "parent": parent,
                "owner": owner,
                "visibility": visibility,
                "create_github": createGitHub
            ],
            timeout: 40
        )
    }

    public func fetchRuns(status: String? = nil) async throws -> [AgentRun] {
        let suffix = status.map { "?status=\($0)" } ?? ""
        return try await sendJSON(AgentRunsResponse.self, path: "/api/agents/runs\(suffix)", timeout: 12).runs
    }

    public func fetchAgentThreads(status: String? = nil) async throws -> [AgentThreadSummary] {
        let suffix = status.map { "?status=\($0)" } ?? ""
        return try await sendJSON(AgentThreadsResponse.self, path: "/api/agents/threads\(suffix)", timeout: 12).threads
    }

    public func fetchRunThread(id: String) async throws -> AgentRunThreadResponse {
        try await sendJSON(AgentRunThreadResponse.self, path: "/api/agents/runs/\(id)/thread", timeout: 12)
    }

    public func fetchRunDetail(id: String) async throws -> AgentRunDetailResponse {
        try await sendJSON(AgentRunDetailResponse.self, path: "/api/agents/runs/\(id)", timeout: 12)
    }

    public func startAgentRun(agent: String, prompt: String, workspace: String, mode: String, effort: String = "medium") async throws -> AgentRun {
        try await sendJSON(
            AgentRun.self,
            path: "/api/agents/run",
            method: "POST",
            payload: [
                "agent": agent,
                "prompt": prompt,
                "workspace": workspace,
                "mode": mode,
                "effort": effort
            ],
            timeout: 20
        )
    }

    public func stopAgentRun(id: String) async throws {
        struct StopResp: Decodable { let stopped: Bool }
        _ = try await sendJSON(StopResp.self, path: "/api/agents/runs/\(id)/stop", method: "POST", payload: [:], timeout: 12)
    }

    public func followupAgentRun(
        id: String,
        prompt: String,
        mode: String?,
        effort: String? = nil,
        referenceRunID: String? = nil
    ) async throws -> AgentRun {
        var payload: [String: Any] = ["prompt": prompt]
        if let mode { payload["mode"] = mode }
        if let effort { payload["effort"] = effort }
        if let referenceRunID { payload["reference_run_id"] = referenceRunID }
        return try await sendJSON(AgentRun.self, path: "/api/agents/runs/\(id)/followup", method: "POST", payload: payload, timeout: 20)
    }

    public func fetchCodexEffort() async throws -> String {
        struct Resp: Decodable { let effort: String }
        return try await sendJSON(Resp.self, path: "/api/agents/codex/effort", timeout: 8).effort
    }

    public func setCodexEffort(_ effort: String) async throws -> String {
        struct Resp: Decodable { let updated: Bool; let effort: String }
        return try await sendJSON(Resp.self, path: "/api/agents/codex/effort", method: "POST", payload: ["effort": effort], timeout: 8).effort
    }

    public func fetchArtifactData(runID: String, index: Int) async throws -> Data {
        let req = try makeRequest(path: "/api/agents/runs/\(runID)/artifacts/\(index)", timeout: 25)
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw HubError.server(0, "Invalid image response")
            }
            if http.statusCode == 401 { throw HubError.unauthorized }
            if http.statusCode >= 400 {
                throw HubError.server(http.statusCode, "Image HTTP \(http.statusCode)")
            }
            return data
        } catch {
            throw mapNetworkError(error)
        }
    }

    public func fetchRunGit(runID: String) async throws -> RepoGitState {
        try await sendJSON(RepoGitState.self, path: "/api/agents/runs/\(runID)/git", timeout: 10)
    }

    public func draftCommit(runID: String) async throws -> CommitDraftResponse {
        try await sendJSON(CommitDraftResponse.self, path: "/api/agents/runs/\(runID)/commit/draft", method: "POST", payload: [:], timeout: 35)
    }

    public func commitRun(runID: String, message: String, push: Bool) async throws -> CommitResultResponse {
        try await sendJSON(
            CommitResultResponse.self,
            path: "/api/agents/runs/\(runID)/commit",
            method: "POST",
            payload: ["message": message, "push": push],
            timeout: 35
        )
    }

    public func fetchRunIOS(runID: String) async throws -> IOSProjectState {
        try await sendJSON(IOSProjectState.self, path: "/api/agents/runs/\(runID)/ios", timeout: 15)
    }

    public func startIOSInstall(
        runID: String,
        scheme: String?,
        configuration: String = "Debug",
        launch: Bool = true
    ) async throws -> IOSBuildStatus {
        var payload: [String: Any] = [
            "configuration": configuration,
            "launch": launch
        ]
        if let scheme, !scheme.isEmpty { payload["scheme"] = scheme }
        return try await sendJSON(
            IOSBuildStatus.self,
            path: "/api/agents/runs/\(runID)/ios/install",
            method: "POST",
            payload: payload,
            timeout: 20
        )
    }

    public func fetchIOSBuild(buildID: String) async throws -> IOSBuildStatus {
        try await sendJSON(IOSBuildStatus.self, path: "/api/ios/builds/\(buildID)", timeout: 10)
    }

    public func fetchUsage(refresh: Bool = false) async throws -> UsageResponse {
        let qs = refresh ? "?refresh=true" : ""
        return try await sendJSON(UsageResponse.self, path: "/api/usage\(qs)", timeout: 15)
    }

    public func fetchThreads() async throws -> [ThreadSummary] {
        try await sendJSON(ThreadListResponse.self, path: "/api/threads?limit=30", timeout: 12).threads
    }

    public func fetchThread(id: String) async throws -> ThreadDetail {
        try await sendJSON(ThreadDetail.self, path: "/api/threads/\(id)", timeout: 12)
    }

    public func captureVault(title: String, body: String, sourceURL: String? = nil, tags: [String] = []) async throws -> VaultCaptureResponse {
        var payload: [String: Any] = ["title": title, "body": body, "tags": tags]
        if let sourceURL, !sourceURL.isEmpty { payload["source_url"] = sourceURL }
        return try await sendJSON(VaultCaptureResponse.self, path: "/api/vault/capture", method: "POST", payload: payload, timeout: 15)
    }

    public func brainSync(
        prompt: String,
        model: String = "auto",
        playbook: String = "general",
        useVault: Bool = true,
        url: String? = nil,
        imageBase64: String? = nil
    ) async throws -> BrainSyncResponse {
        var payload: [String: Any] = [
            "prompt": prompt,
            "model": model,
            "playbook": playbook,
            "use_vault": useVault
        ]
        if let url, !url.isEmpty { payload["url"] = url }
        if let imageBase64, !imageBase64.isEmpty { payload["image_base64"] = imageBase64 }
        return try await sendJSON(BrainSyncResponse.self, path: "/api/brain/sync", method: "POST", payload: payload, timeout: 120)
    }

    public func streamBrain(
        messages: [[String: String]],
        model: String,
        playbook: String,
        useVault: Bool,
        url: String?,
        imageBase64: String?,
        threadID: String?,
        effort: String = "medium",
        onEvent: @escaping @Sendable (String, String) async -> Void
    ) async throws {
        var payload: [String: Any] = [
            "messages": messages,
            "model": model,
            "playbook": playbook,
            "effort": effort,
            "use_vault": useVault
        ]
        if let url, !url.isEmpty { payload["url"] = url }
        if let imageBase64, !imageBase64.isEmpty { payload["image_base64"] = imageBase64 }
        if let threadID, !threadID.isEmpty { payload["thread_id"] = threadID }
        let body = try JSONSerialization.data(withJSONObject: payload)
        var req = try makeRequest(path: "/api/brain/stream", method: "POST", body: body, timeout: 180)
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        try await consumeSSE(request: req, onEvent: onEvent)
    }

    public func streamRunEvents(
        runID: String,
        afterSeq: Int = 0,
        onEvent: @escaping @Sendable (String, String) async -> Void
    ) async throws {
        var req = try makeRequest(path: "/api/agents/runs/\(runID)/stream?after_seq=\(afterSeq)", timeout: 300)
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        try await consumeSSE(request: req, onEvent: onEvent)
    }

    private func consumeSSE(
        request: URLRequest,
        onEvent: @escaping @Sendable (String, String) async -> Void
    ) async throws {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw HubError.server(0, "Invalid SSE response")
            }
            if http.statusCode == 401 { throw HubError.unauthorized }
            if http.statusCode >= 400 {
                throw HubError.server(http.statusCode, "Stream HTTP \(http.statusCode)")
            }

            // NOTE: Do NOT use `bytes.lines` — Swift's AsyncLineSequence skips blank lines,
            // which breaks SSE event framing (\n\n). Parse raw UTF-8 lines from bytes instead.
            var lineBuffer: [UInt8] = []
            lineBuffer.reserveCapacity(1024)
            var currentEvent = "message"
            var dataLines: [String] = []

            func popEventFromBuffer() -> (String, String)? {
                let rawLine = String(decoding: lineBuffer, as: UTF8.self)
                lineBuffer.removeAll(keepingCapacity: true)
                let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
                if line.hasPrefix(":") { return nil }
                if line.isEmpty {
                    if !dataLines.isEmpty {
                        let joined = dataLines.joined(separator: "\n")
                        let ev = currentEvent
                        dataLines.removeAll(keepingCapacity: true)
                        currentEvent = "message"
                        return (ev, joined)
                    }
                    return nil
                }
                if line.hasPrefix("event:") {
                    currentEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                } else if line.hasPrefix("data:") {
                    dataLines.append(line.dropFirst(5).trimmingCharacters(in: .whitespaces))
                }
                return nil
            }

            for try await byte in bytes {
                if Task.isCancelled { break }
                if byte == 0x0A { // '\n'
                    if let (ev, payload) = popEventFromBuffer() {
                        await onEvent(ev, payload)
                    }
                } else {
                    lineBuffer.append(byte)
                }
            }
            if !Task.isCancelled {
                if !lineBuffer.isEmpty, let (ev, payload) = popEventFromBuffer() {
                    await onEvent(ev, payload)
                }
                if !dataLines.isEmpty {
                    let joined = dataLines.joined(separator: "\n")
                    await onEvent(currentEvent, joined)
                }
            }
        } catch {
            if error is CancellationError { return }
            throw mapNetworkError(error)
        }
    }
}
