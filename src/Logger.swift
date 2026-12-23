/// The community build never writes diagnostic files or evaluates log arguments.
enum QVLogger {
    static func log(_ message: @autoclosure () -> String) {}
}
