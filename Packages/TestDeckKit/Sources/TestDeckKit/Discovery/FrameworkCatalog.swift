import Foundation

/// Every tool TestDeck can recognize. Detection is read-only (manifest, lock file, config
/// files, binary presence). Running tests is the job of the framework drivers (step 6+).
public enum FrameworkKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case phpunit, pest, dusk, pestBrowser, cypress, playwright, vitest, jest
    case phpstan, larastan, pint, phpcs, eslint, prettier

    public enum Category: String, Sendable { case testing, browser, codeQuality }
    public enum Ecosystem: String, Sendable { case php, javascript }

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .phpunit: "PHPUnit"
        case .pest: "Pest"
        case .dusk: "Laravel Dusk"
        case .pestBrowser: "Pest Browser"
        case .cypress: "Cypress"
        case .playwright: "Playwright"
        case .vitest: "Vitest"
        case .jest: "Jest"
        case .phpstan: "PHPStan"
        case .larastan: "Larastan"
        case .pint: "Laravel Pint"
        case .phpcs: "PHP_CodeSniffer"
        case .eslint: "ESLint"
        case .prettier: "Prettier"
        }
    }

    public var category: Category {
        switch self {
        case .phpunit, .pest, .vitest, .jest: .testing
        case .dusk, .pestBrowser, .cypress, .playwright: .browser
        case .phpstan, .larastan, .pint, .phpcs, .eslint, .prettier: .codeQuality
        }
    }

    public var ecosystem: Ecosystem {
        switch self {
        case .phpunit, .pest, .dusk, .pestBrowser, .phpstan, .larastan, .pint, .phpcs: .php
        default: .javascript
        }
    }

    /// Packages that indicate the tool (first match wins).
    var packages: [String] {
        switch self {
        case .phpunit: ["phpunit/phpunit"]
        case .pest: ["pestphp/pest"]
        case .dusk: ["laravel/dusk"]
        case .pestBrowser: ["pestphp/pest-plugin-browser"]
        case .phpstan: ["phpstan/phpstan"]
        case .larastan: ["larastan/larastan", "nunomaduro/larastan"]
        case .pint: ["laravel/pint"]
        case .phpcs: ["squizlabs/php_codesniffer"]
        case .cypress: ["cypress"]
        case .playwright: ["@playwright/test"]
        case .vitest: ["vitest"]
        case .jest: ["jest"]
        case .eslint: ["eslint"]
        case .prettier: ["prettier"]
        }
    }

    /// Configuration files looked for at the project root.
    var configFiles: [String] {
        switch self {
        case .phpunit: PHPUnitConfig.fileNames
        case .pest: ["tests/Pest.php"]
        case .dusk: ["tests/DuskTestCase.php", "phpunit.dusk.xml"]
        case .pestBrowser: []
        case .phpstan, .larastan: ["phpstan.neon", "phpstan.neon.dist", "phpstan.dist.neon"]
        case .pint: ["pint.json"]
        case .phpcs: ["phpcs.xml", "phpcs.xml.dist", ".phpcs.xml", ".phpcs.xml.dist"]
        case .cypress: ["cypress.config.js", "cypress.config.ts", "cypress.config.mjs", "cypress.config.cjs", "cypress.json"]
        case .playwright: ["playwright.config.js", "playwright.config.ts", "playwright.config.mjs"]
        case .vitest: ["vitest.config.js", "vitest.config.ts", "vitest.config.mjs", "vitest.config.mts"]
        case .jest: ["jest.config.js", "jest.config.ts", "jest.config.mjs", "jest.config.cjs", "jest.config.json"]
        case .eslint: ["eslint.config.js", "eslint.config.mjs", "eslint.config.cjs", "eslint.config.ts", ".eslintrc", ".eslintrc.js", ".eslintrc.cjs", ".eslintrc.json", ".eslintrc.yml"]
        case .prettier: [".prettierrc", ".prettierrc.json", ".prettierrc.js", ".prettierrc.cjs", ".prettierrc.yml", "prettier.config.js", "prettier.config.mjs", "prettier.config.cjs"]
        }
    }

    /// Executable inside the project, relative to the root (nil for plugins).
    public var binary: String? {
        switch self {
        case .phpunit: "vendor/bin/phpunit"
        case .pest: "vendor/bin/pest"
        case .dusk, .pestBrowser: nil
        case .phpstan, .larastan: "vendor/bin/phpstan"
        case .pint: "vendor/bin/pint"
        case .phpcs: "vendor/bin/phpcs"
        case .cypress: "node_modules/.bin/cypress"
        case .playwright: "node_modules/.bin/playwright"
        case .vitest: "node_modules/.bin/vitest"
        case .jest: "node_modules/.bin/jest"
        case .eslint: "node_modules/.bin/eslint"
        case .prettier: "node_modules/.bin/prettier"
        }
    }
}

/// A tool found in the project.
public struct DetectedFramework: Sendable, Equatable, Identifiable {
    public var kind: FrameworkKind
    public var package: String
    /// Constraint declared in composer.json / package.json.
    public var constraint: String?
    /// Version from the lock file or node_modules; nil when not installed / not locked.
    public var installedVersion: String?
    public var configFiles: [String]
    public var binary: String?
    public var binaryPresent: Bool

    public var id: FrameworkKind { kind }
    public var version: SemanticVersion? { installedVersion.flatMap(SemanticVersion.init) }
}
