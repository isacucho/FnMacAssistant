import Foundation

enum FeedbackLink {
    static let repository = "isacucho/FnMacAssistant"

    static var newIssueURL: URL? {
        var components = URLComponents(string: "https://github.com/\(repository)/issues/new")
        components?.queryItems = [
            URLQueryItem(name: "title", value: "[Feedback] "),
            URLQueryItem(name: "body", value: template)
        ]
        return components?.url
    }

    private static var template: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        return """
        ## What happened

        ## Steps to reproduce
        1.
        2.

        ## What did you expect?

        ## Environment
        - FnMacAssistant: \(version)
        - macOS: \(os)
        - Chip: Apple Silicon

        ## Logs (optional)
        Paste the Console Output from the Patch section or the Console window.
        """
    }
}
