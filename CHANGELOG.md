# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/).

---

## [5.3.1] - 2026-12-03

### Fixed
- `UnityFramework.xcframework` now declares the device dSYM (`DebugSymbolsPath`), so Xcode includes it in app archives (fixes "The archive did not include a dSYM for the UnityFramework.framework")

### Changed
- `frameworkBuild.sh` passes the dSYM via `-debug-symbols` and validates that its UUID matches the binary

---

## [5.3.0] - 2026-12-03

### Added
- `UnityFramework.xcframework` now includes the arm64 simulator slice (`ios-arm64` + `ios-arm64-simulator`)
- `scripts/patch_unity_export.py` to patch Unity exports reproducibly

### Changed
- Updated to the Unity 6000.0.58f2 export (Data/level2 scene fixed, AR button now shown, iOS 27 fix included)
- `frameworkBuild.sh` rewritten: builds device + simulator, validates, signs and computes the checksum
- Minimum deployment target is now iOS 15.0

### Breaking Changes
- Minimum iOS raised from 14.0 to 15.0 — apps targeting iOS 14 must stay on 5.2.1 or raise their deployment target
- The simulator slice is arm64 only — Intel (x86_64) simulators are not supported

---

[5.3.1]: https://github.com/ettspa/ett-ios-vdtcore-v5-unitymodule/compare/5.3.0...5.3.1
[5.3.0]: https://github.com/ettspa/ett-ios-vdtcore-v5-unitymodule/compare/5.2.1...5.3.0
[5.2.1]: https://github.com/ettspa/ett-ios-vdtcore-v5-unitymodule/releases/tag/5.2.1
