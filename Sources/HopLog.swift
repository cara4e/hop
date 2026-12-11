import OSLog

enum HopLog {
    private static let subsystem = "org.hop.monitor"

    static let app = Logger(subsystem: subsystem, category: "app")
}
