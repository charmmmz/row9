import AppIntents
import ActivityKit

struct TransferIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "暂停或继续下载"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "实时活动") var activityID: String
    @Parameter(title: "继续下载") var resume: Bool

    init() {}
    init(activityID: String, resume: Bool) {
        self.activityID = activityID
        self.resume = resume
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if ROW9_APP
        try await LiveActivityController.control(activityID: activityID, resume: resume)
        #endif
        return .result()
    }
}
