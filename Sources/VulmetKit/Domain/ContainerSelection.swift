import Foundation

public enum ContainerSelection: Hashable, Sendable {
    case wine(String)

    public var id: String {
        switch self {
        case let .wine(path):
            "wine:\(path)"
        }
    }
}
