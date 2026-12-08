# Release Scripts

## `release.sh`: ship Clicky as a downloadable DMG

Turns an app you exported from Xcode into a signed, notarized DMG that people can download from the web and open without warnings, and can publish it as a GitHub Release.

It does not build the app. Running `xcodebuild` from the terminal resets the app's permissions on your Mac, so the build happens in Xcode.

### One-time setup

1. Join the Apple Developer Program (paid, yearly). That gives you a Developer ID and notarization.
2. In Xcode, open Settings, then Accounts, sign in with that Apple ID, and under Manage Certificates add a **Developer ID Application** certificate.
3. In the project, select the `leanring-buddy` target, then Signing & Capabilities, and choose your team.
4. Store notarization credentials in your Keychain (make an app-specific password at account.apple.com first):

   ```bash
   xcrun notarytool store-credentials "clicky-notary" --apple-id "you@example.com" --team-id "YOURTEAMID"
   ```

5. Optional: `brew install create-dmg gh`, then `gh auth login`.

### Each release

1. In Xcode, raise the Version (and Build) on the target's General tab.
2. Choose Product, then Archive. When the Organizer opens, choose Distribute App, then **Direct Distribution**. Xcode signs the app with your Developer ID and notarizes it. Wait for it to say the app is ready, then export it to a folder.
3. Run:

   ```bash
   ./scripts/release.sh ~/Desktop/Clicky-export/Clicky.app            # make the notarized DMG
   ./scripts/release.sh ~/Desktop/Clicky-export/Clicky.app --publish  # also publish a GitHub Release
   ```

The DMG lands in `build/release/`. With `--publish` it goes to the Releases page of `Vamsi-027/clicky` (set `GITHUB_RELEASE_REPOSITORY` to change it).

### Free test build (no Apple Developer Program)

Export with Distribute App, then Custom, then Copy App, and run `./scripts/release.sh path/to/Clicky.app --unsigned`. The DMG is not notarized, so on first launch macOS blocks it. People then open System Settings, then Privacy & Security, and click Open Anyway. macOS may also ask for permissions again after every update. Fine for sending a demo, not for a public release.

### Updates

Sparkle is in the project but turned off, and no update feed is set. Before turning it on, generate your own Sparkle key (`generate_keys` from Sparkle's tools), put the public key in `SUPublicEDKey` and your feed address in `SUFeedURL` in `Info.plist`, and publish an `appcast.xml` with each release.
