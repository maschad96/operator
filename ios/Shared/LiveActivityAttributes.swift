import Foundation
#if canImport(ActivityKit)
import ActivityKit

public struct OperatorRunAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public var status: String
        public var phase: String
        public var progress: Double
        public var elapsedSeconds: Int
        public var screenshotCount: Int
        public var dirtyCount: Int
        public var lastLine: String

        public init(
            status: String = "running",
            phase: String = "Executing",
            progress: Double = 0.2,
            elapsedSeconds: Int = 0,
            screenshotCount: Int = 0,
            dirtyCount: Int = 0,
            lastLine: String = ""
        ) {
            self.status = status
            self.phase = phase
            self.progress = progress
            self.elapsedSeconds = elapsedSeconds
            self.screenshotCount = screenshotCount
            self.dirtyCount = dirtyCount
            self.lastLine = lastLine
        }
    }

    public var runId: String
    public var agent: String
    public var repoName: String
    public var promptPreview: String

    public init(runId: String, agent: String, repoName: String, promptPreview: String) {
        self.runId = runId
        self.agent = agent
        self.repoName = repoName
        self.promptPreview = promptPreview
    }
}
#endif
