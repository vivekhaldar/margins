import Foundation
@testable import MarginsCore

func runThemeLoadingTests() {
    test("ThemeColor.parse expands short forms and reads alpha") {
        let short = ThemeColor.parse("#0F8")
        check(short == ThemeColor.RGBA(red: 0, green: 1, blue: 136.0 / 255, alpha: 1), "#RGB expands each digit")
        let alpha = ThemeColor.parse("  #FF000080\n")
        check(alpha?.red == 1 && alpha?.green == 0 && abs((alpha?.alpha ?? 0) - 128.0 / 255) < 1e-9, "#RRGGBBAA with whitespace")
        check(ThemeColor.parse("#abcdef") == ThemeColor.parse("#ABCDEF"), "hex is case-insensitive")
        check(ThemeColor.parse("#") == nil && ThemeColor.parse("") == nil, "empty values rejected")
        check(ThemeColor.parse("#1234") == nil && ThemeColor.parse("#1234567") == nil, "4- and 7-digit forms rejected")
        check(ThemeColor.parse("#12 456") == nil && ThemeColor.parse("#+12345") == nil, "non-hex characters rejected")
        check(ThemeColor.relativeLuminance("#FFFFFF") == 1 && ThemeColor.relativeLuminance("#000000") == 0, "luminance extremes")
        check(ThemeColor.relativeLuminance("red") == nil && ThemeColor.contrastRatio("#FFF", "nope") == nil, "invalid input yields nil")
        check(ThemeColor.contrastRatio("#777777", "#777777") == 1, "identical colors have 1:1 contrast")
        check(ThemeColor.contrastRatio("#000", "#FFF") == ThemeColor.contrastRatio("#FFF", "#000"), "contrast is symmetric")
    }

    test("Built-in default theme is complete, readable and matches its id") {
        let theme = MarginsTheme.builtInDefault
        check(theme.id == MarginsTheme.defaultID && theme.name == "Warm Editorial", "identity")
        for scheme in ThemeColorScheme.allCases {
            let palette = theme.palette(for: scheme)
            check(palette?.isComplete == true, "\(scheme) palette defines every token")
            check(palette?.invalidTokens.isEmpty == true, "\(scheme) palette tokens are valid hex")
            let ratio = ThemeColor.contrastRatio(palette?["ink"] ?? "", palette?["sheetBg"] ?? "") ?? 0
            check(ratio >= 7, "\(scheme) ink on sheet meets WCAG AAA (\(ratio))")
        }
    }

    test("ThemeLoader.decode errors and warnings") {
        func error(_ json: String) -> ThemeLoadError? {
            do { _ = try ThemeLoader.decode(Data(json.utf8)); return nil } catch { return error as? ThemeLoadError }
        }
        if case .malformed(let detail)? = error("{not json") {
            check(!detail.isEmpty && detail.count <= 200, "malformed detail is bounded")
        } else { check(false, "malformed JSON reports .malformed") }
        if case .malformed? = error(#"{"name":"No id","light":{}}"#) { check(true, "missing id key is malformed") } else {
            check(false, "missing id key is malformed")
        }
        check(error(#"{"id":"  ","name":"Blank","light":{}}"#) == .missingIdentity, "whitespace id is missing identity")
        check(error(#"{"id":"x","name":"","dark":{}}"#) == .missingIdentity, "empty name is missing identity")
        check(error(#"{"id":"x","name":"X"}"#) == .noPalettes, "no palettes")
        check(ThemeLoadError.noPalettes.description.contains("neither"), "error descriptions are readable")
        check(ThemeLoadError.missingIdentity.description.contains("id or name"), "identity description")

        let json = ##"{"id":" both ","name":" Both ","light":{"ink":"#000","accent":"orange"},"dark":{"ink":"bad","line":"#111111"}}"##
        let (theme, warnings) = try ThemeLoader.decode(Data(json.utf8))
        check(theme.id == "both" && theme.name == "Both", "id and name are trimmed")
        check(warnings.count == 2, "one warning per palette with invalid tokens")
        check(warnings.contains { $0.hasPrefix("light") && $0.contains("accent") }, "light warning names the token")
        check(warnings.contains { $0.hasPrefix("dark") && $0.contains("ink") }, "dark warning names the token")
        check(theme.light?["accent"] == nil && theme.light?["ink"] == "#000", "invalid light token dropped, valid kept")
        check(theme.dark?["ink"] == nil && theme.dark?["line"] == "#111111", "invalid dark token dropped, valid kept")
        let unknown = try ThemeLoader.decode(Data(##"{"id":"u","name":"U","light":{"notAToken":"#000"}}"##.utf8))
        check(unknown.warnings.isEmpty && unknown.theme.light?.tokens.isEmpty == true, "unknown token names are ignored silently")
    }

    test("ThemeLoader.loadDirectory filters, orders and de-duplicates") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-themes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(##"{"id":"dup","name":"First","light":{}}"##.utf8).write(to: dir.appendingPathComponent("a.json"))
        try Data(##"{"id":"dup","name":"Second","light":{}}"##.utf8).write(to: dir.appendingPathComponent("b.JSON"))
        try Data(##"{"id":"warn","name":"Warn","dark":{"ink":"zz"}}"##.utf8).write(to: dir.appendingPathComponent("c.json"))
        try Data("{".utf8).write(to: dir.appendingPathComponent("d.json"))
        try Data(##"{"id":"txt","name":"Txt","light":{}}"##.utf8).write(to: dir.appendingPathComponent("e.txt"))
        var logs: [String] = []
        let themes = ThemeLoader.loadDirectory(dir) { logs.append($0) }
        check(themes.map(\.id) == ["dup", "warn"], "only .json files load, first duplicate wins, sorted by file name")
        check(themes.first?.name == "First", "file-name order decides duplicates")
        check(logs.contains { $0.hasPrefix("b.JSON") && $0.contains("duplicate") }, "duplicate logged with file name")
        check(logs.contains { $0.hasPrefix("c.json") && $0.contains("invalid hex") }, "warnings logged with file name")
        check(logs.contains { $0.hasPrefix("d.json") && $0.contains("malformed") }, "malformed file logged")
        check(!logs.contains { $0.hasPrefix("e.txt") }, "non-JSON files are skipped silently")
        let missing = ThemeLoader.loadDirectory(dir.appendingPathComponent("missing")) { logs.append($0) }
        check(missing.isEmpty, "missing directory yields no themes")
    }

    test("ThemeCatalog.merge ordering, shadowing and lookup") {
        let zeta = MarginsTheme(id: "zeta", name: "zeta", light: ThemePalette())
        let alpha = MarginsTheme(id: "alpha", name: "Alpha", light: ThemePalette())
        let custom = MarginsTheme(id: MarginsTheme.defaultID, name: "Custom Default", light: ThemePalette())
        var logs: [String] = []
        let merged = ThemeCatalog.merge(builtIn: [zeta, custom, alpha],
                                        user: [MarginsTheme(id: "user-b", name: "beta", dark: ThemePalette()),
                                               MarginsTheme(id: "user-a", name: "Apple", dark: ThemePalette()),
                                               MarginsTheme(id: "alpha", name: "Imposter", dark: ThemePalette())]) { logs.append($0) }
        check(merged.map(\.id) == [MarginsTheme.defaultID, "alpha", "zeta", "user-a", "user-b"],
              "default first, built-ins by name, then users by case-insensitive name")
        check(merged.first?.name == "Custom Default", "a bundled default replaces the in-code fallback")
        check(logs.count == 1 && logs[0].contains("'alpha'"), "user theme shadowing a built-in is logged and dropped")

        let empty = ThemeCatalog.merge(builtIn: [], user: [])
        check(empty == [.builtInDefault], "empty catalog still has the built-in default")
        check(ThemeCatalog.theme(id: "user-a", in: merged).name == "Apple", "lookup by id")
        check(ThemeCatalog.theme(id: "nope", in: merged).name == "Custom Default", "unknown id falls back to the catalog default")
        check(ThemeCatalog.theme(id: "nope", in: [zeta]) == .builtInDefault, "catalog without a default falls back to built-in")
    }
}
