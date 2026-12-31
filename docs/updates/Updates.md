# Updates: UpdateKit

**Only Applications tells of updates** (the owner, 2026-11-13): Applications,
or Shireworks where it shows Applications, notifies of new builds; the apps
it distributes show nothing of their own, no notice, banner or update UI,
on any platform (UpdateKit 0.17.0). Pushes will come from Shireworks'
server. What an app still does, through UpdateKit, is say which build it is
and, on a Mac, answer Applications' offers to update it automatically, with
nothing between it and Applications but a database they share. The
owner's design (2026-10-31): Applications and the apps it distributes are in one
app group, named in each app's Info.plist (`UpdateKitAppGroup`, below);
Applications writes each
app's newest build to a SQLite database in the group's container as it
syncs with Applications Server, and each app writes the build it is. At
launch an app writes its row; Applications reads them to know what is
installed. No build is stamped for it and no URL scheme is asked about.

The library is `UpdateKit`, this repository's Swift package
(Package.swift; until 0.11.0 the module `ApplicationUpdates`, in
AttilaTheFun/applications' libraries/application_updates). It depends on swift_sql's `SwiftSQL`.
Paths below under `app/` are Applications' own, in its repository.

## The database

`ApplicationUpdates.sqlite` in the group's container (`AppGroupStore`):

    apps(bundle_id TEXT PRIMARY KEY, latest_version, latest_build, install_url,
         installed_version, installed_build, updated_at, installed_variant)
    requests(bundle_id TEXT PRIMARY KEY, version, build, requested_by, requested_at)

- **A row an app, by bundle id.** A beta (`<id>.Beta`) is a row of its own,
  as it is an app of its own; so is Applications, beta and production.
- **Applications writes `latest_*` and `install_url`** after each sync
  (app/Sources/Shared/UpdateFeed.swift): each bundle's newest build on this
  device (a production id's production builds before a beta published under
  it; no pull request's), and where it installs from: on an iPhone or an
  iPad its over-the-air install link (`itms-services://…`, the manifest on
  the server's address that answered), on a Mac its .zip. A row is written
  only where something moved.
- **Each app writes `installed_*`** of itself at launch, when it differs:
  its version, build and variant (its Info.plist's `BuildVariant`: Alpha,
  Beta, AdHoc, Production; migration 2). One bundle id is one app installed
  at a time, so whichever was launched last is the row's, even another
  variant of the same version. An app built with the library before the
  variant was recorded writes its version and leaves the variant the last
  one written. Applications writes its own too.
- **`requests`** are a Mac app's asking Applications to install its update
  (below): one a bundle id, taken once by whichever Applications looks.
- **Several processes at once.** Write-ahead-log mode, so one reads while
  another writes; a five-second busy timeout for another's write; and a
  connection opened for each call and closed after it, so no lock on a file
  in the shared container is held while an iPhone app is suspended (iOS
  ends an app for that: 0xdead10cc).
- **Migrations** are numbered (`StoreSchema`, SQLite's `user_version`),
  run in a transaction that takes the write lock first, so of two
  processes opening a new database one makes the tables. They only add: an
  app built before a migration reads and writes a database that has it.
- **A change is announced** with a Darwin notification in the group's name,
  `<app group>.updates` (`UpdateSignal`), which every
  process can post and hear: Applications posts it when a newest build
  moved, and an app when it asks for an install. It carries nothing;
  whoever hears it reads the database.

## In an app

    import ShireworksKit

    ContentView().shireworks()   // on the app's root view: starts it, once

    // Or, in a process without SwiftUI views, at launch
    // (applicationDidFinishLaunching(_:), a server's main):
    ShireworksKit.start()        // crashes, and AppUpdates.start()

`AppUpdates.start()` writes the app's build at launch (`UpdateChecker`, off
the main actor), and decides whether Applications knows of a newer one
(`AppVersion`: part by part as numbers, 0.10.2 after 0.9.34, then the
build). It tells of nothing (0.17.0: the notification, the banner and the
version section are gone).

Given a GitHub token and its releases repository (0.19), an app also checks
its own releases and writes a newer build it finds to the database, where
Applications' row knows of none as new (docs/DirectReleases.md).

An update installs (`UpdateInstaller`, when the app's own handler or
Applications' offer calls for it):

- **iPhone and iPad**: the build's over-the-air install link is opened;
  iOS asks, then ends the app and replaces it.
- **Mac, most apps** (every client app, Applications' own too): the app
  writes an install request, opens Applications by its bundle id (or brings
  it forward; production's, else the beta's), and quits as Quit would
  (`NSApplication.terminate`). Applications takes the request at launch, or
  at once if it runs (it listens for the Darwin notification), installs the
  newest build with its own install path (MacInstall: checked, the old copy
  to the Trash) and opens the app again (app/Sources/macOS/InstallRequests.swift).
- **Mac, apps that update themselves**: Shireworks, Visor Runner and
  Applications Server, which must stop their work in order, register a
  handler before `start`, and it is called instead:

      AppUpdates.register { update in
          // update.installURL: the build's .zip; update.version, update.build
          try await installAndRestart(from: update.installURL)
      }

  A handler that only waits (its work drained first) hands the install to
  Applications when it's ready, the Mac's way above, whatever handler is
  registered:

      AppUpdates.register { update in
          await drain()
          try await AppUpdates.installThroughApplications(update)
      }

  An app that is a server asks, in its Info.plist, to be opened after every
  install Applications makes, even one made while it wasn't running:
  `UpdateKitReopenAfterInstall`, YES (Applications 0.18 and later).

**Applications itself** calls `AppUpdates.start()` as every app does: it
writes its own build, and tells of every app's updates, its own among them.

## Updating automatically (a Mac)

The owner, 2026-11-11: on a Mac, each app's page in Applications (and in
Shireworks' Applications tab) has **Update automatically**, off by default.
With it on, Applications installs the app's newest build as it comes, with
no click, and the app has its say through UpdateKit 0.13 and later. Phones
stay manual: iOS lets nothing force an install.

**In the database** (migration 3): `auto_update` holds each app's setting,
shared by every Applications; `apps.answers_offers` says an app answers
offers (written at each launch by 0.13 and later); `offers` holds one offer
a bundle id (`UpdateOffer`), made by Applications when a newer build of an
app with the setting on comes. Of two Applications offering at once, one
makes it (`makeOffer`, in one transaction that takes the write lock), and
that one carries it out.

**A person's offer** (migration 5, `offers.requested_by_person`): Install or
Update on an app's page in Shireworks makes an offer too, whether or not the
app's "Update automatically" is on (`makeOffer(…, byPerson: true)`; the
setting is the distributor's to read), and the app's handler sees it
(`UpdateOffer.byPerson`). A person's offer of the build already offered
replaces that offer when it waits, was deferred, declined or failed, so the
app asks again at once; never one under way or installed.

**Applications, with an offer:**

- the app **isn't running**: it installs the build at once (and doesn't
  open it);
- it **runs, and answers offers**: it waits for the answer, below;
- it **runs, and doesn't** (a build from before 0.13): it is never quit;
  the build is installed once the app has quit.

**The app's answer** (`UpdateDecision`), from its handler, asked once an
offer, on the main actor; without one, the update sheet's (below):

    AppUpdates.register(autoUpdate: { offer in   // before start
        .goAhead                                 // or .deferUntilReady, .decline(reason:), .installMyself
    })

- **`goAhead`**: the app asks Applications to install and quits at once, as
  the banner's Install did, through `NSApplication.terminate(nil)` (the
  app's delegate still has its say). Applications puts the build in place
  and opens it again.
- **`deferUntilReady`**: nothing, until the app calls
  `AppUpdates.readyToUpdate()` (when the user agrees, or its work is done):
  then as go ahead. A newer build offered meanwhile replaces the offer.
- **`decline(reason:)`**: that build is skipped (the reason shown on the
  app's page); the next newer one is offered.
- **`installMyself`**: the app installs it itself (Visor, which hosts
  agents that a quit would end). Applications downloads the build, checks
  it, and unpacks the app into the group's container, then hands it over
  (`handedOver`, the offer's `bundle`); it neither quits nor replaces the
  app. The app's install hook is called with the offer, then or at the
  app's next launch:

      AppUpdates.register(install: { offer in    // before start
          // offer.bundle: the verified .app (or, with UpdateKitInstallsFromZip,
          // its checked zip, for the app's installer service); install when it suits:
          await AppUpdates.installing()           // just before relaunching
          relaunch(from: offer.bundle!)           // Visor: POST /api/restart
      })

  **An app that is sandboxed** can't install an unpacked bundle: one a
  sandboxed process unpacked won't open, and it can't replace itself in
  /Applications. Since 0.18 such an app says so in its Info.plist,
  `UpdateKitInstallsFromZip`, a Boolean `<true/>` (recorded at launch,
  migration 4, a hint: Applications reads the key from the installed app's
  own Info.plist at offer time, so a downgrade or another group member
  can't change it), and Applications hands it the build's checked **zip**
  instead, in the group's container, as the offer's `bundle`, with its
  SHA-256 and the app's name (`bundleSHA256`, `bundleName`), which its
  service is asked to install it by. The app gives it to its own
  unsandboxed installer service (UpdateKitInstall, docs/Installing.md),
  which checks it, puts it in place and watches it stay up. An app that
  answers `.installMyself` without the key (Visor before 0.67, whose
  server is a login item of its bundle) is handed the verified, unpacked
  app as before, never quit: from Applications 0.20.3 it is unpacked by
  Applications' own installer outside the sandbox, so it opens.

  The process that installs isn't the one that can say it worked, so the
  next launch does: the build offered running, **installed**; the older one
  after `installing()`, **failed** (and the app adds why, at that launch,
  with `AppUpdates.installFailed(_:)`). The old build back after the new one
  had started (and been counted installed: Visor's relauncher puts it back
  within two minutes) is a failure too. `installFailed(_:)` also says a
  refusal before relaunching, and an install that never relaunches. The
  install hook is called once an offer in a process, however long the app
  waits. Applications deletes the bundle once the
  offer is installed or failed.

**Only if idle** (0.7.0, migration 7, `offers.only_if_idle`): an offer may
ask an app to go ahead only if it is idle (`makeOffer(…, onlyIfIdle: true)`,
`offerRollback` too), for an update that must not wait for the app's work
or cut it short. It is off by default, and only for an app that said its
handler honors it:

    AppUpdates.register(autoUpdate: { offer in   // before start
        if offer.onlyIfIdle {
            // In one step: look, and if idle take on nothing new.
            return holdNewWorkIfIdle() ? .goAhead : .decline(reason: "2 jobs are running")
        }
        …                                        // as ever
    }, honorsOnlyIfIdle: true)

The launch records that with the build's version
(`apps.honors_only_if_idle_version`), as for rollbacks; for any other build
installed the store refuses the offer (`OnlyIfIdleRefused`), since an app
that doesn't know the field would wait for its work and say nothing. A
deferral of such an offer counts as declined. It never replaces an ordinary
offer the app has yet to answer or put off (`makeOffer` answers nil), and
one declined doesn't skip the build: an ordinary offer of it is still made.

**How long an install may take** (0.8.0, migration 8,
`offers.replace_within`): an offer may say how many seconds after the app's
go-ahead (its request's `requested_at`) its install may still replace the
app (`makeOffer(…, replaceWithin: 240)`, `offerRollback` too). Whoever makes
the offer holds to it: later, nothing is replaced and the app is opened
again. An app that has something open it again, should the install never
come, reads `UpdateOffer.replaceWithin` in its handler, before it answers,
and waits that long and a little more. Nil is not said (an older
Applications, or an offer without it), and less than 60 reads as nil: such
an app then waits as long as it would without this.

**A go-ahead taken back** (0.8.0): when the install can't be asked for
(Applications can't be opened), the app stays up and its offer no longer
says `goAhead`, which nobody would carry out. It is `deferred`, with a note
saying why, and is asked for again an hour later (the handler or the
sheet), or goes ahead at `readyToUpdate()`; an offer to go ahead only if
idle, which never waits, is `failed` with the note. The error is logged as
before.

**The update sheet**, the answer of an app with no handler (the owner,
2026-11-24, in place of going ahead at once): an alert saying "<App>
<version> is ready. Updating quits <App>; Shireworks installs it and opens
it again.", with **Update Now** (go ahead) and **Later** (deferred). It is
the kit's own AppKit alert (`AppleUpdateSystem`), so every app has it with
no code and no view modifier, whether its windows are SwiftUI's or AppKit's
or it has none: a sheet on the app's key (or main) window when one is free,
else an alert window of its own. A regular app is asked only while it is in
front, so the alert never comes up behind another app or takes the front;
an offer that comes while it is in the background waits for it to become
active. An accessory app (a menu-bar app, seldom in front) is brought
forward for it. Not while another modal window is up. After Later the
offer stays deferred and the sheet asks again at the first look an hour or
more on (its `updated_at` is when Later was said, so the hour holds across
relaunches); a newer build, or a person's asking again, is a new offer and
asks at once. A handler's `deferUntilReady` waits for `readyToUpdate()` as
before.

**Looking at the offer:** at launch, on each signal, each time the app
becomes active (AppKit's did-become-active), and every five minutes while
it runs, in case a signal was missed (`UpdateSession`'s `offersInterval`).
Each look asks at most once an offer: one being answered isn't asked again.

`OfferResponder` is the app's side (portable, tested on Linux: its choice
between the handler, the sheet and nothing is `OfferResponder.action`);
`AppUpdates.start()` runs it on a Mac, started by ShireworksKit's
`.shireworks()` on the app's root view (or `ShireworksKit.start()`). The
sheet needs nothing more of the view: it is AppKit's, on whichever window is
in front, so one modifier on the root is enough however many windows the
app opens. iPhones and iPads don't answer
offers: iOS lets nothing force an install.

## The app group

The library names no app group and no app (0.12.0, the owner, 2026-11-09):
each app's Info.plist does, stamped in by its distributor's CI, so a public
repository never says them.

- `UpdateKitAppGroup` (a string): the app group the app shares with
  Applications. Without it `AppUpdates.start` does nothing at all, quietly:
  a build from the public source checks for nothing and writes nothing.
- `UpdateKitApplicationsBundleIDs` (an array of strings, a Mac's): the
  bundle ids of Applications to ask to install an update, the first
  installed one asked.

Every app that reads or writes the database needs
`com.apple.security.application-groups` with the same group in its
entitlements (stamped in by the same CI), and:

- **iPhone and iPad**: its provisioning profile must grant the group: its
  App ID given the App Groups capability with the group, and the profile
  made again (development and ad hoc, each bundle id, beta and
  production). Applications Server refuses to sign an iPhone app whose
  entitlements ask for what its profile does not allow, so the profiles
  come first, then the entitlement.
- **Mac, macOS 15 and later**: a `group.` app group in an app outside the
  Mac App Store is granted by a provisioning profile too (a Developer ID
  profile whose App ID has the group); without one the system asks the
  user before the app opens the container. Applications Server keeps a Mac
  app's entitlements as built and embeds the bundle id's profile when it
  has one (docs/SERVER.md, "Signing"), so the profile, once in the server's
  profiles folder, is what makes it silent.
- **Without the container** (no entitlement, no profile) `start` logs why
  and does nothing: the app runs as before.
- **A build with no team on a test Mac** (0.5.1; 0.5.2 counts a test
  certificate's signature too, 2026-12-17): an app signed with no team (ad
  hoc, or with a certificate not Apple's) can't hold an app group, so a test of two apps' offers (a
  rollback's, say) names a folder for the database instead:
  `UPDATEKIT_APP_GROUP_CONTAINER` in the environment, or the
  `UpdateKitAppGroupContainer` default (`-UpdateKitAppGroupContainer
  <path>`), an absolute path. Only code whose signature, as SecCode reads
  it, has no team honours it, and it says so loudly (a fault in the log,
  and on stderr, naming `.adHoc` or `.noTeam`) each time; a team-signed build ignores it. A sandboxed app
  also needs a temporary exception for the folder in its test build's
  entitlements, never in a release's.

Applications has the entitlement on the Mac (app/app.mac.entitlements), in
the simulator (app/app.simulator.entitlements) and on an iPhone or iPad
(app/app.entitlements), which its one bundle id's profiles grant
(2026-11-01).

### The bundle ids

Every app Applications distributes, and Applications itself, needs the
group in its App ID and its profiles: one bundle id an app, for its Alpha,
Beta, AdHoc and Production builds alike (docs/VARIANTS.md). The server's own
list (its repositories' bundle ids, apps.json and its catalog) is the
authority. An app's helpers and extensions (a widget) need the group only if
they read the database.

## Taking it in another repository

Through rules_swift_package_manager, as with the project's other Swift
packages:

1. The package, by version, in the repository's Package.swift for
   rules_swift_package_manager:

       .package(url: "https://github.com/AttilaTheFun/applications.git", from: "<the first release with it>"),

   (Applications' release tags, v0.10.N; until this repository is public,
   the fetch needs a GitHub token), and its Package.resolved updated.
2. MODULE.bazel: `use_repo(swift_deps, "swiftpkg_applications")`, and, for
   an app also built on Isomer, its Foundation:

       swift_deps.configure_package(
           name = "applications",
           target_deps = {"ApplicationUpdates": ["@@isomer+//:foundation"]},
       )

3. The app's library depends on `@swiftpkg_applications//:ApplicationUpdates`.
4. The entitlement, the profiles (above), and `AppUpdates.start()` at
   launch.

The package's own floor is swift_sql's, iOS 16 and macOS 13. It names
swift_sql from 0.35.0 up, so an app's own pin of it is the one taken.

## What it replaces, and what is left

The library is the way an app learns of its updates; the older ways stay
until every app has taken it:

- **Build schemes** (`applications-<release>-build-<n>`, BuildSchemes):
  the server numbering each production iPhone build and signing it again to
  add its scheme, CI stamping it (`/api/build-scheme`, tools/ci). Since
  2026-11-02 Applications on the iPhone asks iOS about the apps' own link
  schemes instead (whether an app is there, as only iOS knows when one
  was deleted: a deleted app's row stays) and takes the build from the
  database (which). Once every app writes its build, the stamping and the
  numbering go.
- **NewBuildNotices** (Applications on a Mac telling of every app's new
  build) and the server's pushes of other apps' builds: the apps tell of
  their own now, so once they all do, Applications tells only of itself.
- **Link schemes** (`<scheme>://`) are each app's own, one an app: on the
  iPhone, Applications asks iOS whether an app is installed by its scheme.

Not done here:

- Each app adopting it, with the handlers of the ones that update
  themselves.
- The App IDs' App Groups capability and the profiles made again, then
  copied to Applications Server's profiles folder; then the entitlement in
  Applications' iPhone device build.
- A Mac update handler's download: the .zip is on the server's HTTPS
  address, whose certificate is the server's own authority's, so a handler
  pins it as Applications does (pipeline_client) or goes through
  Applications.
- Android, where Applications on Isomer would do the same with a content
  provider in place of the app group.
