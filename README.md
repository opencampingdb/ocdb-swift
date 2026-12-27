# Open Camping DB for Swift

Read [Open Camping DB](https://github.com/opencampingdb/data) releases on iPhone, iPad and Mac, and send what travellers and owners say about the places in them. The package is in beta: calls may still change between minor versions.

| Library | What it does | In JavaScript |
| --- | --- | --- |
| `OpenCampingDBPlaces` | Reads the data, offline too | [`@opencampingdb/ocdb-js/places`](https://github.com/opencampingdb/ocdb-js/blob/main/docs/places.md) |
| `OpenCampingDBFeedback` | Sends reports, reviews, checks and photos: see [Send feedback](#send-feedback) | [`@opencampingdb/ocdb-js/feedback`](https://github.com/opencampingdb/ocdb-js/blob/main/docs/feedback.md) |

Each does in Swift what the JavaScript package does. Neither has any dependencies.

`OpenCampingDBPlaces` downloads the latest release, checks it, keeps a copy on the device, updates it only when a new release is out, and answers the common questions a Connecting app (an app that reads Open Camping DB releases) asks: what is near this point, what is this place, what do I call it, and what attribution do I show. It works offline once it has a copy.

## Install

iOS 16 or macOS 13, and Swift 6 (Xcode 16) or later. In Xcode, choose **File > Add Package Dependencies** and enter `https://github.com/opencampingdb/ocdb-swift`, or in `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/opencampingdb/ocdb-swift", from: "0.1.0-beta.1"),
],
targets: [
    .target(name: "ExampleApp", dependencies: [
        .product(name: "OpenCampingDBPlaces", package: "ocdb-swift"),
        .product(name: "OpenCampingDBFeedback", package: "ocdb-swift"), // only to send feedback
    ]),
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

With a copy on the device, `open` answers at once and then checks for a newer release without making you wait, at most once an hour, or once a day after a check that found the disk full or could not store the release. When there is one, it is swapped in and `onUpdate` hears of it: the same `Places` now answers from the new release, so show it again. With no copy at all, `open` downloads the whole database and waits for it.

An update usually downloads a few kilobytes of changes (a changeset), applies them to a copy of the database and checks the result. When there is no path of changesets from the open release, or one is damaged or does not apply, it downloads the whole database. The open copy is never written while the app reads it, and stays until the new one has been checked. So an update needs room for a second copy, about 165 MB, for a moment.

When a read finds the copy on the device damaged, it throws, and the next `update()` or launch that checks downloads the whole database again, or takes the one shipped in the app when it is the same release.

Call `await places.update()` to check at any time. Once a day is plenty. It never throws: it answers an `UpdateResult`.

| `status` | |
| --- | --- |
| `.upToDate` | The latest release is already open. |
| `.updated` | A new release is open. `stored` is false when it could not be kept, for example on a full disk, so the next launch starts from the older copy. |
| `.ready` | Only with `holdsUpdates`: a new release has been stored and waits for `swapIn()`. `waitingVersion` names it. |
| `.olderRelease` | The manifest names a release older than the open one, so nothing changed. The app never moves back. |
| `.formatUnsupported` | The release needs a newer version of this package. The last good copy stays open. |
| `.failed` | See `reason`: `.network`, `.manifest`, `.checksum`, `.gunzip`, `.parse` or `.storage`. The last good copy stays open. |

`update(knownDataVersion:)` takes the newest release the app has heard of, such as the one an intake's recent list names. When that is the newest one the package has, open or waiting, it makes no request, unless a read has found that copy damaged.

Calls made while a check runs share it. Cancelling the calling task stops the check, unless another call, or the check `open` started, is waiting for it too. Letting go of the `Places` stops any check.

### When a new release swaps in

By default a newer release takes the open one's place as soon as it is checked and stored. To choose the moment, for example so a list does not change under a person's finger, open with `holdsUpdates: true`:

```swift
// When the app goes to the background, or the person leaves the map:
if places.swapIn() { showPlacesAgain() }
```

A check that gets a newer release then answers `.ready`, and every read goes on answering from the open one until `swapIn()`. That answers `false` when none waits, and no check or `onUpdate` follows it. One newer still takes the place of the one that waits. The next launch opens the newest, swapped in or not, and the first download of all opens at once. When a read has found the open copy damaged, the next check swaps in the release that waits, or the one it downloads, at once and answers `.updated`. It answers `.ready` when it swapped one in and then found a newer one, which now waits. Whatever it answers, also when it then fails, its `dataVersion` names the release that is open now. While one waits, a second database of about 150 MB is on disk.

## Attribution

Every screen that shows Open Camping DB data, including a map, a list or a place page, must show the attribution line where people can see it without looking for it. `places.attribution` gives the open release's line and `Attribution.links` the pages it should link to. The data is under the ODbL 1.0. See [Attribution](https://github.com/opencampingdb/data/blob/main/docs/connecting/attribution.md) and [Licences](https://github.com/opencampingdb/data/blob/main/docs/connecting/licence.md).

Where space is tight, such as a map corner or a bar fixed below a list, a phone app may show `© OpenStreetMap contributors, Open Camping DB` instead, if tapping it opens a credits screen in the app with the full line and what [A short line in phone apps](https://github.com/opencampingdb/data/blob/main/docs/connecting/attribution.md#a-short-line-in-phone-apps) lists. A place page, a website and anything that can't be tapped show the full line.

## API

### `Places.open(...)`

| Parameter | Default | |
| --- | --- | --- |
| `folder` | a folder in Application Support | Where the release is kept. Pass one used for nothing else: the package removes its own leftovers there (files named `ocdb-*.db`, `download-*` and `changeset-*`) and leaves the whole folder out of device backups. Keep one `Places` per folder at a time, and do not share a folder between an app and its extensions. |
| `bundled` | none | A release shipped in the app. The newer of it and the stored copy opens: the stored one when either's time cannot be read. |
| `checksForUpdates` | `true` | Whether to check after opening. With `false`, nothing is fetched unless there is no copy at all. |
| `downloadsWhenMissing` | `true` | Whether to download the latest release when there is no copy at all. With `false`, `open` throws an `OpenError` whose reason is `.noCopy` instead. With `checksForUpdates` `false` too, `open` makes no request. |
| `holdsUpdates` | `false` | Whether a newer release waits for `swapIn()`. See [When a new release swaps in](#when-a-new-release-swaps-in). |
| `own` | none | The app's own places and edits, laid over the release from the start. See [Your own places and edits](#your-own-places-and-edits). |
| `manifestURL` | the latest release's manifest | Must be https. |
| `downloader` | `URLSessionDownloader()` | Makes the requests. Pass `URLSessionDownloader(session:)` for a session of your own, such as one that waits for Wi-Fi, or your own `ReleaseDownloader`. |
| `onUpdate` | none | Called on no particular thread each time a check finishes. |
| `rewriteURL` | none | Changes each data file's url before it is fetched, for example to go through your own server. |

It throws `OpenError`, with a `reason`, when there is no copy and none could be, or was to be, downloaded.

### `Places`

| | |
| --- | --- |
| `near(latitude:longitude:radiusKm:kinds:groups:where:limit:includeClosed:)` | Places within `radiusKm` (25) of a point, nearest first, at most `limit` (50). |
| `along(_:withinKm:fromKm:kinds:groups:where:limit:includeClosed:)` | Places within `withinKm` (5) of a route, in the order a traveller passes them, at most `limit` (100). Give it the detailed line your routing service answers, as `Location`s. `distanceKm` is a straight line to the route, and `alongKm` how far along it. With `fromKm`, it looks only at the route from that far along, such as from where the traveller is. |
| `search(_:near:bounds:kinds:groups:where:limit:includeClosed:)` | Places by name, best match first, at most `limit` (20). See [Search by name](#search-by-name). |
| `countSearch(_:bounds:kinds:groups:where:includeClosed:)` | How many places a search matches, and how many more `kinds`, `groups` and `where` hide. |
| `list(bounds:kinds:groups:where:includeClosed:)` | Every place in a box, or the whole release, in brief for a map or a list. See [Maps and counts](#maps-and-counts). |
| `counts(of:bounds:kinds:groups:where:includeClosed:)` | How many places there are, by kind and by fact, and how many more only do not say. See [Maps and counts](#maps-and-counts). |
| `get(_:)` | The place with this id. A merged id leads to the place it was merged into. Nil when the id was removed. |
| `resolveID(_:)` | The id a stored id points at now, or nil when it was removed. Use it to move a saved favourite or note. |
| `count()`, `all()` | How many places there are, closed ones too, and every one. `all()` is slow and takes a lot of memory: use `near` and `get`. Like `near`, it leaves out a place whose record cannot be read, which no release should hold. |
| `info`, `dataVersion`, `attribution` | The open release. |
| `released(_:)` | The place as the release has it, without the app's own data. |
| `setOwn(_:)` | Lays the app's own places and edits over the release. See [Your own places and edits](#your-own-places-and-edits). |
| `update(knownDataVersion:)`, `lastUpdate` | See [Updates](#updates). |
| `swapIn()`, `waitingVersion` | See [When a new release swaps in](#when-a-new-release-swaps-in). |

`near`, `along`, `search`, `countSearch`, `list` and `counts` leave out places whose `status` is `.closed`. Pass `includeClosed: true` to have them too, for example to let someone report that one has opened again. `get(_:)` always answers them, so a saved favourite that has closed still opens: check its `status`. Places that are `.reportedClosed` or `.temporarilyClosed` are never left out: show a warning with them. Before 0.1.0-beta.3 `near`, `along` and `search` answered closed places as well.

The calls that read places are synchronous and may be made from any thread. They throw `PlacesError`.

### Search by name

```swift
let found = try places.search("lake epp", near: Location(lat: -36.9, lon: 144.6))
```

Every word typed must start a word of the place's name, Label, kind, suburb, nearest town or state, in any order, so "dump point broome" finds the dump points there. Capitals, accents and punctuation do not matter, "Mt" finds "Mount", and "BIG4" finds "Big 4". A match on the whole name comes first, then a name that starts with the text, a name with every word in it, a Label, and the rest. With `near`, the nearest of matches as good as each other comes first.

The first search of a release reads the words of every place, which takes a second or so, so call it off the main thread. Searches made meanwhile wait for it, each holding its thread. To have it done before anyone types, call `search("")` once in the background after opening and after each update. Later ones take milliseconds.

### Filters

```swift
let stops = try places.near(
    latitude: -33.87, longitude: 151.21, radiusKm: 100, groups: [.overnight],
    where: Where(cost: .free, has: [.toilets], vehicle: .caravan, roads: .twoWheelDrive)
)
```

`where` narrows `near`, `along`, `search`, `countSearch`, `list` and `counts`. Every filter given must hold. Many places do not say everything, and a missing fact means not known, never no. So each filter has a rule for a place that does not say:

| Filter | Lets through | A place that does not say |
| --- | --- | --- |
| `cost: .free` or `.paid` | `.free` takes in payment by donation. | Left out |
| `dogs: .allowed` or `.notAllowed` | `.allowed` is yes, on a lead, or seasonal when `month` (1 to 12, default this month) is in the place's months. | Left out, as is a seasonal place whose months are not known |
| `has: [.toilets, .showers]` | Places that say yes to every fact named. | Left out |
| `hasNot: [.crocodiles]` | Leaves out places that say yes to any fact named. | Kept |
| `vehicle: .tent`, `.camperTrailer`, `.caravan`, `.motorhome` or `.bigRig` | Leaves out places that say they do not take it. One that says nothing about a camper trailer, motorhome or big rig is read by what it says about caravans. | Kept |
| `roads: .twoWheelDrive` | Leaves out places that say they need an AWD or 4WD and, with `vehicle` other than a tent, those that take only off-road caravans. | Kept |
| `minNights: 2` | Leaves out places whose stay limit is shorter than this many nights. A limit of 12 to 24 hours is one night. | Kept |
| `nearWater: .init(.beach, withinM: 500)` | Places measured to be that near a `.beach` (bays too), `.water` (a named river, creek or lake), a `.boatRamp`, or `.any` of these or swimming. | Left out |
| `states: ["NSW", "ACT"]` | Places in these states and territories. | Left out |
| `ids`, `notIDs` | Only, or all but, the places with these ids, such as a person's own list. Pass saved ids through `resolveID` first, so a place that has since been merged is found under its new id. | |
| `confirmedOnly: true` | Leaves out places a traveller added, or another source lists, that nobody has found there yet. | Kept |

- `includeUnknown: [.cost, .dogs, .has]` names the filters, of `cost`, `dogs` and `has`, that also let in places that do not say. Show then which of them do not.
- **A place that passes may only not say.** `hasNot`, `vehicle`, `roads` and `minNights` leave out what is known not to fit, no more. Never show a place as suitable or safe because it passed them.
- `cost`, `dogs`, `has`, `hasNot`, `vehicle`, `roads`, `minNights` and `nearWater` narrow places to stay (the `.overnight` group) only. Other places, such as dump points, pass them. Pass `groups: [.overnight]` to leave those out.
- `withinM` may be up to 5,000, or 300 for `.water`: the release measures no further. It measures bays and lakes only to 300 m and rivers to 200 m, so past that `.any` and `.beach` find only more beaches and boat ramps.
- A value that makes no sense throws `PlacesError.invalidArgument`.

### Maps and counts

```swift
let filters = Where(cost: .free)
let pins = try places.list(bounds: Bounds(south: -34.2, west: 150.5, north: -33.4, east: 151.4), groups: [.overnight], where: filters)
let counts = try places.counts(of: [.toilets, .showers], groups: [.overnight], where: filters)
```

- `list` gives a `PlaceSummary` for each place, by id: what a map or list shows, and its own `displayName`. Read the rest with `get(_:)` when a person opens the place. Without `bounds` it covers the whole release, and there is no limit.
- Show what a brief place says of itself: `standing` `.shown` is a place nobody has found there yet, `status` may be `.reportedClosed` or `.temporarilyClosed`, and `entry` may be `.permit` or `.private`.
- `Bounds` is in degrees. When `west` is more than `east`, the box crosses longitude 180.
- `counts` gives `total`, as many as `list`; `unknown`, how many more there would be with every filter in `includeUnknown`; `byKind`; and `byFact`, with how many places say yes, say no and do not say for each fact asked about.
- Call them off the main thread: over the whole release they take a second or more on a phone.

### Your own places and edits

An app often has places and changes of its own: one a person just added, a correction sent and not in the data yet, a place somebody chose to hide. Give them to `setOwn` and every read answers with them, `counts`, `search` and `count()` included.

```swift
try places.setOwn(OwnData(
    places: [OwnPlace(id: "local_1", kind: .freeCamp, location: Location(lat: -35.1, lon: 149.2), name: "Creek Flat", facts: ["toilets": true])],
    edits: [
        PlaceEdit(id: "ocdb_01J00000000000000000000001", changes: ["name": "New name", "facts": ["showers": true, "fee": nil]]),
        PlaceEdit(id: "ocdb_01J00000000000000000000003", isHidden: true),
    ],
    links: ["local_2": "ocdb_01J00000000000000000000008"]
))
```

The app keeps this data, and the package holds it in memory and writes none of it to the release. `OwnData` is `Codable`, so it is easy to save, and its JSON is the same in the JavaScript and Kotlin packages. Pass it as `own` when you open, and call `setOwn` with all of it again whenever it changes: each call replaces what was laid before, and `OwnData()` takes it all off. When something in it is not right, such as a `lat` of 95, it throws `PlacesError.invalidArgument` and changes nothing. A new release is read with the same data over it. The first read after each `setOwn`, and after a `swapIn()` that follows one, lays it: with thousands of edits that can take a second or more on a phone, so make that read off the main thread.

**`places`** are places the release does not have.

- The `id` is 1 to 200 letters, digits or signs with no spaces: `local_1` is fine.
- `facts` and `fields` go by their names in the release, such as `drinking_water`. `fields` holds anything else a place's record may have, such as `description`. Left out, `status` is `open`. Give `state`, such as `"NSW"`, for the `states` filter to find it, and `group` for a kind the package does not know.
- Once the release has a place with that id, or the place `links` leads it to, the release's place is the one read.

**`edits`** change places, the release's or your own, in the order given: of two changes to one field, the later counts.

- `changes` holds fields by their names in the release. `facts`, `fact_sources` and `fact_dates` change only the entries named, and any other field is replaced whole. `nil` takes a fact or field off (`name`, `osm` and `rating` become null).
- A changed fact, `name`, `location`, `status` or `description` gets the source `feedback` and loses its old date, as the old ones were of the old value. Give `fact_sources` and `fact_dates` in the same edit to say otherwise.
- `isHidden: true` leaves the place out of every read, `get(_:)` included. A later edit with `isHidden: false` brings it back.
- An edit to an id that was merged changes the place it became. Hiding a merged id hides nothing, as that says nothing about the place it became.
- An edit to a place the release does not have is kept, and counts when a later release has it.
- An edit stays over every later release until you take it off. `released(_:)` gives the release's own version, so you can tell when it has caught up.

**`links`** lead one id to another: for a place the person added on this phone, from your id to the one it got in Open Camping DB. `get(_:)` and `resolveID(_:)` follow them, and so do edits. An id the release has always means the release's place.

An intake's recent list, what people sent since the last release, can be laid over the same way: a new place as an `OwnPlace`, a change as a `PlaceEdit` with the fact and its date, and a place taken down as one with `isHidden: true`. Leave out the changes whose `in_data_at` is before the open release was made.

### `Place`

`place.displayName` is what to show: the place's name, else its Label, else its kind's label, with `source` saying which. About half of all places have no name. Show a Label ("Campground by Black Bobs Creek") as a description, never as the place's name, and never send it back in a report as a name.

`place.facts` holds what is known. **A fact that is nil is not known: never show it as no, and never as safe.** `place.factSources` says where each came from, by its name in the release: show a fact whose source is `.rule` as what is usual for that kind of place, not as something anyone reported.

Kinds, sources and other lists may gain values in any release. Each is a type that takes any string (`OpenValue`), so a new one never stops a place from being read, and a `switch` over one needs a `default`. A place of a kind you do not know still has a `group` and a `displayName`. The whole record, with anything this version does not know, is JSON in `place.record`.

## What is checked

- Every download is checked against the size and SHA-256 in the manifest before it is used.
- The database and changesets are fetched only from the release downloads the manifest's database is in: https, the same host, and under the same path. Redirects are followed only to https, and no cookies are kept or sent. A changeset listed anywhere else is ignored. Trust in the manifest itself rests on its https address.
- A changeset is applied only when every change finds the exact row it was made from, in one transaction, on a copy.
- A release of a newer `format_version` than the package reads, or of another database layout, is refused, and the last good copy stays open.

A copy shipped in the app is not checked against a SHA-256, as it is inside the app's own signature. Its release row is.

`OpenCampingDBPlaces` makes no requests but those for the manifest and the files it names, and sends nothing about the user.

## Send feedback

`OpenCampingDBFeedback` sends what travellers and owners say about places to an Open Camping DB intake. The rules an app follows, what each fact and report may hold, and what the intake decides are in the [integration guide](https://github.com/opencampingdb/feedback-engine/blob/main/docs/integration.md). It is written for the JavaScript package, whose calls these match.

1. Ask for an app key with the **App key** form in [feedback-engine](https://github.com/opencampingdb/feedback-engine/issues/new/choose). Until you have one, the public test key `ocdb-test-0000000000000000` answers reports, reviews and checks, and keeps nothing. Never ship it.
2. Make one client and keep it for the life of the app. Two over the same storage would each save over the other's queue.
3. Show `FeedbackConsent.title` and `.text` with an agree button, and pass `consent: true` only once the traveller agreed. Without it nothing is sent.

```swift
import OpenCampingDBFeedback

var options = FeedbackOptions(endpoint: "https://ocdb-feedback-intake.scrytch.workers.dev", appKey: "ocdb-test-0000000000000000", appVersion: "1.0.0")
options.onAnswered = { answer in
    // What became of each item, now or on a later flush. `ref` is your own record's id.
    if case .sent(let id, let decision) = answer.outcome { print(answer.ref ?? "", id, decision) }
}
let feedback = try FeedbackClient(options)

let result = try await feedback.report(.fact(.showers, true, firstHand: .saysSo), about: .id(place.id), consent: hasAgreed, ref: "draft-1")
switch result {
case .sent(_, .live): print("Shown to everyone at once")
case .sent: print("Sent, and checked before it shows")
case .queued: print("Saved. It goes when there is a connection")
case .rejected(let status): print("Refused", status)
}
```

Everything but an owner's request or a photo is saved before it is sent, so nothing is lost offline. Call `flush()` when the app comes to the foreground. An item is dropped only when the intake itself refuses it, when it is over 30 days old, when the queue is over 100 items (the oldest goes, but never a request to erase something, and items being sent are not counted), or when the new place it waits for was dropped. `onAnswered` hears of each. A review or vote written while an earlier request to erase that person's is unsent goes on a later `flush` than the request. A call throws `FeedbackError.invalid`, with every reason, when the intake would refuse the input, and then nothing is queued.

### `FeedbackClient`

| | |
| --- | --- |
| `report(_:about:...)` | A `Report`: `.fact`, `.doubt`, `.clear`, `.contact`, `.closed`, `.reopened`, `.wrongLocation`, `.name`, `.description`, `.kind`, `.remove`, `.commonsMismatch` or `.other`. |
| `reportFacts(_:about:...)` | A traveller's edit of one place: every fact they set, checked together and sent at once. |
| `addPlace(_:...)` | A place that is not in the data. Its id is `PlaceID.of(newPlace:)` of the id it was sent under. |
| `review(_:of:...)`, `check(_:of:...)` | A review, and whether a place is still there. |
| `reportReview(_:_:of:...)`, `eraseReviews(by:...)` | Reports a published review, and asks for a contributor's reviews to be removed. |
| `withdraw(_:...)` | Takes back a place this install added, within 24 hours. |
| `claimPlace`, `listPlace`, `updatePlace` | An owner's requests, sent at once and never queued. Show `FeedbackConsent.ownerTermsSummary` first. |
| `flush(ignoringBackoff:)`, `pending()`, `queueSummary()`, `queuedRefs()` | Sends what is due, and how the queue stands. |
| `newPlace(ref:)`, `progress(_:)` | Where a new place, and each contribution, is. |

`report`, `reportFacts`, `addPlace`, `review` and `check` take `wait: false` to answer as soon as the input is saved, without waiting for the network.

To say more about a place the traveller has just added, give `addPlace` a `ref` and name the place `.newPlace(ref:)`. Those items wait until the new place has its id.

### `FeedbackOptions`

| | Default | |
| --- | --- | --- |
| `storage` | `FileFeedbackStorage()` | Where the queue and device id are kept: files in the app's own folder in Application Support, left out of backups. |
| `transport` | `URLSessionTransport()` | Makes the requests. It follows no redirect, which could carry the app key to another host. |
| `attest`, `onAttestationRejected` | none | Proves the app is genuine: see below. |
| `humanCheck` | none | Gives a Cloudflare Turnstile token, for an app key that needs one. |
| `onAnswered`, `onQueueUnreadable` | none | Hear what became of each item, and of a stored queue that could not be read. Each may call the client. |
| `timeout`, `maxQueueLength`, `maxQueueAge`, `maxBatchSize` | 30 seconds, 100, 30 days, 50 | |
| `storagePrefix`, `deviceID` | `ocdb.feedback`, a stored random UUID | |

### App Attest

An app key may need each request to carry an App Attest assertion. Register a key as [section 7 of the guide](https://github.com/opencampingdb/feedback-engine/blob/main/docs/integration.md#7-prove-the-app-with-app-attest-or-play-integrity) says, then sign each body's SHA-256 with it:

```swift
options.attest = { request in
    let assertion = try await DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: Data(SHA256.hash(data: Data(request.body.utf8))))
    return ["x-attest-platform": "ios", "x-attest-key-id": keyID, "x-attest-assertion": assertion.base64EncodedString()]
}
options.onAttestationRejected = { refusal in
    if refusal.isKeyUnusable { forgetKey() } // register a new one before the next try
}
```

`onAttestationRejected` is called for one refusal at a time. It can be called once more for a request that was already on its way with the old key. Ask again from it only once a new key is registered, as an intake that refuses again calls it again.

### Check a form before it is sent

`FeedbackText` tidies names and text (`tidyName`, `tidyText`, `formatPhone`) and finds what would be held (`firstProblem`). `FactName.accepts(_:)` says whether a fact takes a value. `FeedbackLinks` checks contacts and links, `OpeningHours` opening hours and open months, and `Charge` a charge. They answer as the intake does.

### What changed since the last release

The intake lists new places and changes that are already live at `GET /v1/places/recent`. Read it with `RecentList`, and lay the changes over a place with `place.withRecentChanges(_:dataVersion:)`. [The recent list](https://github.com/opencampingdb/feedback-engine/blob/main/docs/integration.md#the-recent-list) says how to show it.

### Photos

Open Camping DB holds no photos. `PhotoClient` sends them to a photo service of your own, made with Open Camping DB's photo kit: see [photos.md](https://github.com/opencampingdb/feedback-engine/blob/main/docs/photos.md).

```swift
let photos = try PhotoClient(
    FeedbackOptions(endpoint: "https://photos.example.org", appKey: "example-key", appVersion: "1.0.0"),
    newPlaces: .init(status: { try await feedback.newPlace(ref: $0) }, load: { try savedPhoto($0) }, onSettled: { settled in forgetPhoto(settled.key) })
)
let sent = try await photos.send(PhotoFiles(full: full, thumbnail: thumbnail), PhotoDetails(caption: "The river sites"), of: .id(place.id), contributor: contributor, consent: hasAgreed)
```

Both files must be upright JPEGs, `full` about 1600 px and up to 1.5 MB, `thumbnail` about 400 px and up to 200 KB. Where and when a photo was taken, and all its other metadata, is removed before it leaves the phone. That needs a file that can be read to its end: when `JPEG.metadata(JPEG.withoutMetadata(file))` is not empty, the file is damaged, so decode it and encode it again first. A photo is sent at once: on `.offline`, keep the files and try again. `erasePhotos` also takes that person's waiting photos off the list, and a photo of theirs is `.offline` while the request cannot be sent. `newPlaces` is needed only for photos of a place that has no id yet, which wait for a later `flush`.

The client also has `photoPass`, `vote`, `reportPhoto`, `removePhoto`, `erasePhotos`, `setHeroPhoto` and `progress`.

## Reporting problems

Open an issue on [opencampingdb/ocdb-swift](https://github.com/opencampingdb/ocdb-swift/issues) for a problem with this package. For a problem with the data itself, open one on [opencampingdb/data](https://github.com/opencampingdb/data/issues).

## Licence

The package is under the Apache License 2.0. The data it reads is under the ODbL 1.0, with contents under the DbCL 1.0: see the [data repository](https://github.com/opencampingdb/data).
