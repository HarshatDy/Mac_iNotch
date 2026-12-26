/// True only in the Testing build configuration, which the unit tests run in. It has its own bundle
/// identifier (com.harshat.NotchWidget.testing), so tests never read or change the real app's data.
enum AppEnv {
    #if TESTING
    static let isTesting = true
    #else
    static let isTesting = false
    #endif
}
