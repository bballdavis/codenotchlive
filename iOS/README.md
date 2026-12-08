# CodeNotchLive iPhone companion

Generate the Xcode project from the repository root with
`xcodegen generate --spec iOS/project.yml`. Open the generated
`iOS/CodeNotchLive.xcodeproj`, select **CodeNotchLive**, and use **Try demo rings**
for a first run.

Generating also writes `Config/Signing.local.xcconfig` (not committed) from the
Apple Development certificate in your keychain, so Xcode builds are signed with
your team with nothing to set in Signing & Capabilities. Edit that file to use a
different team, or delete it to have it detected again.

The guide is maintained in the Docusaurus source under `docs/`.

- [Architecture and Phone Link](../docs/codenotch-live/architecture.md)
- [Build, pair, and test](../docs/codenotch-live/testing.md)
- [Codenotch on your computer](../docs/codenotch-live/codenotch.md)
- [V1 and encrypted push roadmap](../docs/codenotch-live/roadmap.md)
