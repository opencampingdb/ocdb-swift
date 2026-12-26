# Agents working in this repository

Open Camping DB is neutral. Nothing specific to any app, company or person that uses it goes in this repository: not in code, tests, examples, docs, configuration, commit messages, issues or pull requests. Examples use `example-app` and `com.example.app`. The Neutral workflow fails when a file or commit message matches the organisation's list of terms.

This repository holds the Swift package a Connecting app (an app that reads Open Camping DB releases) uses to read them. Keep it generic: a capability one app needs belongs here only when any Connecting app could use it.

## Running the checks

```sh
swift build -Xswiftc -warnings-as-errors
swift test
```

On Linux, install `libsqlite3-dev` and `zlib1g-dev` first. CI also runs the tests on macOS and an iPhone simulator, and builds the example app in `Examples/Nearby`, which is checked by hand on a device or simulator.

Tests build releases from the fixture in `Tests/OpenCampingDBPlacesTests/Fixtures` and serve them from a fake downloader (`Helpers.swift`). Test what a Connecting app sees where you can. `changeset.bin` was made by SQLite's own session extension: `node scripts/make-changeset-fixture.mjs` writes it again.

## Rules for the code

- No outside dependencies. SQLite, zlib and CryptoKit come with Apple's systems. Linux is for CI and development.
- The package answers as `@opencampingdb/places` ([places-js](https://github.com/opencampingdb/places-js)) does. A change to what one does with a release goes in the other: which copy opens, when changesets are taken, when it falls back to the whole database, `olderRelease`, remembered failures, and files only from the release downloads the manifest's database is in.
- The database's tables, layouts and changeset rules are the data repository's (`pipeline/database.py`, `docs/connecting/sqlite-and-changesets.md`). Add a layout to `supportedLayoutVersions` only once the queries read it.
- Check every file against the manifest's `bytes` and `sha256` before using it. Never open a release whose `format_version` is newer than `supportedFormatVersion`, and never let a failed update or an older release replace the last good copy.
- Nothing in a manifest, database or changeset may crash the app: check every length and size, and use no arithmetic that can overflow on a value that was downloaded.
- One fact this version cannot read must not lose the place. Lists of strings are open (`OpenValue`), and the whole record stays on `Place.record`.
- `Generated.swift` comes from the data repository's schema. Do not edit it: run `node scripts/generate-types.mjs <commit of opencampingdb/data>`.

## Versions and publishing

A version is a tag, `<major>.<minor>.<patch>`, on main, which is what Swift Package Manager reads: patch for a fix, minor for a new call, option, field or type, and, before 1.0.0, minor for a breaking change too, saying in the pull request what apps must change. A maintainer pushes tags. Agents do not.
