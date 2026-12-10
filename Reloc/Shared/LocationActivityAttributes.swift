import ActivityKit

@available(iOS 16.2, *)
struct LocationActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Status: String, Codable {
            case acquiring
            case active
            case unavailable
        }

        var status: Status
        var statusText: String
    }
}
