# PasswordPie

A keyboard-first KeePass password manager for Mac that lives in the menu bar.

**Website: [passwordpie.com](https://passwordpie.com/)**

![PasswordPie open from the menu bar](art/readme-hero.png)

## Download

- [Get PasswordPie on the Mac App Store](https://apps.apple.com/app/passwordpie-password-manager/id6834855606?mt=12). Updates come through the App Store.
- [Download the DMG for Mac](https://github.com/Image-AI-LLC/PasswordPie/releases/latest/download/PasswordPie.dmg). Open the DMG and drag PasswordPie to Applications.

Requires macOS 14 or later on an Apple Silicon Mac. The DMG and the app inside it are signed with Developer ID (Image AI, LLC) and notarized by Apple. Release notes and checksums are on the [releases page](https://github.com/Image-AI-LLC/PasswordPie/releases).

The DMG version keeps itself up to date: once a week a separate updater inside it asks GitHub for a newer release, checks the same signature and notarization, and installs it while PasswordPie is locked. PasswordPie itself opens no network connection. Turn it off under Preferences > General.

## What it does

- Press `⌘\` from any app, type a few letters, and copy: `⌃⌘C` username, `⇧⌘C` password, `⌥⌘C` one-time code
- Reads and writes standard KeePass KDBX 4 files, wherever you keep them. No account, no built-in sync
- Keep the file in a folder that Syncthing, iCloud Drive or Dropbox carries between your Macs: changes made on two Macs are merged item by item, and the earlier version of an item both changed stays in its history
- Two-step codes (TOTP), a password generator, Large Type (`⇧⌘O`), and a pinned window that stays above other apps
- Scan a site's two-step QR code from the browser extension or a screenshot, read on your Mac
- Touch ID unlock, auto-lock, and a clipboard that clears itself
- An optional key file that stays on this Mac, so a database copied from your cloud folder cannot be opened with the password alone
- Imports KeePass 1, 1Password, Bitwarden, Proton Pass and CSV exports
- In the DMG version, AI agents on your Mac (Claude Code, Codex, Antigravity, Grok Build) can run a command with a secret, or sign in on a website in your browser, after you approve with Touch ID: the secret goes to the command or the page, not into the agent's conversation ([docs/AGENTS.md](docs/AGENTS.md)). Moving a folder of `.env` files in: [docs/MIGRATING_DOTENV.md](docs/MIGRATING_DOTENV.md)

More on [passwordpie.com](https://passwordpie.com/). Support: [support@passwordpie.com](mailto:support@passwordpie.com).

## Building

    make install          # direct channel, installs ~/Applications/PasswordPie Dev.app (its own app: docs/CHANNELS.md)
    make mas-dev          # App Store channel, sandboxed, for local testing
    Scripts/release-direct.sh   # signed, notarized DMG (see docs/CHANNELS.md)

Needs Xcode, Homebrew's `argon2`, and Node with `pnpm` for the browser extension (`extension/`, see [its README](extension/README.md)). Channel differences are in [docs/CHANNELS.md](docs/CHANNELS.md).

## License

The source code is licensed under the [PolyForm Noncommercial License 1.0.0](LICENSE): you may use, change and share it for personal and other noncommercial purposes, but not commercially. For a commercial license, write to [support@passwordpie.com](mailto:support@passwordpie.com).

That license covers this source-available code. The PasswordPie app you download from [passwordpie.com](https://passwordpie.com/) or the Mac App Store is free for anyone to install and use, including at work, under the [Terms of Service](https://passwordpie.com/terms-of-service). Two-step codes (TOTP) are free in both versions. Only letting an AI agent hold a standing permission longer than a single session (`8h`, `7d`, or `30d`) in the downloaded app needs PasswordPie Premium.

Copyright (c) 2026 Image AI, LLC.

## Contributing

We are not accepting outside pull requests for now. Bug reports and ideas are welcome as issues or at [support@passwordpie.com](mailto:support@passwordpie.com).

## Credits

Site popularity in search, and the list of sites whose icons are bundled, come from the [Majestic Million](https://majestic.com/reports/majestic-million), licensed under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). The bundled site icons in `Assets/SiteIcons` are the trademarks of their sites' owners, shown only to identify the site an account belongs to; where each came from is listed in [`Assets/SiteIcons/SOURCES.md`](Assets/SiteIcons/SOURCES.md). The icons of the browsers and password managers in Preferences > Import (`Assets/ImportIcons`) are likewise their owners' trademarks, shown only to identify the app a password export comes from, and are listed in [`Assets/ImportIcons/SOURCES.md`](Assets/ImportIcons/SOURCES.md). Argon2 is used under CC0 1.0 / Apache 2.0. The browser extension bundles [jsQR](https://github.com/cozmo/jsQR) under the Apache License 2.0 (notice in `extension/public/THIRD_PARTY_NOTICES.txt`).
