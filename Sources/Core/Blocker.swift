public protocol Blocker {
    func block() throws
    func unblock() throws
}
