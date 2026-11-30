import Foundation
import Testing

// MARK: - Localization Catalog Tests
//
// Guards the localization *pipeline* introduced in the l10n-infra slice:
// `DevPulseNative/Resources/Localizable.xcstrings` is the single string catalog
// for the app and the widget extension, `en` is the source language and
// `zh-Hans` is the Chinese localization.
//
// The suite deliberately checks two different kinds of facts:
//
//   * Source-level invariants: every key pairs an English value with a
//     non-empty `zh-Hans` value. Keys, not translations, are the contract — a
//     key without Chinese still renders, it just renders English.
//   * Product-level facts: the *built* app bundle must declare both
//     localizations and must ship the compiled catalog, so
//     `LOCALIZATION_PREFERS_STRING_CATALOGS` and the resource wiring really
//     took effect instead of merely being declared in project.yml.
//
// Scope note: no user-visible string is migrated in this slice (that is a
// later, per-screen effort). The catalog therefore only holds the
// `infrastructure.example.*` scaffolding keys today.

@Suite("Localization Catalog")
struct LocalizationCatalogTests {

    // ────────────────────────────────────────────────────────────────
    // MARK: - Catalog model
    // ────────────────────────────────────────────────────────────────

    struct StringUnit: Decodable {
        let state: String?
        let value: String?
    }

    struct PluralForm: Decodable {
        let stringUnit: StringUnit?
    }

    struct Plural: Decodable {
        let one: PluralForm?
        let other: PluralForm?
    }

    struct Variations: Decodable {
        let plural: Plural?
    }

    struct Localization: Decodable {
        let stringUnit: StringUnit?
        let variations: Variations?
    }

    struct Entry: Decodable {
        let extractionState: String?
        let localizations: [String: Localization]?
    }

    struct Catalog: Decodable {
        let sourceLanguage: String
        let version: String
        let strings: [String: Entry]
    }

    enum CatalogProblem: Error, CustomStringConvertible {
        case untranslated(String)
        case emptyValue(String)

        var description: String {
            switch self {
            case .untranslated(let detail): return detail
            case .emptyValue(let detail): return detail
            }
        }
    }

    // ────────────────────────────────────────────────────────────────
    // MARK: - Fixtures
    // ────────────────────────────────────────────────────────────────

    /// Repository root, derived from this file's compile-time path:
    /// `<root>/DevPulseNative/DevPulseNativeTests/LocalizationCatalogTests.swift`.
    /// Moving this file (or changing the test target's folder depth) requires
    /// updating the three `deletingLastPathComponent()` calls below.
    static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent()  // DevPulseNativeTests
        .deletingLastPathComponent()  // DevPulseNative
        .deletingLastPathComponent()  // repository root

    static let catalogURL =
        repositoryRoot
        .appending(path: "DevPulseNative/Resources/Localizable.xcstrings")

    static let projectFileURL =
        repositoryRoot
        .appending(path: "DevPulseNative/DevPulseNative.xcodeproj/project.pbxproj")

    /// Languages the pipeline promises: English source, Simplified Chinese.
    static let declaredLanguages: Set<String> = ["en", "zh-Hans"]

    static func loadCatalog() throws -> Catalog {
        let data = try Data(contentsOf: catalogURL)
        return try JSONDecoder().decode(Catalog.self, from: data)
    }

    static func value(of unit: StringUnit?, at path: String) throws -> String {
        guard let unit else {
            throw CatalogProblem.emptyValue("\(path): missing string unit")
        }
        if unit.state == "new" {
            throw CatalogProblem.untranslated("\(path): state is 'new' (untranslated)")
        }
        let value = unit.value ?? ""
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CatalogProblem.emptyValue("\(path): empty string unit value")
        }
        return value
    }

    /// Values of a localization, covering both a plain `stringUnit` and the
    /// plural variation block Xcode writes for `%lld`-style strings.
    static func values(of localization: Localization, at path: String) throws -> [String] {
        var collected: [String] = []
        if localization.stringUnit != nil {
            collected.append(try value(of: localization.stringUnit, at: path))
        }
        if let plural = localization.variations?.plural {
            let forms: [(String, PluralForm?)] = [("one", plural.one), ("other", plural.other)]
            var present = 0
            for (name, form) in forms {
                guard let form else { continue }
                present += 1
                collected.append(try value(of: form.stringUnit, at: "\(path).plural.\(name)"))
            }
            guard present > 0 else {
                throw CatalogProblem.emptyValue("\(path): plural variations without forms")
            }
        }
        guard !collected.isEmpty else {
            throw CatalogProblem.emptyValue("\(path): no string unit value")
        }
        return collected
    }

    /// English value for a key: an explicit `en` localization wins, otherwise
    /// the key itself is the English text (`sourceLanguage: en`).
    static func englishValue(for key: String, entry: Entry) throws -> String {
        if let english = entry.localizations?["en"] {
            let values = try values(of: english, at: "key \(key): en")
            return values[0]
        }
        return key
    }

    // ────────────────────────────────────────────────────────────────
    // MARK: - Source-level invariants
    // ────────────────────────────────────────────────────────────────

    @Test("Catalog declares en as source language and is a versioned catalog")
    func catalogHeader() throws {
        let catalog = try Self.loadCatalog()
        #expect(
            catalog.sourceLanguage == "en",
            "sourceLanguage must be 'en', found '\(catalog.sourceLanguage)'"
        )
        #expect(catalog.version == "1.0", "unexpected catalog version '\(catalog.version)'")
    }

    @Test("Every key pairs an English value with a non-empty zh-Hans value")
    func everyKeyIsBilingual() throws {
        let catalog = try Self.loadCatalog()
        var problems: [String] = []

        for (key, entry) in catalog.strings {
            if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                problems.append("empty string key")
                continue
            }
            var languages: Set<String> = []
            if let localizations = entry.localizations {
                languages = Set(localizations.keys)
            }
            let undeclared = languages.subtracting(Self.declaredLanguages)
            if !undeclared.isEmpty {
                problems.append("key \(key): undeclared language(s) \(undeclared.sorted())")
            }
            do {
                _ = try Self.englishValue(for: key, entry: entry)
            } catch {
                problems.append("key \(key): \(error)")
            }
            guard let chinese = entry.localizations?["zh-Hans"] else {
                problems.append("key \(key): missing zh-Hans localization")
                continue
            }
            do {
                _ = try Self.values(of: chinese, at: "key \(key): zh-Hans")
            } catch {
                problems.append("key \(key): \(error)")
            }
        }

        let report = problems.sorted().joined(separator: " | ")
        #expect(problems.isEmpty, "catalog invariants violated (\(problems.count)): \(report)")
        #expect(!catalog.strings.isEmpty, "the catalog must not be empty")
    }

    // ────────────────────────────────────────────────────────────────
    // MARK: - Product-level facts
    // ────────────────────────────────────────────────────────────────

    @Test("Built app bundle declares the en and zh-Hans localizations")
    func builtBundleDeclaresBothLocalizations() {
        let localizations = Set(Bundle.main.localizations)
        #expect(
            localizations.contains("en"),
            "built bundle must declare 'en'; found \(localizations.sorted())"
        )
        #expect(
            localizations.contains("zh-Hans"),
            "built bundle must declare 'zh-Hans'; found \(localizations.sorted())"
        )
    }

    @Test("Compiled catalog resolves every key to its Chinese value")
    func compiledCatalogCarriesChineseValues() throws {
        let catalog = try Self.loadCatalog()
        guard
            let base = Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"),
            let table = NSDictionary(contentsOfFile: base + "/Localizable.strings") as? [String: String]
        else {
            Issue.record("compiled zh-Hans/Localizable.strings is missing from the app bundle")
            return
        }

        var mismatches: [String] = []
        for (key, entry) in catalog.strings {
            guard let chinese = entry.localizations?["zh-Hans"] else { continue }
            guard let expected = try? Self.values(of: chinese, at: "key \(key)") else { continue }
            guard let value = expected.first else { continue }
            if table[key] != value {
                mismatches.append("\(key): built '\(table[key] ?? "<missing>")' != catalog '\(value)'")
            }
        }
        let report = mismatches.sorted().joined(separator: " | ")
        #expect(mismatches.isEmpty, "compiled catalog mismatch: \(report)")
        #expect(
            table.count >= catalog.strings.count,
            "compiled catalog has \(table.count) key(s), catalog has \(catalog.strings.count)"
        )
    }

    @Test("Widget extension ships the same catalog in its own resource phase")
    func widgetExtensionShipsCatalog() throws {
        let catalog = try Self.loadCatalog()
        // Cheap structural proxy for the resource wiring; the compiled-catalog
        // assertions below are the authoritative check.
        let project = try String(contentsOf: Self.projectFileURL, encoding: .utf8)
        let memberships =
            project.components(
                separatedBy: "/* Localizable.xcstrings in Resources */ = {isa = PBXBuildFile"
            ).count - 1
        #expect(
            memberships == 2,
            "Localizable.xcstrings must be in the app and widget resource phases, found \(memberships)"
        )

        guard
            let appex = Bundle.main.builtInPlugInsURL?.appending(path: "DevPulseWidgetExtension.appex"),
            let widgetBundle = Bundle(url: appex),
            let base = widgetBundle.path(forResource: "zh-Hans", ofType: "lproj"),
            let table = NSDictionary(contentsOfFile: base + "/Localizable.strings") as? [String: String]
        else {
            let pluginsPath = Bundle.main.builtInPlugInsURL?.path ?? "<no PlugIns directory>"
            Issue.record(
                Comment(rawValue: "widget extension ships no compiled zh-Hans catalog at " + pluginsPath)
            )
            return
        }
        let missing = catalog.strings.keys.filter { table[$0] == nil }.sorted()
        #expect(missing.isEmpty, "widget catalog is missing key(s): \(missing)")
    }

    @Test("Localization build settings are enabled for app and widget targets")
    func localizationBuildSettingsEnabled() throws {
        let project = try String(contentsOf: Self.projectFileURL, encoding: .utf8)
        for setting in ["SWIFT_EMIT_LOC_STRINGS", "LOCALIZATION_PREFERS_STRING_CATALOGS"] {
            let enabled = project.components(separatedBy: "\(setting) = YES;").count - 1
            let message =
                "\(setting) = YES must cover Debug+Release of both the app and the widget target, "
                + "found \(enabled) occurrence(s)"
            #expect(enabled == 4, Comment(rawValue: message))
        }
    }
}
