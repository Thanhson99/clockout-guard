/// Setup progress is stored separately from the attendance cache and preferences.
public enum OnboardingProgress: String, Codable, Sendable {
    case setupPending, completed
}

public enum OnboardingRoute: Equatable, Sendable {
    case welcome, setup, dashboard

    public init(progress: OnboardingProgress?, verifiedProfile: Bool, requiresSignIn: Bool) {
        if requiresSignIn { self = .dashboard }
        else if !verifiedProfile { self = .welcome }
        else { self = progress == .setupPending ? .setup : .dashboard }
    }

    /// A previously configured profile keeps its settings after reauthentication.
    public var progressAfterVerifiedSave: OnboardingProgress? {
        self == .welcome ? .setupPending : nil
    }
}
