# Low Data quality in Standard mode: design

Issue: [aram356/Marionette#3](https://github.com/aram356/Marionette/issues/3)

Status: proposed. The choices under [To confirm](#to-confirm) are the author's and await approval.

## What and why

Standard mode gets a third quality, **Low Data**, beside Adaptive and Full. It is for a connection that is
slow or metered, with a Mac that has no High Performance mode (an Intel Mac) or is reached through an SSH
tunnel. Adaptive, the lighter of today's two, takes 16–18 Mbit/s while a 4K screen scrolls.

Low Data gives up smooth motion. It keeps the picture's full size, so text stays sharp, and it must still
feel connected: a change shows as soon as it does in Adaptive, and the pointer has the right shape.

## What was measured

An Intel Mac Pro on macOS 26.7.5 with a 3840 × 2160 Retina screen, over a local network with the viewer on
Wi-Fi. A test app on the Mac played the same steps each time, and a trial version of Low Data in
`marionettectl` received them.
Mbit/s received, averaged over each step of 6 s:

| Picture | Least time between requests | One pixel armed | Runs | Scrolling | Animation | Pointer shapes that arrived |
|---|---|---|---|---|---|---|
| Adaptive, as today | the Mac sends by itself | – | 2 | 16.0–17.7 | 6.7–16.7 | 10 of 11 |
| **Full size** | **125 ms** | **yes** | **2** | **6.0–7.0** | **9.6–9.7** | **10 of 11** |
| Full size | 250 ms | yes | 2 | 4.4–4.6 | 6.9–7.2 | 10 of 11 |
| Full size | 125 ms | no | 1 | 18.0 | 8.6 | 2 of 11 |
| Half size | 125 ms | yes | 1 | 5.7 | 3.9 | 9 of 11 |
| Half size | 125 ms | no | 1 | 5.6 | 2.8 | 2 of 11 |

The bold row is this design. "One pixel armed" is explained under [Design](#design).

- **Scrolling takes about 60 % less** than Adaptive.
- **Animation shows no clear saving**: Low Data lies within what Adaptive took.
- **A still screen and typing** take under 1 Mbit/s in every row, Adaptive included, so there is little to
  save.
- **The first change after a pause comes about as soon as in Adaptive**: 45 and 95 ms after a pointer move
  (the medians of two runs), against 90 and 100 ms.
- **The Mac sends one complete picture for each request**, about 6 a second here, where Adaptive sends
  about 20. It also sends its refinement strips, which sharpen the picture, without being asked. The figures
  include them.
- **Updates do not say how smooth the motion is**, because each strip is one. While scrolling, Low Data had
  39–47 updates a second for its 5–7 complete pictures. This document counts complete pictures: updates that
  change at least three quarters of the screen.
- **A still picture is as sharp as in Adaptive**: 42.4 dB against the exact picture for both, on a screen of
  text.
- **Switching in a session saves as much.** A session that began in Adaptive and changed to Low Data took
  6.9 Mbit/s for scrolling: arming one pixel replaces the arming of the whole picture.
- **On a connection held to 4 Mbit/s, pictures do not queue up.** Both qualities filled it, in one run each.
  Low Data showed 3.2 complete pictures a second while scrolling, against 1.5 in Adaptive, and 1.8 against
  3.0 in the animation. After the test app quit, the last complete picture came after 1.8 s, against 1.6 s
  without the limit.
- **Asking again does no harm.** With a request repeated after 200 ms without an answer, 42 times in one
  run, the Mac sent no more pictures than otherwise.

### Pauses

An average hides a pause, so a longer scroll of 36 s was measured too, four times for each quality:

| Picture | Mbit/s | Complete pictures a second | Longest wait for one, each run | Waits over 0.5 s |
|---|---|---|---|---|
| Adaptive, as today | 15.4–18.4 | 15.3–21.8 | 0.07, 0.08, 0.46 and 0.62 s | 2 |
| Low Data | 6.5–7.3 | 6.5–7.7 | 0.27, 0.27, 0.48 and 0.81 s | 2 |

- **Both qualities pause when the viewer's computer is busy.** It was building other software during some of
  the runs. Its load was recorded in all but the first of each quality, and there every wait over 0.5 s came
  while the load was far above its number of cores. In the calmest runs the longest wait was 0.07 s in
  Adaptive and 0.27 s in Low Data. The router answered within 53 ms throughout.
- **Sending a request again sooner does not help.** Three more runs did so after 0.5 s. Two had no wait over
  0.22 s. The third, on a very busy computer, had one of 2.73 s in spite of the repeated requests.
- **One wait is unexplained**: 1.23 s in one of the 6 s scrolls in Low Data. The app's request had gone out, and
  for 1.1 s nothing at all arrived. Neither the network nor the computer's load was watched then.

## Goals

1. Low Data can be chosen in a computer's settings, which keep it, and in a session's Quality menu, where the
   choice lasts for that session. The other two work the same way today.
2. On the steps above, scrolling takes at most half of what Adaptive takes on the same Mac.
3. A still picture becomes as sharp as in Adaptive: within 1 dB of it, both against the exact picture.
4. Pointer shapes arrive about as often as in Adaptive.
5. Changing between the three qualities needs no new connection.
6. The picture never stops because a request went unanswered.
7. In 36 s of scrolling, no wait for a complete picture is longer than 1 s, unless Adaptive has one as long in
   the run beside it.
8. On a connection held to 4 Mbit/s with 100 ms of delay each way, scrolling shows at least as many complete
   pictures a second as Adaptive in the run beside it. No wait for one is longer than 2 s, and the screen settles
   within 4 s of the motion stopping, unless Adaptive takes as long.

## Not goals

- **High Performance.** It has no quality choice and gets none. The app already uses the Mac's lighter video
  profile on cellular and metered networks.
- **Plain VNC.** It keeps its two qualities, in a session and in a computer's settings.
- **Turning Low Data on by itself**, from the connection's speed or iOS's Low Data Mode.
- **A setting for the rate.**

## Approaches

| Approach | For | Against |
|---|---|---|
| **Full size, the app asks for each update** (proposed) | Sharp text. A small change: no message or size the app does not use today | Choppy motion, and no clear saving on animation |
| The same at half size | Took less for animation too: 3.9 Mbit/s in one run | Soft text, and unreadable on a screen that is not Retina. Needs `SetServerScaling`, a rule for each kind of screen, and an answer for a Mac that does not scale |
| Have the Mac space its updates out | The least code | The Mac ignores the interval for Adaptive pictures |

Half size can be added later without undoing anything here.

## Design

Low Data uses Adaptive's encodings and differs only in who decides when an update goes.

**The app asks.** It sends an incremental `FramebufferUpdateRequest`, and the Mac answers when something
changes. After any update has ended, the next request goes as soon as 125 ms have passed since the last one.
After a pause a request is therefore already waiting at the Mac, and the first change comes without delay.
Only the request for the whole picture, which goes with every arming, does not wait.

**Any update counts.** An update the Mac sends unasked is treated like an answer. There is then always a
next request, and still never more than one in 125 ms.

**A request is repeated only when nothing comes.** If no update has begun 2 s after a request, it goes again.
Once an update has begun, the app waits for its end, however long that takes: on a slow connection the first
picture alone can take more than 2 s, and requests sent meanwhile could add to what is already late. This also
holds when updates are armed again in the middle of one, by a new layout, a picture that cannot be decoded, a
change of quality or a return from the background.

**At most one request waits to be sent.** Every arming starts the 125 ms afresh and cancels a request still
waiting from before, and so do going to the background, leaving Low Data and the end of the session. Otherwise
an app that is away for less than 125 ms would send that request too soon after the new one.

**One pixel stays armed.** `AutoFrameBufferUpdate` is sent at interval 0 for the pixel at 0, 0 instead of the
whole picture, just before the first request, which is the order that was measured. With automatic updates
off altogether, most pointer shapes never came.

**Changing quality** in a session sends the encodings of the new one, asks for the whole picture, and arms
one pixel or the whole picture. The new arming replaces the old, which need not be turned off first. Adaptive
and Full are otherwise untouched.

### When something goes differently

| Case | What the app does |
|---|---|
| No update begins within 2 s of a request | Sends the request again. On a still screen this repeats every 2 s and costs next to nothing |
| An update takes longer than 2 s to arrive | Waits for its end, then sends one request, even if updates were armed again meanwhile |
| A new layout (another display, another resolution) | Asks for the whole new picture and arms the pixel again, since a layout ends the Mac's arming |
| An Adaptive picture cannot be decoded | Goes on with exact pictures, as today, at Low Data's pace. In the background it changes to them without asking for one; the return does that |
| The app goes to the background | Turns automatic updates off and sends no requests, whatever still arrives. On return it asks for the whole picture and arms the pixel |
| The computer turns out to speak plain VNC | Uses Adaptive, and the Quality menu marks Adaptive. The stored choice is kept, and applies if the computer answers as a Mac another time |

### What people see

- **In a computer's settings**, the Quality picker gets **Low Data** after Full. A computer last found to be a plain
  VNC server keeps the two it has: if Low Data was saved for it, the picker shows Adaptive and the choice is kept.
- **In a session**, the Quality menu gets **Low Data** after Full Quality, in the toolbar and in the iPad's
  menu bar. High Performance sessions still have no Quality menu.
- **One line of text**, under the picker while Low Data is chosen and the computer's mode is not Standard:
  "Low Data applies in Standard mode." With a Mac that has it, Automatic uses High Performance, which can
  take 20–60 Mbit/s, and nothing else on the screen says that the choice has no effect there.

### Where it lives

- `RemoteDesktopCore`: the new case of `QualityPreset`.
- `AppleScreenSharing`: when the next request may go, as a value type without I/O, and `ARDEngine`, which
  sends it.
- `MarionetteKit`: the stored choice, and the names of the qualities.
- The app: the picker and the two menus.

## How it is accepted

- Unit tests against the scripted Mac cover the messages, their order and every row of "When something goes
  differently".
- A live test in Standard mode compares a settled picture in Low Data with the exact one, and changes to
  Adaptive and back.
- The measurement is repeated with the finished code, three times for Adaptive and three times for Low Data in
  turn, and checked against goals 2, 3, 4 and 7. Its test app is a throwaway that the plan describes. Both
  qualities are measured with the same app on the same Mac, so it need not be the one used here.
- A slow connection is measured too, three times for each quality in turn, with the rate and delay of goal 8 that
  `marionettectl` can impose. This is required. Use over a real cellular network is welcome beside it, and does
  not replace it.
- A Mac with two displays, both shown, is measured against goals 2, 4 and 7, with complete pictures counted for each
  display. If none is at hand, this is reported as not tested.
- A run counts only if the Mac was unlocked, the test app's window uncovered and the viewer's computer not busy
  from start to end. Runs against a locked screen gave figures that looked plausible.
- That Mac shows a 4K or larger Retina screen in Standard mode. If one other than the Mac measured here misses
  goal 2, the figures go to whoever approved this design before anything is changed.
- `Scripts/test.sh` and the UI tests pass.

## Risks

- **One Mac was measured.** Another macOS version, or a Mac with Apple silicon in Standard mode, may save
  less.
- **Several displays were not tried.** Standard mode shows all of a Mac's displays side by side unless the person
  picks one, and the Mac measured here showed one. With two, one request may not bring a complete picture of both,
  and the strips may cost more. The armed pixel may also lie on no display in some arrangements, and pointer shapes
  might then stop coming.
- **A pause is easier to notice than in Adaptive**, because fewer pictures come around it. An iPad or iPhone was
  not measured.
- **Motion over the whole screen may save nothing.** On a locked Mac whose screen kept changing, two runs of Low
  Data took 8.5 and 20.6 Mbit/s and one of Adaptive 18.6. What the screen showed is not known.
- **Slow connections were barely tried.** The 4 Mbit/s runs are one for each quality, without the longer round
  trip of a cellular network. Their longest waits were 0.8 s in Low Data and 0.7 s in Adaptive while scrolling,
  and a still screen settled after 2.0 and 1.8 s. The limits of goal 8 leave room above that for the round trip,
  which has not been measured. A connection that is always full carries no less data with Low Data.
- **Nobody has used it yet.** The motion may prove too choppy. The time is one constant, so changing it is
  cheap: 250 ms took about 30 % less for scrolling than 125 ms.
- **A computer saved with Low Data cannot be read by an older version of the app**, which matters only to
  someone who goes back to one.

## To confirm

1. Full size, rather than half size as the issue first proposed.
2. 125 ms between requests, rather than 250 ms.
3. High Performance ignores the choice, and the settings say so in one line.
4. Plain VNC treats Low Data as Adaptive, and the settings of a computer known to be a plain VNC server do not
   offer it.
5. The limits of goal 8 for a slow connection: 2 s for a wait, 4 s to settle, and no fewer complete pictures than
   Adaptive.
