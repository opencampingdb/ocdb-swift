# Open Camping DB for Swift

Read [Open Camping DB](https://github.com/opencampingdb/data) releases on iPhone, iPad and Mac. The package downloads the latest release, checks it, keeps a copy on the device, updates it only when a new release is out, and answers the common questions a Connecting app (an app that reads Open Camping DB releases) asks: what is near this point, what is this place, what do I call it, and what attribution do I show. It works offline once it has a copy.

It does in Swift what [`@opencampingdb/places`](https://github.com/opencampingdb/places-js) does in JavaScript, on the release's SQLite database. It has no dependencies.

## Install

iOS 16 or macOS 13, and Swift 6 (Xcode 16) or later. In Xcode, choose **File > Add Package Dependencies** and enter `https://github.com/opencampingdb/ocdb-swift`, or in `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/opencampingdb/ocdb-swift", from: "0.1.0"),
],
targets: [
    .target(name: "ExampleApp", dependencies: [.product(name: "OpenCampingDBPlaces", package: "ocdb-swift")]),
]
```

## Quickstart

```swift
import OpenCampingDBPlaces

let places = try await Places.open()
for near in try places.near(latitude: -33.87, longitude: 151.21, radiusKm: 30, groups: [.overnight], limit: 5) {
    print(near.place.displayName.text, near.distanceKm)
}
print(places.attribution)
```

Keep one `Places` for the life of the app. [`Examples/Nearby`](Examples/Nearby) is a small SwiftUI app: places near a point, a place page, the attribution, and offline use.

## Ship a copy in your app

Releases are published on GitHub only. An app that relies on downloading at its first launch shows nothing when GitHub is down or the phone is offline, so ship a release inside the app. Before you build a version, run this in a clone of this repository:

```sh
swift run ocdb-bundle path/to/YourApp/Release
```

It writes `manifest.json` and `ocdb.sqlite.gz` (about 23 MB), checked against the manifest. Add both to your app target, and pass them when you open:

```swift
let bundled = BundledRelease(
    manifest: Bundle.main.url(forResource: "manifest", withExtension: "json")!,
    database: Bundle.main.url(forResource: "ocdb.sqlite", withExtension: "gz")!
)
let places = try await Places.open(bundled: bundled) { result in
    if result.status == .updated { Task { @MainActor in showPlacesAgain() } }
}
```

An app that ships a release passes the data on, so its licences screen must carry the data's licence: see [Licences](https://github.com/opencampingdb/data/blob/main/docs/connecting/licence.md).

The first launch unpacks it to the app's own folder, which takes a second or so. Later launches open that copy at once.

## Updates

With a copy on the device, `open` answers at once and then checks for a newer release without making you wait, at most once an hour. When there is one, it is swapped in and `onUpdate` hears of it: the same `Places` now answers from the new release, so show it again. With no copy at all, `open` downloads the whole database and waits for it.

An update usually downloads a few kilobytes of changes (a changeset), applies them to a copy of the database and checks the result. When there is no path of changesets from the open release, or they do not apply, it downloads the whole database. The open copy is never written while the app reads it, and stays until the new one has been checked. So an update needs room for a second copy, about 165 MB, for a moment.

Call `await places.update()` to check at any time. Once a day is plenty. It never throws: it answers an `UpdateResult`.

| `status` | |
| --- | --- |
| `.upToDate` | The latest release is already open. |
| `.updated` | A new release is open. `stored` is false when it could not be kept, for example on a full disk, so the next launch starts from the older copy. |
| `.olderRelease` | The manifest names a release older than the open one, so nothing changed. The app never moves back. |
| `.formatUnsupported` | The release needs a newer version of this package. The last good copy stays open. |
| `.failed` | See `reason`: `.network`, `.manifest`, `.checksum`, `.gunzip`, `.parse` or `.storage`. The last good copy stays open. |

Calls made while a check runs share it. Cancelling the calling task stops the check, unless another call, or the check `open` started, is waiting for it too. Letting go of the `Places` stops any check.

## Attribution

Every screen that shows Open Camping DB data, including a map, a list or a place page, must show the attribution line where people can see it without looking for it. `places.attribution` gives the open release's line and `Attribution.links` the pages it should link to. The data is under the ODbL 1.0. See [Attribution](https://github.com/opencampingdb/data/blob/main/docs/connecting/attribution.md) and [Licences](https://github.com/opencampingdb/data/blob/main/docs/connecting/licence.md).

## API

### `Places.open(...)`

| Parameter | Default | |
| --- | --- | --- |
| `folder` | a folder in Application Support | Where the release is kept. Pass one used for nothing else: the package removes its own leftovers there (files named `ocdb-*.db`, `download-*` and `changeset-*`) and leaves the whole folder out of device backups. Keep one `Places` per folder at a time, and do not share a folder between an app and its extensions. |
| `bundled` | none | A release shipped in the app. The newer of it and the stored copy opens: the stored one when either's time cannot be read. |
| `checksForUpdates` | `true` | Whether to check after opening. With `false`, nothing is fetched unless there is no copy at all. |
| `manifestURL` | the latest release's manifest | Must be https. |
| `downloader` | `URLSessionDownloader()` | Makes the requests. Pass `URLSessionDownloader(session:)` for a session of your own, such as one that waits for Wi-Fi, or your own `ReleaseDownloader`. |
| `onUpdate` | none | Called on no particular thread each time a check finishes. |
| `rewriteURL` | none | Changes each data file's url before it is fetched, for example to go through your own server. |

It throws `OpenError`, with a `reason`, when there is no copy and none could be downloaded.

### `Places`

| | |
| --- | --- |
| `near(latitude:longitude:radiusKm:kinds:groups:limit:)` | Places within `radiusKm` (25) of a point, nearest first, at most `limit` (50). |
| `get(_:)` | The place with this id. A merged id leads to the place it was merged into. Nil when the id was removed. |
| `resolveID(_:)` | The id a stored id points at now, or nil when it was removed. Use it to move a saved favourite or note. |
| `count()`, `all()` | How many places there are, and every one. `all()` is slow and takes a lot of memory: use `near` and `get`. Like `near`, it leaves out a place whose record cannot be read, which no release should hold. |
| `info`, `dataVersion`, `attribution` | The open release. |
| `update()`, `lastUpdate` | See [Updates](#updates). |

The calls that read places are synchronous and may be made from any thread. They throw `PlacesError`.

### `Place`

`place.displayName` is what to show: the place's name, else its Label, else its kind's label, with `source` saying which. About half of all places have no name. Show a Label ("Campground by Black Bobs Creek") as a description, never as the place's name, and never send it back in a report as a name.

`place.facts` holds what is known. **A fact that is nil is not known: never show it as no, and never as safe.** `place.factSources` says where each came from, by its name in the release: show a fact whose source is `.rule` as what is usual for that kind of place, not as something anyone reported.

Kinds, sources and other lists may gain values in any release. Each is a type that takes any string (`OpenValue`), so a new one never stops a place from being read, and a `switch` over one needs a `default`. A place of a kind you do not know still has a `group` and a `displayName`. The whole record, with anything this version does not know, is JSON in `place.record`.

## What is checked

- Every download is checked against the size and SHA-256 in the manifest before it is used.
- The database and changesets are fetched only from the release downloads the manifest's database is in: https, the same host, and under the same path. Redirects are followed only to https. A changeset listed anywhere else is ignored. Trust in the manifest itself rests on its https address.
- A changeset is applied only when every change finds the exact row it was made from, in one transaction, on a copy.
- A release of a newer `format_version` than the package reads, or of another database layout, is refused, and the last good copy stays open.

A copy shipped in the app is not checked against a SHA-256, as it is inside the app's own signature. Its release row is.

The package makes no requests but those for the manifest and the files it names, and sends nothing about the user.

## Reporting problems

Open an issue on [opencampingdb/ocdb-swift](https://github.com/opencampingdb/ocdb-swift/issues) for a problem with this package. For a problem with the data itself, open one on [opencampingdb/data](https://github.com/opencampingdb/data/issues).

## Licence

The package is under the Apache License 2.0. The data it reads is under the ODbL 1.0, with contents under the DbCL 1.0: see the [data repository](https://github.com/opencampingdb/data).
