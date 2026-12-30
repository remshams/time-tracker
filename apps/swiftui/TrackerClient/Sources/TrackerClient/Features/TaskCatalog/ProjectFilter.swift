/// The only project whose tasks the sidebar shows, or the tasks without a project.
public struct ProjectFilter: Equatable, Sendable {
    /// `nil` for the tasks without a project.
    public let projectID: String?

    public init(projectID: String?) {
        self.projectID = projectID
    }
}
