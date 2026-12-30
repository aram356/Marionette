# Searching the network only when asked: design

- **Issue:** [#1](https://github.com/aram356/Marionette/issues/1)
- **Pull request:** [#2](https://github.com/aram356/Marionette/pull/2)
- **Plan:** [2026-12-29-search-when-asked.md](../plans/2026-12-29-search-when-asked.md)
- **Status:** approved on 2026-12-29. Written after the code: commit `1b25740` was built from decisions
  made in conversation, and this document records them.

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
- People who prefer the old behaviour can have it back.

## Not goals

- Changing how machines are found or resolved (`BonjourDiscoveryProvider`), or which services count.
- Remembering found machines between launches.
- Noticing that the device has moved to another network.

It would have failed if a launch with both settings off made iOS ask for Local Network access, or if a
search kept running after its time without the person having chosen that.

## Approaches

| Approach | Trade-off |
|---|---|
| **Search when asked, with two opt-in settings** (chosen) | Quiet by default and the iOS question comes with the search that needs it. What is on screen can be out of date until the next search. |
| Keep searching, but pause behind a session | A small change, and the list stays current. It still searches unasked, and iOS still asks at launch. |
| One short search at every launch | Found computers appear without a tap. It still searches unasked, and iOS still asks at launch. It is offered as a setting instead. |

## Design

### A search

- It starts from the Refresh button in the toolbar, pulling the library down, ⌘R, or Search This
  Network in the empty library.
- It lasts **10 s**. A machine gets 5 s to say where it is and is asked again 2 s later; 10 s leaves
  room for the second answer.
- The first answers get **1.5 s**. Until then the library shows that it is searching, and what the
  previous search found stays, so cards do not blink. Afterwards, what was not found again goes.
- When it ends, what it found stays on screen until the next search. The green dots of saved
  computers and the cards under On This Network therefore show what the last search found, not what is
  there now.
- Starting a search while one runs replaces it: there is never more than one.
- If browsing fails during a search, it is tried again 2 s later, and what was already found stays, also
  when that happens before the first answers are in.
- Computers are listed by name, however late they answer.
- A machine that has been renamed since the last search is listed once, under its new name.

### Leaving the app

- A search during which the app leaves the front starts over on return. The iOS Local Network question takes
  the app out of front too, and can stay up for longer than a search lasts, so the first search on a
  fresh install relies on this.
- Returning starts no search that was not already running.
- If access to the local network is denied, returning does not search again. Refresh does.

### Settings

Settings has a **Local Network** section. Both switches are off by default and are remembered.

| Switch | Effect |
|---|---|
| Search Continuously | A search runs from the moment this is turned on, and from every launch, for as long as the app runs, sessions included. The list shows who is there now. Refresh never turns this on; it interrupts the running search for a fresh start. |
| Search at Startup | One 10 s search at each launch, once the app is in front. It first applies to the next launch. |

Search Continuously includes searching at startup. While it is on, Search at Startup is shown **on and
dimmed**, and returns to the person's own choice when Search Continuously is turned off.

Turned on during a search, Search Continuously takes that search over, and computers that have left
since it began go from the list. The list of a continuous search is also empty while browsing has
failed, until the next try is answered.

Turning Search Continuously off ends its search. If the first answers are still on their way, the
search gets the 10 s of any other.

### The empty library

- With nothing saved and nothing found it says No Computers and offers **Search This Network**
  (prominent) and **Add Manually**.
- After a search without results the title is No Computers Found, and both buttons stay.
- The tip that points at + appears once a search has found Macs, not before.
- With access denied, the explanation of how to allow it appears as well.

### Where it lives

The behaviour is in `LibraryModel` (`MarionetteKit`), with unit tests. `LibraryView` and `SettingsView`
only call it. `BonjourDiscoveryProvider` and `RemoteDesktopCore` do not change.

## Calls made in the design

These were not asked for in so many words. They were listed for approval, and approved with the design.

- The length of a search, and keeping its results until the next one.
- Starting an interrupted search over on return.
- Continuing a continuous search behind a session.
- Showing Search at Startup on while it is dimmed. The coding guide says that a toggle that does not
  apply is switched off; here the app does search at startup in that state, so off would be wrong.

## Constraints and dependencies

- iOS decides when to ask for Local Network access: at the first use of the network, once per install.
- Every new string has a zh-Hans value. They still need checking by a native speaker.
- Nothing has to land before this change.

## Acceptance criteria

1. With both settings off, launching the app starts no search and iOS asks nothing.
2. Each of the four ways in starts a search, which stops using the network after 10 s and leaves what
   it found on screen.
3. The empty library offers Search This Network and Add Manually, and says No Computers Found after a
   search without results.
4. Search at Startup makes one search at each launch, and coming back to the app makes no second one.
5. Search Continuously searches from the moment it is turned on and from every launch, for as long as
   the app runs. Refresh interrupts it and it goes on. Turning it off ends it.
6. Both settings are off on a fresh install and are remembered.
7. A search interrupted by leaving the app starts over on return, and finds Macs after the Local
   Network question has been answered with Allow.
