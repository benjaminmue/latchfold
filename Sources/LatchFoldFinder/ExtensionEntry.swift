import Foundation

/// Einstieg der Finder-Erweiterung aus Foundation. Nicht in den öffentlichen Headern,
/// aber derselbe Einstieg, den Xcode für Erweiterungen mit `-e _NSExtensionMain` setzt.
@_silgen_name("NSExtensionMain")
private func extensionMain(
    _ argc: Int32,
    _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32

/// Übergibt sofort an `NSExtensionMain`, das die Klasse `FinderSync` aus der Info.plist lädt.
@main
enum ExtensionEntry {
    static func main() {
        exit(extensionMain(CommandLine.argc, CommandLine.unsafeArgv))
    }
}
