<h1 align="center">AstraPocket (AntigravityPocket)</h1>

<p align="center">
  Mobile AI Coding Agent, On-Device Ubuntu ARM64 Environment, File Manager, and Lightweight IDE for iOS.
</p>

<p align="center">
  <a href="https://github.com/HHNiOS/AntigravityPocket/actions/workflows/build.yml">Build IPA via GitHub Actions</a>
</p>

---

## Overview

**AstraPocket** (`com.hhnios.astrapocket`) is an open-source fork built on top of **[Swipterm](https://github.com/swipt-automation/Swipterm)** by `nekohasekai`, extending the native iOS Linux VM and Ghostty terminal with an integrated **Antigravity AI Agent**, **Ubuntu/Workspace File Manager**, **Mobile Code IDE**, and a **low-RAM PocketTheos** iOS tweak toolchain.

## Key Features

- **Ubuntu ARM64 by Default**: Pre-configured Ubuntu ARM64 provisioning (`SetupDraft`) with automatic setup for **Antigravity CLI (`agy`)** and **Theos (`iPhoneOS14.5.sdk`)**.
- **Agent Tab**:
  - Multi-provider AI chat supporting **Antigravity CLI (`agy`)** (1-tap Google Pro OAuth), **Gemini API**, **OpenAI-compatible endpoints**, and **OpenCode**.
  - On-device tool calling (`run_command` inside Ubuntu, file read/write inside `Documents/Workspace` and Ubuntu).
  - Slash (`/`) skill browser, workspace file attachments, iPhone photo attachments, multi-session chat history, and automatic **English / Vietnamese** UI localization.
- **Files Tab**:
  - Browse both the **Ubuntu** guest filesystem and sandboxed **Workspace** (`Documents/Workspace`).
  - Import files from iPhone, extract `.zip` / `.tar.*` archives, edit text files, open directly in **IDE**, or **Export / Share** any file or folder (`.zip`) back to iPhone **Files**.
- **IDE Tab**:
  - Multi-file tab strip, syntax highlighting (`Logos`, `Swift`, `Obj-C`, `C/C++`, `Python`, `JS/TS`, `Shell`, `Makefile`, `JSON`), synchronized line-number gutter, Undo/Redo, and quick-symbol coding bar.
  - Configurable **font size (`11–22pt`)**, color themes (`Astra Dark`, `Midnight`, `Monokai`, `Nord`), word wrap, tab width, and auto-pair brackets.
  - One-tap **`cd`** button and **Run** trigger that automatically jump into the **Terminal** tab in the active project directory.
- **PocketTheos (Low-RAM ARM64)**:
  - Staged low-RAM installation (`< 150 MB` peak memory) using disk-backed `/var/tmp`, ARM64 `clang` + `ld64.lld` wrapper, `ldid`, and `iPhoneOS14.5.sdk` (with `15.6` / `16.5` options).
- **Terminal Tab**:
  - Native **Ghostty** terminal powered by `libghostty` with full hardware/software keyboard support and optional automatic JIT on sideloaded builds.

## Building & Installation

### Option 1: GitHub Actions (Recommended)

This repository includes [`.github/workflows/build.yml`](.github/workflows/build.yml), which builds `AntigravityPocket-unsigned.ipa` automatically on `macos-latest` (`Xcode 26` / `Swift 6.2`) with SwiftPM and DerivedData caching enabled.

1. Fork or keep this repository **Public** (GitHub Actions `macos-latest` runners are free and unlimited on public repositories).
2. Trigger **Actions → Build AntigravityPocket IPA → Run workflow** (or push to `main`).
3. Download the `AntigravityPocket-unsigned-ipa` artifact and install it using **TrollStore**, **ESign**, **Feather**, or **Sideloadly**.

### Option 2: Local Build on macOS

Requires **Xcode 26+** (Swift 6.2) because upstream dependencies (`SwiptermKit`, `libghostty-spm`) use `swift-tools-version: 6.2` and Swift 6.2 actor isolation.

```bash
git clone https://github.com/HHNiOS/AntigravityPocket.git
cd AntigravityPocket

xcodebuild -project Swipterm.xcodeproj \
  -scheme Swipterm \
  -configuration Release \
  -sdk iphoneos \
  -destination "generic/platform=iOS" \
  -skipPackagePluginValidation \
  -skipMacroValidation \
  -archivePath build/AntigravityPocket.xcarchive \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  SWIPTERM_BUILD_CONDITION=SIDELOAD \
  archive

mkdir -p build/Payload
cp -r build/AntigravityPocket.xcarchive/Products/Applications/*.app build/Payload/
cd build && zip -r AntigravityPocket-unsigned.ipa Payload
```

## Credits & Upstream Attribution

AstraPocket is derived from and powered by the following open-source projects:

- **Original App**: [Swipterm](https://github.com/swipt-automation/Swipterm) by [nekohasekai](https://github.com/nekohasekai) (`i@sekai.icu`)
- **Linux Virtualization & Runtime**: [SwiptermKit](https://github.com/swipt-automation/SwiptermKit)
- **Terminal Rendering**: [libghostty-spm](https://github.com/Lakr233/libghostty-spm) / [Ghostty](https://github.com/ghostty-org/ghostty)
- **Database & Concurrency Backports**: [GRDB.swift](https://github.com/groue/GRDB.swift), [swift-perception](https://github.com/pointfreeco/swift-perception)

## License

This project remains licensed under the **GNU General Public License v3.0 (GPLv3)** in compliance with the upstream [LICENSE](LICENSE).

```text
Original Swipterm Copyright (C) 2026 by nekohasekai <i@sekai.icu>
AstraPocket modifications Copyright (C) 2026 by HHNiOS

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program. If not, see <https://www.gnu.org/licenses/>.

In addition, per the upstream license notice, no derivative work may use
the original "Swipterm" name or imply association with the upstream
application without prior consent.
```
