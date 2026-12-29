# Reports left for Shireworks

Shake to report and Crashes file GitHub issues. Where Shireworks is on the same device and says it takes reports, they are
left for it instead, and it passes them on. An app does nothing for this: it needs the kit and the app group it already shares
with Shireworks for updates (`UpdateKitAppGroup`).

- **Where:** `ShireworksReports/` in the app group's container, one JSON file a report (`HandedReport`), written whole.
- **When:** while Shireworks' word there (`ReportOutbox.setTaking`) is at most 14 days old. It says it again whenever it runs. With
  no word, an old one, or no app group, everything is as before: GitHub, with the shared sign-in.
- **Nobody need be signed in** for a report that is left, and GitHub isn't asked anything.
- **What it says** is what an issue would, redacted by the same rules. Logs and pictures are files beside the text, and a crash
  has its reason and breadcrumbs, since it isn't in public.
- **Full:** at most 100 wait. Past that a shake says so and keeps its draft, and a crash stays with the app or goes to GitHub.
- **Shireworks** reads them (`waiting()`, `report(_:)`), and removes each once it is taken. An id is one report, however often it
  is left.
- **Only on Apple's systems.** Elsewhere apps share no such folder.
