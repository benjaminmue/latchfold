import Foundation

/// Text aus `Localizable.strings` der App, mit eingesetzten Werten.
func loc(_ key: String, _ arguments: any CVarArg...) -> String {
    let format = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    return arguments.isEmpty ? format : String(format: format, locale: .current, arguments: arguments)
}

/// Text mit einer Anzahl. Einzahl und Mehrzahl haben je einen eigenen Schlüssel.
func loc(_ key: String, count: Int) -> String {
    loc(count == 1 ? key + ".one" : key + ".other", count)
}
