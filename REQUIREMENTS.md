# Requirements

What the iOS app (Swift, SwiftUI) has done of the [Project Rockgel SRS](#source), and what is left: every launch day
requirement (R1–R16) and stretch requirement (S1–S11), broken down to its numbered parts.

| Status | Meaning |
|---|---|
| ✅ Done | Built and working in this repository |
| 🚧 In progress | Partly built, or built but not yet checked against its success measure |
| ⬜ Not started | Not built yet |
| ➖ | Belongs to another repository (the server or the Android app), left out of the counts |

**Source:** SRS "Project Rockgel requirements", revised 21 (19 December 2026). Status as of
version 0.5.6.

**Kept up to date with every pull request.** A pull request that builds, changes or removes anything a
requirement covers changes its rows below in the same pull request. Then run
`python3 scripts/requirements.py` to rewrite the summary, and commit both. The
[Requirements check](.github/workflows/requirements.yml) runs on every pull request: it fails if the summary
doesn't match the rows, or if `REQUIREMENTS.md` wasn't changed and the pull request description doesn't say
`Requirements: no change`. When the SRS is revised, update the rows and the source line above.

## Summary

<!-- summary:start -->
| | ✅ Done | 🚧 In progress | ⬜ Not started |
|---|---|---|---|
| Launch day requirements | 87 | 67 | 19 |
| Stretch requirements | 0 | 0 | 38 |

**Launch day requirements**

| ID | Requirement | Status | Done |
|---|---|---|---|
| [R1](#r1--app-shell-and-navigation) | App shell and navigation | 🚧 In progress | 2 of 3 |
| [R2](#r2--onboarding-and-profile) | Onboarding and profile | 🚧 In progress | 4 of 7 |
| [R3](#r3--events) | Events | ✅ Done | 3 of 3 |
| [R4](#r4--day-view-schedule) | Day-view schedule | ✅ Done | 12 of 12 |
| [R5](#r5--categories) | Categories | ✅ Done | 5 of 5 |
| [R6](#r6--vendors) | Vendors | ✅ Done | 4 of 4 |
| [R7](#r7--checklists) | Checklists | ✅ Done | 4 of 4 |
| [R8](#r8--links-between-events-vendors-and-checklists) | Links between events, vendors and checklists | ✅ Done | 4 of 4 |
| [R9](#r9--notifications-and-reminders) | Notifications and reminders | ✅ Done | 7 of 7 |
| [R10](#r10--backup-and-restore) | Backup and restore | ✅ Done | 8 of 8 |
| [R11](#r11--sharing-online-sync-and-the-team-cloud) | Sharing, online sync and the team cloud | 🚧 In progress | 14 of 50 |
| [R12](#r12--accounts-and-web-portal) | Accounts and web portal | 🚧 In progress | 1 of 24 |
| [R13](#r13--wi-fi-sync) | Wi-Fi sync | 🚧 In progress | 13 of 26 |
| [R14](#r14--privacy-and-offline-use) | Privacy and offline use | 🚧 In progress | 5 of 8 |
| [R15](#r15--performance-and-accessibility) | Performance and accessibility | 🚧 In progress | 0 of 4 |
| [R16](#r16--releases-and-licence) | Releases and licence | 🚧 In progress | 1 of 4 |

**Stretch requirements**

| ID | Requirement | Status | Done |
|---|---|---|---|
| [S1](#s1--custom-notification-sound) | Custom notification sound | ⬜ Not started | 0 of 1 |
| [S2](#s2--create-linked-items-in-place) | Create linked items in place | ⬜ Not started | 0 of 4 |
| [S3](#s3--search) | Search | ⬜ Not started | 0 of 3 |
| [S4](#s4--checklist-notes-with-formatting-and-photos) | Checklist notes with formatting and photos | ⬜ Not started | 0 of 3 |
| [S5](#s5--premade-checklists) | Premade checklists | ⬜ Not started | 0 of 2 |
| [S6](#s6--wedding-colours) | Wedding colours | ⬜ Not started | 0 of 6 |
| [S7](#s7--pdf-export-and-vendor-call-sheets) | PDF export and vendor call sheets | ⬜ Not started | 0 of 3 |
| [S8](#s8--app-store-listings) | App store listings | ⬜ Not started | 0 of 1 |
| [S9](#s9--running-late-mode) | Running-late mode | ⬜ Not started | 0 of 7 |
| [S10](#s10--vendors-in-several-weddings) | Vendors in several weddings | ⬜ Not started | 0 of 4 |
| [S11](#s11--worker-accounts-for-vendors) | Worker accounts for vendors | ⬜ Not started | 0 of 4 |
<!-- summary:end -->

## Launch day requirements (Section 2a)

### R1 | App shell and navigation

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R1.1 | Bottom bar with Schedule, Vendors, Checklists, Profile, in that order | ✅ Done | |
| R1.2 | Installs and runs on iOS 18 and later | ✅ Done | Deployment target iOS 18.0 |
| R1.3 | Adapts to foldables and large screens: no letterboxing, nothing lost on fold, unfold or rotate | 🚧 In progress | Not yet demonstrated on an iPhone duo simulator |

### R2 | Onboarding and profile

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R2.1 | Setup form for your name, partner's name and wedding date, all required; invitees give only their name | 🚧 In progress | The couple's form works; the name-only form for invitees waits on I Have an Invite in setup (R11.2c) |
| R2.2 | Setup offers Restore from backup, I have an invite, and Sign in | 🚧 In progress | Restore from Backup and Sign In are on the Welcome page; I Have an Invite is on the Sharing screen but not yet offered during setup (R11.2c) |
| R2.3 | Asks for notification permission during setup | ✅ Done | |
| R2.4 | Opens the Schedule after setup or restore, and never shows setup again | ✅ Done | |
| R2.5 | Profile edits: names, wedding date, theme (partner's name locked while paired) | 🚧 In progress | Names, wedding date and theme can be changed, and a viewer's phone can't change the names or the date (R11.1d). The partner's name isn't locked while both partners are in the team yet, a coordinator can still change the couple's names, and a viewer can't change their own name |
| R2.6 | About: developer, app name, version, source link, libraries and licences | ✅ Done | |
| R2.7 | Profile opens Backup & restore and Sharing | ✅ Done | Backup & Restore, Sharing and Account open from Your Data |

### R3 | Events

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R3.1 | Create, edit and delete events | ✅ Done | |
| R3.2 | Title, start and end (end after start), category, reminder, location, links, notes | ✅ Done | |
| R3.3 | Change an event's category at any time | ✅ Done | |

### R4 | Day-view schedule

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R4.1 | One day, 00:00 to 23:59, scrollable | ✅ Done | |
| R4.2 | Selected date shown; any day can be opened | ✅ Done | |
| R4.3 | Strip with Categories, Filter, Go to wedding day, Go to today | ✅ Done | |
| R4.4 | Filter by category and hide checklist reminders | ✅ Done | |
| R4.5 | Floating button adds an event on the selected day | ✅ Done | |
| R4.6 | Event blocks sized by time, in the category colour, with title, emoji and times | ✅ Done | |
| R4.7 | Tap opens; long-press and drag moves in 15-minute steps, keeping its length | ✅ Done | |
| R4.8 | An event across midnight shows on both days | ✅ Done | |
| R4.9 | Sticky block for each full day of an event of 3 or more days | ✅ Done | |
| R4.10 | Overlapping events share the width in columns | ✅ Done | |
| R4.11 | Changing the wedding date asks to move, delete or leave the old date's events | ✅ Done | |
| R4.12 | Dated checklists show on their day, at their time if they have one | ✅ Done | |

### R5 | Categories

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R5.1 | Categories panel with a back button and a scrollable list | ✅ Done | |
| R5.2 | Create, edit and delete categories: name, colour, emoji | ✅ Done | |
| R5.3 | Seven starter categories | ✅ Done | |
| R5.4 | "Other" always exists; a deleted category's events move to it | ✅ Done | |
| R5.5 | Colour and emoji changes update every block | ✅ Done | |

### R6 | Vendors

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R6.1 | Vendor card list with Add vendor | ✅ Done | |
| R6.2 | Card: name, emoji, Call, Text (if it takes texts), Navigate; tap opens the page | ✅ Done | |
| R6.3 | Create, edit and delete vendors with all their fields | ✅ Done | |
| R6.4 | Call, Text and Navigate open the dialer, messages and maps | ✅ Done | |

### R7 | Checklists

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R7.1 | Checklist list with title, "3 of 7", date and countdown | ✅ Done | |
| R7.2 | Create, edit and delete checklists: title, items, date, time, reminder, links | ✅ Done | |
| R7.3 | Countdown in days to the checklist's date | ✅ Done | |
| R7.4 | Add, edit, delete, tick and drag to reorder items | ✅ Done | |

### R8 | Links between events, vendors and checklists

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R8.1 | A link shows on both items | ✅ Done | |
| R8.2 | Each page lists its links; tapping one opens it | ✅ Done | |
| R8.3 | Removing a link from either side removes it from both | ✅ Done | |
| R8.4 | Deleting an item removes its links and nothing else | ✅ Done | |

### R9 | Notifications and reminders

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R9.1 | Notification permission asked during setup | ✅ Done | |
| R9.2 | Event reminder text: "[emoji] [title]", "Starts at [time] at [location]" | ✅ Done | |
| R9.3 | Checklist reminder: title and "[n] items left", 00:00 with no time | ✅ Done | |
| R9.4 | Tapping a notification opens the event or checklist | ✅ Done | |
| R9.5 | Reminders arrive with the app closed and after a restart | ✅ Done | Scheduled with the system's notification centre |
| R9.6 | Edits, moves and deletions reschedule or cancel reminders | ✅ Done | |
| R9.7 | Warns on save if the time has passed or notifications are off | ✅ Done | |

### R10 | Backup and restore

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R10.1 | Back up everything to a .zip in the documented format | ✅ Done | A .zip with manifest.json and data.json(.enc), as docs/backup-format.md describes (Built; backed up to Files in the iOS 26.3 and 18.6 simulators, and a backup from this app restored in the Android app 0.5.0 in an Android 11 emulator) |
| R10.2 | Restore during setup or any time; a failed restore changes nothing | ✅ Done | Restore from a Backup during setup and on Backup & Restore; everything is checked before one save, which is rolled back if it fails (Built; restoring during setup and any time, and failed restores changing nothing, run in the iOS 26.3 simulator) |
| R10.3 | Restores its own and older format versions, refuses newer | ✅ Done | Restores format version 1, the only one so far, and refuses newer ones (Built; a version 2 file refused in the iOS 26.3 simulator) |
| R10.4 | Says why a backup can't be restored | ✅ Done | Not a backup, newer version, damaged and wrong code each have a message ending "Nothing was changed" (Built; each seen in the iOS 26.3 simulator). Encrypted data that was damaged asks for the code, as AES-GCM can't tell damage from a wrong key |
| R10.5 | Encrypted by default with the 24-character recovery code; opting out needs confirming | ✅ Done | Encrypted by default with the phone's 24-character recovery code, kept in the keychain; turning it off asks first; a backup from another phone asks for its code, and one that works becomes this phone's (Built; the Android app's backup opened with its code, a wrong code refused, and turning encryption off asking first, in the iOS 26.3 simulator) |
| R10.6 | Automatic backups to a chosen folder, daily or weekly, 5 kept | ✅ Done | Daily or weekly into a chosen folder; iOS has no timer, so one is made when the app opens and a backup is due, and the 5 newest are kept (Built; choosing Daily, a due backup on opening and keeping 5 run in the iOS 26.3 simulator) |
| R10.7 | Tells the user they can share a backup file | ✅ Done | Backup & Restore says a backup file can be sent to anyone with the app, with the recovery code given separately (Built; seen in the iOS 26.3 simulator) |
| R10.8 | A backup from either app restores in the other | ✅ Done | A backup made by the Android app 0.5.0 restored here, and one made here restored in the Android app, each with the other's events (Built; checked between the iOS 26.3 simulator and an Android 11 emulator) |

### R11 | Sharing, online sync and the team cloud

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R11.1a | Roles: Partner, Day-of Coordinator, Viewer, Vendor | 🚧 In progress | A partner starts the team and invites a partner, the coordinator or viewers. Starting a team, a viewer joining, a second partner joining from Android, and this phone joining an Android team as the coordinator, whose changes then reached the Android partner and back, checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators and with the Android app in an Android 11 emulator; vendors come later |
| R11.1b | Role limits, with open invites counted | 🚧 In progress | Two partners and one coordinator, counting open invites: a full role can't be invited (Built; not yet run in Xcode) |
| R11.1c | Who may invite, remove and change roles | 🚧 In progress | Only partners invite, approve and remove members, by swiping a member on the Sharing screen (Built; removing a viewer checked against a local Rockgel server in the iOS 26.3 simulator, from the app's integration test). Changing roles and the coordinator's vendor rights not built yet |
| R11.1d | Viewers' and vendors' phones are view-only | 🚧 In progress | Every screen hides or disables adding, editing, deleting, ticking items and restoring when the role is viewer or vendor; a viewer's phone checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators. Vendors can't join yet |
| R11.1e | Sync method chosen when the group is created, fixed for life | 🚧 In progress | A team made on the Sharing screen syncs online, and the method can't be changed; Wi-Fi-only teams not built yet (R13) |
| R11.1f | Any member can leave; the plan stays | 🚧 In progress | Leave the Team, after a confirmation; the plan stays. A partner or coordinator who leaves tells the team, and a partner's phone then moves the team to a new secret without them; a partner removes a viewer who left from the Sharing screen (Built; a viewer leaving checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators, a second partner leaving in the integration test). Vendors can't join yet |
| R11.1g | Removed or signed-out devices say so and stop syncing | 🚧 In progress | A phone that left, was removed or was signed out says so on the Sharing screen and stops syncing. A removed phone finds its team's mailbox gone, so, as the protocol says, it can't tell removal from the team's data being deleted and says either (Built; leaving and removal checked against a local Rockgel server in the iOS 26.3 simulator) |
| R11.1h | A lost or new device signs in and is back in the team | 🚧 In progress | Signing in finds the team in the account's keyring and joins it again as a new device. The phone's device id is kept in the Keychain with the account and team, so a reinstalled phone still stamps its changes with the id they know; before, the team dropped them as not its own. A reinstalled phone that kept its team sends its changes from the start and loads the plan from the team cloud (Built; a reinstalled phone's changes reaching the Android app checked in the iOS 26.3 simulator before that last part was added; it and signing in on a new device not yet run) |
| R11.2a | Join in person by scanning the invite's QR code | 🚧 In progress | Each invite shows a QR code, and I Have an Invite scans one with the camera (VisionKit). The code shows in the simulators; scanning needs a real iPhone and is not yet tried |
| R11.2b | Invite link from afar, secret after the "#" | ✅ Done | Share or copy the invite link; the secret after the "#" never reaches the server (Built; viewers and a partner joined from links, checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators and with the Android app in an Android 11 emulator) |
| R11.2c | "I have an invite" during setup | ⬜ Not started | I Have an Invite is on the Sharing screen; not yet offered during setup |
| R11.2d | Join request with a matching 6-digit code, then approve or decline | 🚧 In progress | Both phones show the same 6-digit code, with the joiner's name, and the partner approves or declines (Built; approving checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators; declining not yet run) |
| R11.2e | Server-first joining goes through the server after the consent screen | ✅ Done | I Have an Invite names the server and the role, and joins only after Agree and Ask to Join (Built; checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators) |
| R11.3a | Invite or link a vendor from their page; "Linked to [name]" | ⬜ Not started | |
| R11.3b | A linked vendor sees only their events and shared checklists | ⬜ Not started | |
| R11.3c | An unlinked vendor sees only the names and the date | ⬜ Not started | |
| R11.3d | Changes reach vendors at their next sync | ⬜ Not started | |
| R11.3e | "I'm a vendor" phone shows the wedding read-only and can leave | ⬜ Not started | |
| R11.4a | Online sync off until a server-first group is made, after consent | ✅ Done | Nothing syncs until a partner starts a team after a consent screen naming the server, or joins one (Built; checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators) |
| R11.4b | Encrypted mailboxes; checks on open, Sync now, and each minute on Sharing | 🚧 In progress | Encrypted, signed messages through the team's mailboxes; syncs when the app opens, on Sync Now, after an edit, and every minute while Sharing is open, checking invites every 5 seconds (Built; Sync Now and the Sharing screen checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators, opening the app not yet checked) |
| R11.4c | No Google or Apple push services | ✅ Done | Sync only asks the Rockgel server; no push service is used |
| R11.4d | Changes queue while offline and can sync over Wi-Fi meanwhile | 🚧 In progress | Changes wait in an outbox on the phone until they reach the server, and travel over Wi-Fi to any member's phone meanwhile (Built; not yet run offline) |
| R11.4e | Carries all planning data, only changes, latest change wins | 🚧 In progress | Every table of the plan, sent as changes only, with the latest change winning; tested in unit tests (Built; new, renamed and deleted events, vendors and categories reached the other phone both ways, checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators and with the Android app in an Android 11 emulator). Vendors' shares come later |
| R11.4f | Sync stops 15 days after the wedding, with reminders and one 30-day extension | 🚧 In progress | Syncing stops at the end of the 15th day after the wedding, or the 45th after a partner's Keep Syncing 30 More Days on the Sharing screen or in the reminder; partners and the coordinator get reminders 14, 7, 3, 1 and 0 days before. At the end the phone syncs once more, deletes the team's mailboxes and its inbox, and keeps the plan Saving a wedding date that would end syncing at once asks first, and a team can't be started after its sync would have ended (Built; the end date, extending and the end itself checked against a local Rockgel server in the iOS 26.3 simulator, dates tested in unit tests; reminders not yet seen going off). The Android app doesn't stop sync yet |
| R11.5a | Each member shares their name; "Paired with [name]" | ✅ Done | Each member shares their name, and a partner sees "Paired with [name]". Joining asks for your name, filled in with this phone's own, and the team keeps the name typed; a later change of your own name still reaches the team (Built; checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators and with the Android app in an Android 11 emulator) |
| R11.5b | Older installs: the first partner name becomes your own | 🚧 In progress | A phone that has no name of its own uses its first partner name (Built; not yet run in Xcode) |
| R11.5c | Coordinator, viewers and vendors listed by name and role | ✅ Done | Sharing lists every member by name and role (Built; checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators) |
| R11.6a | End-to-end encrypted and authenticated; proof of membership first | 🚧 In progress | Every message is encrypted (AES-GCM) and signed (ECDSA) to the protocol, and the server checks membership first; tested in unit tests, between the iOS simulators and with the Android app (Built; checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators and with the Android app in an Android 11 emulator). Forged messages not yet tried |
| R11.6b | Group secret only to partners, coordinator and viewers | 🚧 In progress | The group secret goes in the welcome to partners, the coordinator and viewers only (Built; to a viewer checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators) |
| R11.6c | Each vendor gets its own key and only its own share | ⬜ Not started | |
| R11.6d | Invite secret never reaches the server | ✅ Done | The invite's secret stays in the link's fragment; the server gets only a token and the join request's ciphertext (Built; checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators) |
| R11.6e | Every change signed; changes from viewers and outsiders ignored | 🚧 In progress | Changes are signed by each device and checked against the roster; changes from viewers, outsiders or other epochs are dropped (Built; not yet tried with a forged change) |
| R11.6f | Removal or sign-out replaces the group secret and mailbox | 🚧 In progress | Removing a member, a partner or coordinator leaving, or a member's account going makes a new group secret and mailbox, sends each remaining member a sealed rekey, moves the team cloud and its backups, and deletes the old mailbox, carrying on at the next sync if cut short. Signed-out devices are removed from the roster and the secret replaced too (Built; removing a viewer and a partner leaving checked against a local Rockgel server in the iOS 26.3 simulator; signed-out devices not yet run). Vendor mailboxes not built yet |
| R11.6g | The server can never add a member or a device | 🚧 In progress | Roster changes are signed by partners and new devices need their member's certificate, so the server can't add either (Built; not yet tried with a forged change) |
| R11.7a | One team cloud per server-first group, made with the group | ✅ Done | The team cloud is uploaded when the team is made (Built; checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators) |
| R11.7b | Partners' and coordinator's devices keep it up to date | 🚧 In progress | Partners' and the coordinator's phones upload it after each sync with changes, merging if another phone uploaded first (Built; a partner's phone checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators; the coordinator not yet run) |
| R11.7c | New members, new devices and long-away phones load the plan from it | 🚧 In progress | A phone that joins loads the plan from the team cloud first (Built; a viewer checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators; a new device of an account not yet run) |
| R11.7d | Encrypted with a key from the group secret; re-encrypted on a new secret | ✅ Done | Encrypted with the cloud key from the group secret; a new secret uploads it again for the new epoch, and the backups move with it (Built; checked against a local Rockgel server in the iOS 26.3 simulator) |
| R11.7e | Server keeps one backup per changed day, 3 kept | ➖ Server | See the server repository |
| R11.7f | Backup & restore lists team cloud backups; a partner can restore one | ✅ Done | Backup & Restore lists the team cloud's backups for a partner, who can restore one for everyone after a confirmation; every phone then loads it and says so (Built; restoring checked against a local Rockgel server in the iOS 26.3 simulator, and reaching a viewer's phone in the integration test) |
| R11.7g | Partners' keyrings keep earlier secrets while their backups exist | 🚧 In progress | A partner's phone and keyring keep each earlier secret with its roster, and drop it once the server keeps 3 backups and none is from its epoch (Built; restoring a backup from before a new secret checked against a local Rockgel server in the integration test; dropping not yet run) |
| R11.7h | Team cloud from either app opens in the other | ✅ Done | An Android phone joining an iOS team loads its plan, and this phone joining an Android team loads that plan (Built; both checked against a local Rockgel server in the iOS 26.3 simulator and with the Android app 0.5.0 in an Android 11 emulator) |
| R11.7i | Team cloud deleted with the group's data; devices keep their plan | 🚧 In progress | The last member leaving, or sync ending after the wedding, deletes the team's mailbox, and with it the team cloud; the plan stays on the phone (Built; not yet run in Xcode) |
| R11.8 | The Rockgel server and its API | ➖ Server | [Rockgel-Server](https://github.com/EJ6612/Rockgel-Server) |
| R11.9 | Keeping data short on the server | ➖ Server | |
| R11.10a | Hosted on Linode, Toronto, with PostgreSQL | ➖ Server | |
| R11.10b | Server source open, with Docker Compose | ➖ Server | |
| R11.10c | Privacy policy says what the server stores | ➖ Server | |
| R11.10d | App links the terms of use and privacy policy when an account is made | 🚧 In progress | Linked on Create Account (Built; not yet run in Xcode) |
| R11.11a | Choose the Rockgel server or your own | ✅ Done | Chosen on the Sharing screen while not in a team; a new team uses it (Built; checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators) |
| R11.11b | Checks HTTPS and a compatible API before saving | 🚧 In progress | Needs HTTPS, `service` rockgel-server and API version 2 from `/v2/info`, with a message for each failure (Built; not yet run in Xcode) |
| R11.11c | Consent screen names the server | ✅ Done | Starting a team and I Have an Invite each name the server before anything is sent (Built; checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators) |
| R11.11d | A group uses one server; invites carry it | ✅ Done | The team keeps the server it was made on, and invite links carry its address (Built; checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators) |
| R11.11e | Signing in on a new device asks which server | 🚧 In progress | Sign In shows the server and opens Sharing to change it (Built; not yet run in Xcode) |
| R11.11f | With your own server, never contacts the Rockgel server | 🚧 In progress | Teams call only the server they were made on (Built; not yet checked with a network capture) |
| R11.12 | Sync protocol and server API documented, and followed | 🚧 In progress | The cryptography, `/v2/info`, accounts, server-first teams, removing members and team Wi-Fi sync follow the [sync protocol](https://github.com/EJ6612/Rockgel-Server/blob/main/docs/sync-protocol.md) and the [server API](https://github.com/EJ6612/Rockgel-Server/blob/main/docs/cloud-api.md), and teams work with the Android app (checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators and with the Android app in an Android 11 emulator). Vendors and Wi-Fi-only groups not built yet |

### R12 | Accounts and web portal

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R12.1a | Partners, coordinator and vendors have accounts; viewers don't | 🚧 In progress | Starting a team, and partner and coordinator invites, need an account; viewers join without one (Built; a viewer without an account and a partner with one checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators and with the Android app in an Android 11 emulator) |
| R12.1b | An account belongs to one server; solo and Wi-Fi-only use needs none | 🚧 In progress | An account stays on the server it was made on: the Sharing screen can't change the server while signed in. Using the app alone never needs one (Built; not yet run in Xcode) |
| R12.1c | The team cloud belongs to the group; viewers read it with their key | 🚧 In progress | Partners' and the coordinator's devices write the team cloud; a viewer reads it with its device key's grant (Built; a viewer checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators) |
| R12.1d | One account per vendor business, kept apart from its team link | ⬜ Not started | |
| R12.2a | Username 3–30 characters; password of 10 or more not on a common list | 🚧 In progress | 3 to 30 letters, digits or _; passwords of 10 or more characters, not on Android's list of common passwords, not the username (Built and checked against a local Rockgel server; not yet run in Xcode) |
| R12.2b | No email, phone number or real name | 🚧 In progress | Only a username and password are asked for (Built; not yet run in Xcode) |
| R12.2c | Proof of work before an account is made | 🚧 In progress | Solves the server's challenge before creating the account (Built; an account created against a local Rockgel server in the iOS 26.3 simulator) |
| R12.2d | Consent screen with the privacy policy and terms first | 🚧 In progress | Create Account says what the server keeps, links its privacy policy and terms of use, and needs the user to agree (Built; Create Account stays off until the switch is on, in the iOS 26.3 simulator) |
| R12.3a | Password never leaves the device; login and unlock keys | 🚧 In progress | PBKDF2 (600,000 rounds) and HKDF give the login and unlock keys; matches values worked out from docs/cloud-api.md (Built and checked against a local Rockgel server; not yet run in Xcode) |
| R12.3b | Keyring stored encrypted on the server | 🚧 In progress | The keyring is sealed with the account key, which the password and the recovery code each wrap (Built and checked against a local Rockgel server; not yet run in Xcode) |
| R12.3c | 24-character recovery code shown once, with a warning | 🚧 In progress | Shown once after creating an account or making a new one, with the warning and an "I've saved my recovery code" switch; signs in and sets a new password (Built and checked against a local Rockgel server; shown with its switch in the iOS 26.3 simulator, signing in with it not yet run in Xcode) |
| R12.4a | Up to 20 devices at once | 🚧 In progress | The server's limit; the app says when the account already has 20 devices (Built; not yet run in Xcode) |
| R12.4b | Signing in on a new device brings back team, role and plan | 🚧 In progress | The team is kept in the account's keyring, and signing in on a new device joins it again with the same role (Built; not yet run in Xcode) |
| R12.4c | Each device signs with its own keys | ✅ Done | Each device makes its own signing key, certified by the member's key, and signs every change with it (Built; checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators) |
| R12.4d | Devices and 30 days of sign-ins listed | 🚧 In progress | The Account screen lists devices (name, platform, last used) and the sign-ins of the last 30 days with their IP addresses (Built; checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators) |
| R12.4e | Sign out a device from itself, another device or the portal | 🚧 In progress | Sign out this phone, or another device with the password; a phone signed out this way says so and doesn't keep the password typed before. A partner's phone then removes the device from the roster and replaces the group's secret (Built; signing out another device checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators, signing out this phone and replacing the secret after a sign-out not yet run) |
| R12.5 | "Require approval in the app" setting | 🚧 In progress | The setting, off by default; turning it off needs the password. A new sign-in shows its code and waits; signed-in phones are asked when the app comes to the front and on the Account screen (Built; approving on the Account screen and from the alert, and declining, checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators; turning it off not yet run in Xcode) |
| R12.6 | Password or recovery code changes need the current one | 🚧 In progress | Changing the password needs the current one or the recovery code, and a new recovery code needs the password; other devices stay signed in (Built and checked against a local Rockgel server; both open in the iOS 26.3 simulator, not yet changed there) |
| R12.7a | Delete the account in the app, at once, after password and warning | 🚧 In progress | Delete Account on the Account screen, after the password and a warning; nothing changes on the phone until the server accepts (Built and checked against a local Rockgel server; the warning opens in the iOS 26.3 simulator, not yet deleted there) |
| R12.7b | Deleting removes everything the account has on the server | 🚧 In progress | The server deletes it; checked that the account's devices and sign-in stop working at once (Built and checked against a local Rockgel server; not yet run in Xcode) |
| R12.7c | Leaves the team first; last partner deletes the team's data | 🚧 In progress | Partners' phones see a deleted account missing from the team's member list and remove its member (Built; not yet run). Leaving first from the deleting phone not built yet |
| R12.7d | Says what deletion can't reach | 🚧 In progress | The warning says the plan on the user's devices and copies on other people's devices aren't deleted (Built; not yet run in Xcode) |
| R12.7e | A partner can delete the team's data on the server | ⬜ Not started | |
| R12.8 | Web portal | ➖ Server | Opened from the Account screen, at the address the server gives (Built; not yet run in Xcode) |
| R12.9 | Accounts and devices follow the documented API and protocol | 🚧 In progress | Follows docs/cloud-api.md's account calls (Built and checked against a local Rockgel server; not yet run in Xcode) |

### R13 | Wi-Fi sync

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R13.1a | Wi-Fi-only groups never contact a server | ⬜ Not started | |
| R13.1b | Server-first joining and removing always go through the server | ✅ Done | Joining, removing and leaving a server-first team go through the server; over Wi-Fi a new device is never accepted (Built; checked against a local Rockgel server) |
| R13.1c | Sharing screen shows the sync method, unchangeable | ✅ Done | Sharing shows "Online through [server]", with no way to change it (Built; checked against a local Rockgel server in the iOS 26.3 and 18.6 simulators) |
| R13.1d | Asks for local network access first | ✅ Done | Declares local network access and the `_rockgel-sync._tcp` service, so the system asks the first time Wi-Fi sync runs (Built; the simulator doesn't ask) |
| R13.2a | Join a Wi-Fi-only group in person by QR code | ⬜ Not started | |
| R13.2b | Matching 6-digit code on both phones, 2-minute limit | ⬜ Not started | |
| R13.2c | Joining finishes only once both phones save it | ⬜ Not started | |
| R13.2d | New member gets role, members and secret (or vendor key) | ⬜ Not started | |
| R13.3a | Any member can tap Sync over Wi-Fi | 🚧 In progress | Partners, the coordinator and viewers, with no pairing; vendors come with R11.3 (Built; checked by unit tests, including two phones finding each other by DNS-SD and syncing over TCP in the iOS 26.3 simulator; not yet tried between two devices or with Android) |
| R13.3b | Sync now offers Wi-Fi when the server can't be reached | 🚧 In progress | Sync Now syncs over Wi-Fi by itself when the server can't be reached, instead of saying so and offering Sync over Wi-Fi (Built; not yet run offline) |
| R13.3c | Looks for 60 seconds, syncs once with each phone, never on its own | 🚧 In progress | Looks for 60 seconds and syncs once with each phone; ends early once every other device in the roster has synced (Built; checked by unit tests, including two phones finding each other by DNS-SD and syncing over TCP in the iOS 26.3 simulator; not yet tried between two devices or with Android) |
| R13.3d | Shows each step with progress, and can be cancelled | ✅ Done | The Sharing screen shows the search with a countdown, who has synced, and the result, with Stop (Built) |
| R13.3e | Carries on in the background with a notification | 🚧 In progress | Carries on in the background for as long as iOS allows (about 30 seconds), with no notification; iOS can't keep the full minute going |
| R13.4a | Same data as online sync | 🚧 In progress | The same envelopes as the group mailbox, and a snapshot for a member away more than 30 days (Built; checked by unit tests, including two phones finding each other by DNS-SD and syncing over TCP in the iOS 26.3 simulator; not yet tried between two devices or with Android) |
| R13.4b | Passes changes on exactly as signed | ✅ Done | Envelopes go on byte for byte, still signed by their author (Built) |
| R13.4c | A change reaches everyone however it travels, applied once | ✅ Done | Each envelope id is applied once; partners' and the coordinator's phones send Wi-Fi changes on to the server (Built; checked by unit tests) |
| R13.4d | Vendors sync only with a partner or coordinator, getting only their share | ⬜ Not started | |
| R13.4e | Server-first Wi-Fi sync stops with online sync | ✅ Done | No Wi-Fi sync once online sync has stopped after the wedding (Built) |
| R13.5a | Names and roles shared on every Wi-Fi sync | ✅ Done | Each hello carries the member's name and role, checked against the roster (Built; checked by unit tests) |
| R13.5b | Wi-Fi-only removals hand out the new secret over Wi-Fi | ⬜ Not started | |
| R13.5c | A missed group secret can arrive over Wi-Fi | ✅ Done | The phone on the newer epoch passes on the sealed rekey from the bundle (Built; checked against a local Rockgel server) |
| R13.6a | Encrypted with new keys for every connection | ✅ Done | Ephemeral P-256 keys for every connection, with AES-256-GCM frames (Built; keys checked against values worked out separately) |
| R13.6b | Proof of membership before any data | ✅ Done | Each phone signs the connection's transcript with its device key, checked against the roster; someone removed is refused (Built; checked by unit tests) |
| R13.6c | Finds phones by a tag that changes every hour | ✅ Done | Tags from the group's Wi-Fi key and the hour (Built; checked against values worked out separately) |
| R13.6d | At most one connection at a time from each device | ✅ Done | One incoming connection per address, and a cap on all of them (Built) |
| R13.7 | Wi-Fi sync documented in the sync protocol, and followed | 🚧 In progress | Followed for server-first teams; Wi-Fi-only groups and vendors still to come, and not yet tried with Android |

### R14 | Privacy and offline use

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R14.1 | Everything but online sync works offline | ✅ Done | |
| R14.2 | Collects and sends nothing without the user's action | ✅ Done | |
| R14.3 | No third-party tracking libraries or servers | ✅ Done | |
| R14.4 | Connects only to the chosen server, and on Wi-Fi only to the group's phones | ✅ Done | Connects only to the chosen server: checking a server entered on the Sharing screen, and the account calls to the account's server |
| R14.5 | Online features off by default, behind a consent screen | 🚧 In progress | Nothing goes online until the user starts or joins a team or creates an account; each says which server it uses and that the plan is encrypted first, and Create Account says what the server keeps (Built; not yet checked against the SRS's full list of what the server can and can't see) |
| R14.6 | Everything sent to a server encrypted on the phone | 🚧 In progress | Plan changes, the team cloud, join requests and the keyring are encrypted on the phone first (R11.6a, R11.7d, R12.3b) (Built; not yet checked with a network capture) |
| R14.7 | Troubleshooting email opened in the user's own email app | ✅ Done | |
| R14.8 | Backups leave the phone only when the user saves or shares them | 🚧 In progress | Written only to a file the user saves or the folder they chose (Built; not yet run in Xcode) |

### R15 | Performance and accessibility

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R15.1 | Under 5% janky frames with the demo wedding plus 50 events | 🚧 In progress | Not yet measured with Instruments |
| R15.2 | Main screens switch in under 1 second | 🚧 In progress | Not yet measured |
| R15.3 | Every control read aloud by VoiceOver | 🚧 In progress | Not yet audited with VoiceOver |
| R15.4 | 44×44 pt touch targets and 4.5:1 text contrast | 🚧 In progress | Not yet audited with Accessibility Inspector |

### R16 | Releases and licence

| ID | Requirement | Status | Notes |
|---|---|---|---|
| R16.1 | Each release on GitHub Releases as a signed APK | ➖ Android | See the Android repository |
| R16.2 | iOS releases tagged and on TestFlight | ⬜ Not started | No tags or TestFlight build yet |
| R16.3a | App under GPL-3.0-or-later | ✅ Done | |
| R16.3b | Server under AGPL-3.0-or-later | ➖ Server | |
| R16.3c | LICENSE starts with "Copyright (C) 2026 Elijah Dodge" | ⬜ Not started | LICENSE starts with the licence text, not the copyright line |
| R16.3d | SPDX identifier in every source file | ⬜ Not started | None of the 109 Swift files has one |
| R16.4 | F-Droid inclusion request submitted | ➖ Android | |
| R16.5 | Listed on F-Droid | ➖ Android | |

## Stretch requirements (Section 2b)

### S1 | Custom notification sound

| ID | Requirement | Status | Notes |
|---|---|---|---|
| S1.1 | Pick a reminder sound in Profile | ⬜ Not started | |

### S2 | Create linked items in place

| ID | Requirement | Status | Notes |
|---|---|---|---|
| S2.1 | New vendor or checklist from the event form | ⬜ Not started | |
| S2.2 | New event or checklist from the vendor form | ⬜ Not started | |
| S2.3 | New event or vendor from the checklist form | ⬜ Not started | |
| S2.4 | The new item is saved and linked | ⬜ Not started | |

### S3 | Search

| ID | Requirement | Status | Notes |
|---|---|---|---|
| S3.1 | Search event titles from the Schedule | ⬜ Not started | |
| S3.2 | Search checklist items from Checklists | ⬜ Not started | |
| S3.3 | Results update as you type and open the item | ⬜ Not started | |

### S4 | Checklist notes with formatting and photos

| ID | Requirement | Status | Notes |
|---|---|---|---|
| S4.1 | Markdown notes on checklists | ⬜ Not started | |
| S4.2 | Photos in the notes | ⬜ Not started | |
| S4.3 | Notes and photos backed up and synced | ⬜ Not started | |

### S5 | Premade checklists

| ID | Requirement | Status | Notes |
|---|---|---|---|
| S5.1 | Premade checklists offered at the end of setup | ⬜ Not started | |
| S5.2 | Accept all, choose some, or skip | ⬜ Not started | |

### S6 | Wedding colours

| ID | Requirement | Status | Notes |
|---|---|---|---|
| S6.1a | Up to 5 wedding colours, each with an optional name | ⬜ Not started | |
| S6.1b | Colours are part of the plan: backed up and synced; viewers can't change them | ⬜ Not started | |
| S6.1c | Colours added on two devices before a sync are all kept | ⬜ Not started | |
| S6.2a | Tap for the accent, tap again to clear, hold to edit | ⬜ Not started | |
| S6.2b | The accent is each member's own setting | ⬜ Not started | |
| S6.2c | All colours built from the accent with 4.5:1 contrast | ⬜ Not started | |

### S7 | PDF export and vendor call sheets

| ID | Requirement | Status | Notes |
|---|---|---|---|
| S7.1 | Export schedule, vendors and checklists to PDF | ⬜ Not started | |
| S7.2 | One-page call sheet for a vendor | ⬜ Not started | |
| S7.3 | New call sheets offered after running-late mode | ⬜ Not started | |

### S8 | App store listings

| ID | Requirement | Status | Notes |
|---|---|---|---|
| S8.1 | Listed on Google Play after the closed test | ➖ Android | |
| S8.2 | iOS app on the App Store | ⬜ Not started | |

### S9 | Running-late mode

| ID | Requirement | Status | Notes |
|---|---|---|---|
| S9.1 | An event can follow another with a minimum gap | ⬜ Not started | |
| S9.2 | At most one event followed; loops refused | ⬜ Not started | |
| S9.3 | Starts on a later drag or edit, or "Running late" | ⬜ Not started | |
| S9.4 | Following events move down the chain, never earlier | ⬜ Not started | |
| S9.5 | Preview of every move, confirm or cancel | ⬜ Not started | |
| S9.6 | "Who to tell" list with Call and Text | ⬜ Not started | |
| S9.7 | Reminders move with their events | ⬜ Not started | |

### S10 | Vendors in several weddings

| ID | Requirement | Status | Notes |
|---|---|---|---|
| S10.1 | A vendor phone joins several weddings | ⬜ Not started | |
| S10.2 | Weddings listed by date, each opening its schedule | ⬜ Not started | |
| S10.3 | Each wedding kept separate | ⬜ Not started | |
| S10.4 | Weddings over 7 days past move to Past | ⬜ Not started | |

### S11 | Worker accounts for vendors

| ID | Requirement | Status | Notes |
|---|---|---|---|
| S11.1 | A vendor's account adds worker accounts by invite | ⬜ Not started | |
| S11.2 | Workers see the vendor's share, read-only | ⬜ Not started | |
| S11.3 | Removing a worker cuts off their devices and replaces the vendor key | ⬜ Not started | |
| S11.4 | The couple sees the vendor once, with a worker count | ⬜ Not started | |
