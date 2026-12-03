# Releasing TestDeck

TestDeck updates itself with Sparkle 2, like AgentDeck. The app reads
`https://github.com/brokenicedev/testdeck/releases/latest/download/appcast.xml`, so the
newest published GitHub Release is always the update feed.

## Once per Mac

- `brew install create-dmg gh` and `gh auth login`.
- Xcode signed in to the team in `DEVELOPMENT_TEAM`, with a Developer ID Application certificate.
- Notary credentials: `xcrun notarytool store-credentials testdeck-notary …`, then
  `export NOTARY_KEYCHAIN_PROFILE=testdeck-notary` (or use Xcode's Direct Distribution, below).
- Sparkle key: `./scripts/generate-sparkle-keys.sh`. It keeps the private key in the Keychain
  (account "testdeck") with a backup in `secrets/sparkle/` (gitignored: store it somewhere safe,
  losing it means users can no longer update). The public key is `SUPublicEDKey` in
  `Resources/Info.plist`. The first signing may ask to allow `sign_update` to use the key.

## Every release

1. Raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` (always higher than the last build) in the project.
2. Commit and push to `main`.
3. Either
   - Xcode › Product › Archive › Distribute App › Direct Distribution, export the app, then
     `./scripts/release-dmg.sh --app <exported>/TestDeck.app --notes "What changed"`, or
   - everything from the terminal: `./scripts/release-dmg.sh --notes "What changed"`.
4. Commit the updated `appcast.xml`.

`--draft` creates the GitHub Release as a draft (not served until published);
`--skip-publish` builds the DMG and the appcast without publishing; `--help` lists every option.
