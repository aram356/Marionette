# Searching the network only when asked: design

- **Issue:** [#1](https://github.com/aram356/Marionette/issues/1)
- **Pull request:** [#2](https://github.com/aram356/Marionette/pull/2)
- **Plan:** [2026-12-29-search-when-asked.md](../plans/2026-12-29-search-when-asked.md)
- **Status:** approved on 2026-12-29. Written after the code: commit `1b25740` was built from decisions
  made in conversation, and this document records them. On 2027-01-01 the owner agreed to two changes of
  design: a search waits for the answer to the Local Network question, and events end it, not a time
  limit. It then goes on for as long as the library is on screen, which makes a setting for continuous
  search needless.

## Why

The library starts a Bonjour search as soon as it appears and keeps it open until the app quits, even
behind a session. That uses the network and the battery when nobody is looking for a computer, and on a
fresh install it makes iOS ask for Local Network access before the person has done anything that needs
it. Nothing on screen says how to look again, and the empty library offers no button for the next step.

## Goals

- The app is quiet on the network until the person asks it to search, or has turned on a setting that
  does.
- Searching, and searching again, are visible controls.
- The empty library leads to both ways of getting a computer: searching and adding one manually.
- Once asked, the library shows who is there now, without being asked again.
- People who want the search to start with the app can have that.

## Not goals

- Changing how machines are found or resolved, or which services count.
- Remembering found machines between launches.
- Noticing that the device has moved to another network.

It would have failed if a launch with the setting off made iOS ask for Local Network access, or if the
app searched while nobody can see the library.

## Approaches

What starts a search:

| Approach | Trade-off |
|---|---|
| **The person, or a setting that is off by default** (chosen) | Quiet until then, and the iOS question comes with the search that needs it. |
| The library, each time it appears | The list is there without a tap. It searches unasked, and iOS asks at launch. |

What ends it:

| Approach | Trade-off |
|---|---|
| **The library leaves the screen** (chosen) | The list and the green dots show who is there now, and a Mac that wakes up appears by itself. The network is used for as long as the library is looked at. Bonjour asks less and less often the longer a search goes on, so the cost should be small; it has not been measured. |
| A time limit of 10 s, with a setting for a continuous search | What issue #1 proposes, and what the pull request did until its fourth review. The list is out of date as soon as the time is up, whatever takes longer than that needs a rule of its own, and the setting is a second kind of search with rules of its own. |

For the first search, during which iOS asks for Local Network access:

| Approach | Trade-off |
|---|---|
| **Wait for the answer** (chosen) | The time of the search starts when iOS lets the app look, so Macs appear without another tap however long the question is up. Learning that takes one more DNS-SD call, whose behaviour during the question only a device can show. |
| Start over when the app returns to the front | No new call. The question does not have to take the app out of front, and then the search has ended before the person has answered. This is what the pull request did until its fourth review. |
| Say that another search is needed | Simple and certain. The first thing a new user does then fails, and has to be done twice. |

## Design

### A search

- It starts from the Refresh button in the toolbar, pulling the library down, ⌘R, or Search This
  Network in the empty library.
- It goes on for as long as the library is on screen. It pauses while a session covers the library, and
  while none of the library's windows is on screen, as in the background: the app then leaves the network
  alone. When the library is on screen again the search resumes by itself. The library's own sheets, such
  as Settings, do not pause it.
- The first answers get **1.5 s** from when iOS lets the app look. Until then the library shows that it is
  searching, and what was listed before stays, so cards do not blink. Afterwards the list and the green
  dots of saved computers show who is there, and follow those who come and go.
- A search that resumes does not show that it is searching. Nobody asked for a new look, so a Mac that is
  slow to answer must not go and come back: those that were listed get **10 s**, which leaves time to ask
  a second time. Whoever has not answered by then leaves the list.
- Starting a search while one runs replaces it: there is never more than one.
- Browsing that fails is tried again every **2 s**. It then starts from scratch, since Macs can have left
  or moved meanwhile, and those that were listed get the same 10 s. Failing again does not prolong them.
- Computers are listed by name, however late they answer.
- A machine that has been renamed or has moved to another address is listed once, as it is now.

### The Local Network question

- While iOS asks, the search waits for the answer, however long that takes. The library shows that it is
  searching.
- After Allow, the 1.5 s start, and Macs appear without another tap. After Don't Allow, the library says
  that access is off.
- The app learns the answer from a service of its own, `_marionette._tcp`, which it registers for this
  device only, so that nothing goes out on the network. iOS confirms the registration when it allows
  access, and refuses it when it does not. Browsing by itself does not tell: it is silent while iOS asks,
  and on a network without machines too. A computer that answers also shows that access is on.
- Should iOS neither confirm nor refuse, the library shows that it is searching until a computer answers.
  Refresh therefore stays enabled while a search waits.
- Browsing or a registration that iOS refuses is tried again every **2 s** while the library is on
  screen, and at once when the app returns to the front. Once the person has answered, iOS refuses without
  asking again, and nothing goes out on the network. Access that is allowed, behind the question or in
  Settings, is therefore noticed without a tap and without the app having left the front.
- iOS may refuse the search that makes it ask before the person has answered. A denial therefore counts
  only once the app has stayed in front for another **1 s**. Until then the library stays as it is.
- The library goes on saying that access is off until a computer answers, or until a try has had its
  1.5 s without being refused. A try that is refused again changes nothing on screen.

### Leaving the app

- Control Center, a system question and the like, which take the app out of front for a moment, do not
  pause a search.
- Returning starts no search that had not been asked for.
- What counts is all of the library's windows: a second one that opens, closes or goes to the background
  changes nothing while another is on screen. A window with one of a session's displays does not count.

### Settings

Settings has a **Local Network** section with one switch, **Search at Startup**. It is off by default and
is remembered. With it on, the search starts at each launch, once the app is in front. It first applies to
the next launch.

### The empty library

- With nothing saved and nothing found it says No Computers and offers **Search This Network**
  (prominent) and **Add Manually**.
- After a search without results the title is No Computers Found, and both buttons stay.
- The tip that points at + appears once a search has found Macs, not before.
- With access denied, the title says so, with a line on why it matters, and **Open Settings** takes the
  place of Search This Network. The answer is then where the person tapped, at the largest text size too.
  With computers in the library the same explanation is a card above them. The library scrolls up to it,
  and the tip that asks for a donation gives up its place at the top.

### VoiceOver

- While the library shows that it is searching, the button, or the progress indicator beside On This
  Network, says Searching.
- What a search has come to is announced once, when its first answers are in: how many computers it found,
  saved ones included, that it found none, or that access is off. After that, only what changes the answer
  is announced: the first computer after none, access that goes off, and what is found once it is on.
  Computers that come and go are not.
- Only a search that the person starts is announced, not that of Search at Startup.
- Nothing is announced while a search waits for the answer to the Local Network question, unless iOS has
  refused it meanwhile. What there is to say while the app is not in front or a session covers the library
  is said afterwards, if it still holds.

### Where it lives

- `LibrarySearch` (`MarionetteKit`) decides. All that happens to a search is an event: the person asks, the
  library is covered or its last window goes, the app comes and goes, the network reports, a wait is over. One function turns each
  event into the new state and a list of effects. It has no clock and no network, so its tests need
  neither.
- `LibraryModel` carries out the effects: it browses, waits and passes on announcements. `LibraryView` and
  `SettingsView` only call it. `SessionStore` says when a session covers the library, and each of the
  library's windows whether it is on screen.
- `BonjourDiscoveryProvider` finds out who is on the network, and keeps trying for as long as it is
  listened to. It reports that the app may look (`DiscoveryEvent.started`), also when it has had to start
  over, who is there, or that access is refused. It remembers nothing from one try to the next: how long a
  Mac stays listed is for `LibrarySearch` alone. The app's `NSBonjourServices` lists `_marionette._tcp`.
- `RemoteDesktopCore` does not change.

## Calls made in the design

These were not asked for in so many words. The first two were listed for approval and approved with the
change of design. The others follow from it and are the author's.

- No time limit, which differs from issue #1, and no Search Continuously, which it also proposes.
- Pausing behind a session and in the background, and resuming by itself.
- Not pausing for the library's own sheets: behind a sheet on an iPad the library is still visible.
- Resuming without showing that the library is searching, so that closing a session does not move anything,
  and giving those that were listed 10 s. A Mac that has gone meanwhile is listed for that long.
- Trying again every 2 s while access is off or browsing fails, rather than only when the app returns.

## Constraints and dependencies

- iOS decides when to ask for Local Network access: at the first use of the network, once per install.
- Apple publishes no way to ask whether the app has access, and says that iOS may refuse an operation
  before the person has answered
  ([TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)).
  Others [learn it](https://nonstrict.eu/blog/2024/request-and-check-for-local-network-permission/) from a
  service that they publish on the network and find again. That a registration for this device only waits
  for the answer in the same way is an assumption. It has been tried only on a Mac with access, where the
  confirmation took milliseconds.
- Only a device can show what happens during the question: the simulator has no local network privacy.
  In each case that is open, Macs appear after Allow without another tap. What differs is what the library
  says behind the question:
  - iOS confirms the registration before the person has answered. The 1.5 s then start too early, and the
    library says No Computers Found, which VoiceOver announces, until the person has answered.
  - iOS refuses the browsing or the registration before the person has answered. After the 1 s, which is an
    estimate, the library says that access is off, and VoiceOver announces it, until the person has
    answered. It stays as it is for as long as the question keeps the app out of front.
- TN3179 says that iOS records the person's answer and does not ask again, and advises apps to try again
  after an early refusal. It does not say whether a try while the question is up makes iOS ask a second
  time. That has to be seen on a device too.
- Every new string has a zh-Hans value. They still need checking by a native speaker.
- Nothing has to land before this change.

## Acceptance criteria

1. With the setting off, launching the app starts no search and iOS asks nothing.
2. Each of the four ways in starts a search, which goes on while the library is on screen: a Mac that
   appears or leaves does so in the list without another tap.
3. Nothing is browsed while a session covers the library or none of its windows is on screen. Afterwards
   the search resumes, and the cards that are still right do not blink.
4. The empty library offers Search This Network and Add Manually, and says No Computers Found after a
   search without results.
5. Search at Startup starts the search at each launch, is off on a fresh install and is remembered.
   Without it, coming back to the app starts no search that had not been asked for.
6. The first search finds Macs once the Local Network question has been answered with Allow, without
   another tap, however long it was up, whether iOS refused the search before that or not, and whether the
   app left the front or not.
7. A search that ends in a denial says so on screen without any scrolling by the person, at every text
   size, and goes on saying so without a break until access is on.
8. VoiceOver says what a search that the person started has come to.
