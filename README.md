# PrimeDit

Filters Reddit's feeds and tidies its interface. Built for Reddit 2026.38.

- **Feed**: promoted posts, recommendations, NSFW, spoilers, suggestion cards, AI answers, visited posts
- **Filter lists**: keywords, communities, muted users
- **Posts and comments**: awards, vote counts, deleted comments, AutoMod collapse, colored thread lines
- **Interface**: pop-ups and nudges, left menu sections
- **Tabs**: Chat tab, Games tab, launch tab, account switcher, compact tab bar
- **Refresh**: remember Home position, confirm Home and pull-to-refresh reloads
- **Backup and reset** of all settings, cache size and auto-clear
- **FLEX explorer** (fleXD), included in every build

Settings are in Reddit's Settings, under the sparkles button.

The .deb also works injected into an IPA (pyzule, cyan): its sideload fixes turn on only in a
re-signed app.

## Build

Actions → **Build PrimeDit** → Run workflow with the link to a decrypted Reddit IPA.

- **Debug**: IPA with the Compatibility tools, in the `debug` draft release
- **Release** (default branch only): IPA and debs, in a draft release to publish

Release asks for the version; left empty, it is `Version:` in `control`. Release notes are its
section in `CHANGELOG.md`.

## License

Proprietary, free for personal use. See `LICENSE` and `THIRD_PARTY.md`.
