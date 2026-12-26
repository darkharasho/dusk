# Release Notes

Version v0.3.76 — December 26, 2026

Pairing the same device twice no longer locks it out, and a Mac that freezes
as you connect recovers sooner.

## Changes

- **Pairing again no longer locks a device out.** Each PIN pairing added
  another copy of the device to the host's list, and a host with two copies
  refuses the device. Dusk now keeps one, and clears up a machine that already
  has extras.
- **A new pairing survives hosting restarting.** Dusk checks the list after a
  restart and puts back a machine that went missing from it.
- **A Mac that freezes as you connect recovers in about 25 seconds.** It used
  to take more than a minute. Dusk also gives a sleeping screen a moment to
  wake before the stream starts.
- **Virtual screen sizes for iPhones and iPads on Windows.** If the virtual
  screen is already on, turn it off and on again to get them. 3000x2000 is no
  longer listed and streams at 2880x1920.
- **Linux on KDE Wayland can give a stream a screen of its own**, at the size
  of the device you are watching on, without changing your monitors. It needs
  the vkms or evdi kernel module, and is part of the same setting under
  Hosting.

Update the machines you stream from: these changes are all on that side.

Version v0.3.75 — December 25, 2026

Leaving a stream ends the session on the other machine.

## Changes

- **Disconnecting ends the session.** Ctrl+Alt+Shift+Q, closing the stream
  window and Disconnect in the overlay used to leave the session running on the
  machine you were streaming from. They now end it, the same as End session.
  Quitting Dusk during a stream ends it too.
- **A dropped connection keeps your session.** If the network cuts out, what you
  were running stays open, and connecting again picks it up.
- **"Leave the stream" is gone from a machine's panel.** It promised to keep the
  session running. "End the session" is still there.

Update the computer you watch the stream on. The machines being
streamed do not need it for this change.

Version v0.3.74 — December 25, 2026

Puts back the streaming client that works on a Mac.

## Changes

- **Streaming from a Mac goes back to the client that works.** v0.3.73 gave
  Macs a newer streaming client, packaged the same way as the one that could
  not start a stream from a Mac in v0.3.62 to v0.3.64. macOS drops that
  client's traffic without asking. Macs now have the client from v0.3.72
  again. If you use a Mac to stream from your other machines, skip v0.3.73.

  On a Mac, this also takes back two things v0.3.73 added: the fix for
  "Release the mouse" in the overlay, and the pointer that always shows when
  streaming from another Mac.

Windows and Linux keep everything from v0.3.73, and streaming to a Mac is not
affected.

Version v0.3.73 — December 25, 2026

Streaming from a Mac shows a pointer, and Ctrl+C and Ctrl+V work there.

## Changes

- **There is always a pointer when you stream from a Mac.** A Mac sometimes
  leaves its own pointer out of the picture, and Dusk hid yours while the
  stream had the mouse, so there was none at all. Dusk now keeps your pointer
  visible on a Mac's desktop. When the Mac does send its own, you will see it
  just behind yours. Ctrl+Alt+Shift+C hides yours again, and a game that
  takes the mouse still hides it.

- **Ctrl+C and Ctrl+V copy and paste on a Mac.** Streaming to Windows or
  Linux, they are now sent as the Cmd+C and Cmd+V a Mac expects. Use the
  right Ctrl key to send a plain Ctrl+C, which stops a command in the Mac's
  Terminal.

- **Clicking "Release the mouse" in the overlay releases it.** Letting go of
  that click landed on the stream, which took the pointer straight back, so
  the row looked as if it did nothing. "Open Dusk" had the same trouble.

These need the new version on the machine you are sitting at. The Mac can
stay as it is.

Version v0.3.72 — December 25, 2026

A Mac whose hosting got stuck comes back by itself.

## Changes

- **Restarting hosting on a Mac could leave it off.** When a Mac's hosting
  stops answering, Dusk on that Mac notices after about a minute and a half
  and restarts it. macOS takes a few seconds to finish stopping the old one,
  and Dusk could start it again inside those seconds, which did nothing: the
  old one then went away and the Mac was left not hosting at all. Dusk now
  waits until it has really stopped before starting it. Turning hosting off
  and straight back on, and setting it up again after moving Dusk, had the
  same gap and are fixed too.

  The Mac has to run this version for this to help. The connection that ran
  into the stuck hosting still fails; connect again once the Mac is back.

Version v0.3.71 — December 24, 2026

The pointer works the way Parsec's does, out of the box.

## Changes

- **A pointer on the desktop, held by a game, by default.** "Let the
  pointer leave the stream" and "Follow what the other machine has in focus"
  are now on unless you turn them off. A stream of the desktop starts with a
  pointer that can walk off the edge onto your other monitor, and when a
  fullscreen game on the other machine takes the mouse, the stream holds it
  for the game and gives it back when the game is done.

  Both used to start off, and Dusk had written "off" into every settings
  file whether or not anyone chose it, so this release turns them on once on
  machines that already have Dusk. Turn either off again and it stays off.

- **"Use default" says what the default is.** A machine's pointer choice
  read "Use default (only for the desktop)", which sounded like the desktop
  gets a free pointer by default. It meant the global setting, so with that
  off, a desktop stream held the pointer while the label said otherwise. It
  now says "free on the desktop" or "held, the global setting is off".

Version v0.3.70 — December 24, 2026

A signed Windows installer, and a session ended from the stream looks ended.

## Changes

- **Dusk for Windows is signed.** The installers and Dusk itself now carry a
  code signature, so Windows knows who published them and SmartScreen stops
  treating them as unknown downloads.

- **Ending a session from the stream's overlay looked like it left it
  running.** The host had quit, but Dusk asked it at the one moment it was
  still quitting — a Windows host is also putting its displays back — and
  then not again for five seconds, so the card said "End it on the host" and
  invited a second press. Dusk now asks again shortly after a stream ends,
  and the card catches up within a few seconds.

- **"Follow what the other machine has in focus" says which machine it
  belongs on.** It is set on the machine being streamed from.

- **A machine that is also a client no longer reads its own stream window
  as a game.** Watching a stream on a KDE machine reported the stream window
  as taking that machine's pointer.

Version v0.3.69 — December 24, 2026

Streams from a Windows machine follow what its games do with the mouse.

## Changes

- **"Follow the host's pointer" works with Windows machines.** Until now
  only a machine running KDE could say when a game took the mouse. A Windows
  machine can now too, and it has a better answer to give: Windows reports
  when the focused window confines or hides the cursor, which is exactly what
  a game that turns its camera with the mouse does. When that happens, the
  stream switches to sending movement and says so on screen; when the game
  lets go, the pointer comes back.

  Without that signal, a fullscreen window is judged by its program name the
  same way it is on KDE, and the list of things that are not games now
  includes Windows browsers, terminals, chat apps and the desktop itself. A
  hidden cursor only counts on a machine with a mouse plugged in, because a
  machine streamed to with no mouse of its own hides its cursor all the
  time.

  Turn it on under Settings → Streaming on the machine you stream from.

- **Dusk on Windows keeps a log.** What Dusk reports about itself now goes
  to `dusk.log` beside the stream logs, as it already did on macOS, instead
  of nowhere.

Version v0.3.68 — December 24, 2026

Streaming a screen sized to the other device works on Windows.

## Changes

- **Turning on "Stream a screen sized to the other device" made the virtual
  screen disappear on Windows.** Dusk adds the screen sizes people actually
  have to the virtual display's list, and the driver offers every size at
  every refresh rate in its list. With the ten rates the driver ships with,
  that came to around 280 modes, and past about 75 the driver cannot put its
  screen up at all, so there was nothing to stream and the setting failed.
  Dusk now offers 60 and 120 Hz at each size, which keeps the list well
  inside what the driver can handle.

  A device that streams at another rate, such as 144 Hz, gets the host's own
  screen instead, as it did before the setting existed.

  Only Windows was affected.

Version v0.3.67 — December 24, 2026

The Windows firewall and virtual display steps now finish.

## Changes

- **"Open the firewall for hosting" never showed as done on Windows.** The
  rules went in, but Dusk never looked for them, so the step stayed on the
  list however many times it was pressed, and each press added another copy
  of every rule. Dusk now reads the firewall's rules and marks the step done
  when they are there, and pressing it again replaces the rules instead of
  adding more.

- **"Add a virtual display" did nothing on Windows.** Windows only installs a
  driver from a publisher it has not been told to trust after asking, and
  the part of Dusk that installs it has no window to ask in, so the install
  was refused. Dusk now trusts the driver's signer for the length of the
  install, after checking the signature is valid and made by the one
  certificate Dusk expects, and takes that trust back straight afterwards.

  Only Windows was affected.

Version v0.3.66 — December 23, 2026

Install hosting works on Windows when Dusk carries the installer.

## Changes

- **Installing hosting on Windows failed with "This installation package
  could not be opened."** The installer Dusk carries was fine; the way Dusk
  named it was not. Windows gives Dusk some of its own folders in a long form
  that starts with `\\?\`, and the Windows installer refuses a package named
  that way. Dusk now passes the ordinary form to every program it starts, so
  Install hosting goes through.

  The same fix covers two quieter cases: the firewall rules Dusk adds for
  hosting, which could name a program that never matched and so let nothing
  through, and the virtual display driver's setup.

  Only Windows was affected.

Version v0.3.65 — December 3, 2026

Streaming from a Mac works again.

## Changes

- **A Mac could not start a stream at all.** Since v0.3.62, starting a stream
  from a Mac got as far as the host agreeing to it and then stopped, with
  "Error 35" and a complaint about UDP port 47999. The host had started the
  session and was waiting for the client to say hello; the client was sending,
  and nothing was arriving. Everything else about the machine looked healthy,
  which is what made this so hard to place: the device stayed online, its card
  stayed lit, and the network was fine.

  The cause was the Moonlight client this ships, which changed how it was
  signed in v0.3.62. Signed that way macOS treats it as its own app for
  local-network permission, and since Dusk starts it with no window, the
  prompt that would have granted it never appears — so its traffic was
  dropped without anything being said. This goes back to the client Dusk
  shipped in v0.3.61, which does not have that problem.

  The cost is that **Release the mouse** in the stream's overlay goes back to
  the v0.3.61 behaviour until the client is fixed properly. A stream that
  starts is worth more than a menu item that behaves.

  Only Macs were affected. Windows and Linux were never involved.

- **The advice about Wi-Fi in v0.3.64 was wrong.** That version said a Mac on
  one network through both Ethernet and Wi-Fi could keep iPhone Mirroring by
  taking away Wi-Fi's address and leaving the radio on. It cannot: iPhone
  Mirroring stops too. Dusk no longer suggests it.

Version v0.3.64 — December 3, 2026

Wi-Fi can stay on for iPhone Mirroring without costing you a stream.

## Changes

- **Better advice when a Mac has two ways onto one network.** Ethernet
  plugged in with Wi-Fi left on, both holding an address on the same network,
  makes machines appear to come and go: a stream that was fine a moment ago
  stops, every other machine goes with it, and `ping` still answers while
  nothing else will. Dusk already spotted this and said so, but it said to
  turn one of the two off — which, on a Mac, reads as a choice between
  streaming and iPhone Mirroring.

  It is not one. iPhone Mirroring, Handoff and AirDrop run over a
  peer-to-peer link that follows the Wi-Fi radio rather than the address it
  was given, so setting the Wi-Fi service's IPv4 and IPv6 to Off leaves one
  way onto the network with all of them still working. Dusk now says that
  instead of asking you to pick.

  This changes what Dusk tells you, not what it does. Only the machine you
  are sitting at needs this version.

Version v0.3.63 — December 2, 2026

On Windows, Dusk no longer flashes a window every few seconds.

## Changes

- **No more flashing window on Windows.** While Dusk ran in the background,
  a console window could flash up every five seconds or so as Dusk checked
  whether hosting was running. Dusk now asks Windows directly instead of
  starting a program to find out, so nothing appears.

  Only Windows machines need this version.

Version v0.3.62 — December 1, 2026

Release the mouse, in the stream's own menu, now releases the mouse.

## Changes

- **Release the mouse works when you click it.** Playing something that holds
  the pointer, opening the menu with Ctrl + Alt + Shift + O and clicking
  **Release the mouse** looked like it did nothing at all: the pointer was
  handed back and then taken again before anything could be seen, because
  letting go of the mouse button over the row counted as a fresh click into
  the stream. Choosing the row with the arrow keys and Enter always worked,
  which is what made this look like it only happened sometimes. **Open Dusk**
  was caught by the same thing and is fixed with it.

  Only the machine you are sitting at needs this version. The one you are
  streaming is not involved.

Version v0.3.61 — November 19, 2026

Super can reach the machine you are streaming, so a full-screen game is no
longer a dead end.

## Changes

- **Super goes to the other machine.** Playing something full screen, there
  was no way to bring up the other machine's Start menu, and so no way to
  get at anything else running over there. The stream's own menu now has a
  **Super** row that presses it on that machine, and the menu is still
  opened with Ctrl + Alt + Shift + O.

  For pressing the key itself rather than reaching for the menu, Settings ›
  Streaming has **Send the Windows key to the other machine** — Command, on
  a Mac. It is off to begin with, and worth leaving off unless you want it:
  while it is on, Super and the shortcuts built on it, switching windows and
  closing them, belong to the stream rather than to the machine you are
  sitting at, for as long as the stream holds the pointer. The same menu's
  Release the mouse hands them back, and the setting applies the next time
  you connect rather than to a stream already running.

Version v0.3.60 — November 12, 2026

Scrolling a Linux machine from another one no longer drops notches.

## Changes

- **Every scroll notch lands.** Using a Linux machine from another one with the
  free cursor, the first notch after moving the mouse often did nothing in Chrome,
  Steam, Discord and other apps built the same way, so scrolling felt patchy
  whenever you moved and scrolled together. Dusk now sends that notch in a
  form those apps catch, and other apps still scroll by the full notch. Only
  Linux machines get this; Windows and Mac machines scroll as before.

  Both machines need this version: the Linux machine has to tell the other
  one that it runs Linux.

Version v0.3.59 — November 11, 2026

When a machine will not connect, both halves of Dusk now say what they saw.

## Changes

- **A machine that goes quiet says why.** When Dusk cannot reach a machine it
  had been talking to, the reason — refused, timed out, nothing there — is
  now written down with the address it was tried on. It used to be discarded
  at the moment it was learned, which left a machine that answers everything
  else looking unreachable for no stated reason.

- **Two ways onto one network are named.** A machine with, say, Ethernet
  plugged in and Wi-Fi left on, both on the same network, can make other
  machines appear to come and go. Dusk now says so when it starts, and again
  if a machine stops answering, naming the two. It cannot fix it — turning
  one of the two off is the fix — but it is no longer the invisible
  explanation for a machine that will not connect.

Version v0.3.58 — November 11, 2026

A stream that cannot start says so, instead of spinning.

## Changes

- **A machine that has gone quiet is said so straight away.** Starting a
  stream to a machine the grid shows as ready, which has since stopped
  answering, used to open a window that sat on "Establishing connection" for
  ninety seconds and then failed where you could not see it. Dusk now asks
  the machine twice, two seconds apart, and tells you it is not answering
  rather than launching into it. A machine that is asleep is untouched by
  this — waking it and waiting is exactly what that ninety seconds is for.

- **A stream that never starts no longer leaves its card mid-stream.** When
  the streaming window fails to reach the other machine it waits for someone
  to dismiss its own message, which could be behind every other window on
  screen — so Dusk, which waits for that window to close, waited with it.
  Dusk now gives a stream a hundred seconds to get going, then says it failed
  on the machine's card and closes the window that will not.

- **Dusk keeps a log on macOS.** Everything Dusk says about what it is doing
  went to the system journal on Linux and nowhere at all on a Mac, which is
  why a failure this morning could be explained from the other machine and
  not from this one. It is now written to
  `~/Library/Logs/dev.dusk.app/dusk.log`, kept to two files of a few
  megabytes, and skipped entirely when Dusk is run from a terminal.

Version v0.3.57 — November 11, 2026

What the stream tells you looks like it came from Dusk rather than from
something going wrong.

## Changes

- **In-stream messages are drawn as a card.** They used to be borrowed from
  the streaming client's own connection warning — large red text jammed into
  the bottom-left corner with nothing around it, which read as an error
  whatever it said. A message now arrives as a small dark panel with Dusk's
  amber down its edge, set in from the corner, with the keyboard shortcut
  picked out under it. The mouse being handed back takes a quieter form, with
  no amber and no shortcut, because nothing was taken and there is nothing to
  undo.

Version v0.3.56 — November 11, 2026

Following what the other machine has in focus now actually moves the mouse,
which until today it did not.

## Changes

- **The mouse follows the other machine's focused window.** The switch
  shipped two versions ago, and on the machine being streamed from every part
  of it worked: it watched what had focus, decided a game had taken the
  mouse, and said so. The machine being sat at was never taught to listen, so
  the message arrived and was discarded, and swapping into a game changed
  nothing on either side. It is heard now, the mouse changes with it, and the
  stream says on screen which mode it is in and which keys put it back.

- **Turning the switch on during a stream takes effect at once.** It used to
  wait for the next window change, so the obvious way to try it — switch it
  on, then alt-tab into the game already running — was the one case where
  nothing was ever reported and the setting read as broken.

- **Turning off clipboard sharing no longer turns off the mouse following.**
  The two travel over the same connection, and that connection used to exist
  only while text sharing was on. Text sharing now governs text and nothing
  else: with it off, no copy crosses in either direction, and the mouse keeps
  following.

Version v0.3.55 — November 11, 2026

Anything that takes the mouse when it should not can be written down and
never do it again, and a machine's version and its update are something to
look at rather than read.

## Changes

- **"Never treat these as a game."** Following what the other machine has in
  focus works out which windows want the mouse from the window being
  fullscreen, which is a good guess and not a certainty — something
  fullscreen that is not a game can take the pointer too. There is now a list
  for exactly that. When it happens, the machine being streamed from writes
  the window's name in its own log; paste that name into the list and it is
  never treated as a game again. It takes effect on the next window change
  rather than the next stream, and the list is only shown while following is
  switched on.

- **A machine's version, and what is happening to it, are drawn rather than
  described.** The version a machine runs sits beside Ready as a label you
  can read at a glance, instead of a sentence below it. An update available,
  one being installed, one that finished, and a machine that never came back
  each now look different from each other rather than being four identical
  grey lines — the one that matters most, a machine that went away to update
  and did not return, no longer looks exactly like the one that worked.

Version v0.3.54 — November 10, 2026

A stream can follow what the other machine has in focus, so a game gets the
mouse and the desktop gets the pointer back, without anyone switching modes
by hand. Off until asked for.

## Changes

- **New: "Follow what the other machine has in focus."** Streaming a desktop
  and then opening a fullscreen game has always meant choosing the wrong
  thing twice over: let the pointer leave the stream and the game's camera
  will not turn, or hold the pointer and the floating overlay handle cannot
  be clicked. With this on, the machine being streamed from says when the
  window in focus has taken the mouse, and the stream follows — movement for
  the game, a pointer for the desktop, changing as you move between them.

  It is off by default, and the reason is worth stating. Which windows want
  the mouse is worked out from a window being fullscreen, because the thing
  that would settle it properly — whether that machine's own cursor is
  hidden — is not something anything but its desktop can see. So it is a good
  guess rather than a certainty: something fullscreen that is not a game can
  take the pointer too. When it does, the stream says so on screen and names
  the key that puts it back for the rest of the session. Only machines
  running KDE can be asked what they have in focus; elsewhere the setting can
  be on and will simply never do anything.

- **Per-machine pointer setting.** "Let the pointer leave the stream" now
  has a per-machine override beside the resolution and codec ones, and the
  global switch is read as being about streaming a desktop: launching
  anything else holds the pointer either way, because a game that turns the
  camera with the mouse cannot use a free one. Both the global setting and
  the per-machine one say so.

- **Text copied on a machine no longer decides whether anything else works.**
  The connection between two Dusks carried only the clipboard, so it was
  switched on and off by the clipboard setting. It carries the pointer now
  too, and is kept up for whatever it still has to carry — which also means a
  desktop whose clipboard cannot be read at all can still follow its pointer,
  where before it was turned away outright.

Version v0.3.53 — November 10, 2026

Opening the in-stream overlay can no longer leave a key held down on the
machine you are streaming to, and there is a way out of one that already is.

## Changes

- **Opening the overlay no longer leaves a key held down on the other
  machine.** While the overlay's menu is up it keeps the keyboard to itself,
  so that moving through it cannot also type into whatever is running on the
  machine you are streaming to. A key you happened to be holding as the menu
  opened was caught by that: the other machine had been told the key went
  down, was never told it came up, and went on treating it as held for the
  rest of the session. A held Shift is the one that gets noticed — Enter
  stops submitting and starts adding a newline instead, in every program over
  there at once, which looks like anything but a streaming problem. Ending
  the stream and starting it again did not clear it, because by then the key
  was being held by that machine rather than by the stream. Keys held as the
  menu opens are now let go, whichever way it was opened: the keyboard
  shortcut, a click on the floating handle, or Dusk opening it for you. Only
  the shortcut did this before, which is why the other two were the ones that
  stuck.

- **A "Release stuck keys" row in the overlay recovers a key that is already
  stuck.** There was no way out from inside a stream short of knowing that
  tapping the stuck key by itself frees it — which requires guessing that the
  keyboard is involved, and the symptom points everywhere else. The new row
  lets go of every modifier on the other machine without needing to know
  which one is stuck, and does so whether or not this machine still believes
  anything is held, which is the state that makes one stick in the first
  place.

Version v0.3.52 — November 4, 2026

A machine that was asleep gets long enough to wake up, and a stream that
fails says something you can act on.

## Changes

- **A sleeping machine is given time to finish waking.** Connecting to a
  machine that is asleep sends it a wake-up packet and then waits for it to
  answer — but the wait was thirty seconds, which is shorter than waking
  takes. So the machine was woken and then given up on while it was still
  starting, and the failure said "Failed to connect", which reads as though
  it could not be reached at all. The wait is now ninety seconds. A machine
  that is already awake answers on the first ask and never waits, so this is
  only ever spent on the machines that need it.

- **"Failed to connect" says what to do about it.** It now names waking as
  the likely cause when it is one, so trying again shortly reads as worth
  doing, and lists the other possibilities — switched off, not on this
  network, or not set to wake on network activity — rather than leaving all
  of them as one sentence about connecting.

- **A stream that drops without explanation says so plainly.** When the
  other machine stops answering mid-stream and says nothing about why, Dusk
  used to pass along the streaming library's bare "Error code: -1". That
  code means precisely one thing — the other machine went away without a
  word — and in particular it does not mean this machine or the network did
  anything wrong. Dusk now says that, and points at where to look. Every
  other reason a stream ends is unaffected, and still said in the words it
  came with.

Version v0.3.51 — November 3, 2026

Leaving a stream no longer risks closing what is running on the other
machine.

## Changes

- **Leaving a stream never closes the app on the host.** Dusk offers these
  as two separate presses — leave the stream and the session stays up for
  any of your machines to pick up, or end the session and it closes. The
  streaming client has a remembered setting of its own that closes the app
  whenever a session ends, and left to itself it could quietly turn the
  first press into the second, with nothing on screen admitting the two had
  become the same button. Dusk now says what it wants on every launch.
  Ending a session on purpose is unaffected.

Version v0.3.50 — November 3, 2026

A stream no longer takes a Bluetooth headset away from the machine you are
sitting at, and the in-stream overlay says how to open it.

## Changes

- **Streams stop stealing a shared Bluetooth headset.** Earbuds paired to
  both machines would go silent on this one whenever the other was being
  streamed. The cause was a setting in the streaming client's own memory,
  asking the host to play the sound on its speakers too. That is not just a
  question of where sound comes out: it makes the host read its real output
  device for the length of the stream, and when that device is a headset
  shared between the two machines, the headset switches to the host and this
  machine goes quiet with nothing anywhere saying why. Dusk now states what
  it wants on every launch instead of inheriting whatever was last set.

- **"Play the sound on the host too", in Settings › Streaming.** The same
  thing, offered deliberately and off by default, for when somebody is
  actually sitting at the machine being streamed.

- **The in-stream overlay says how to open it.** The floating handle cannot
  be clicked while a stream is holding the pointer — there is no cursor on
  screen to aim with — so the hotkey is the way in. Both the device drawer
  and Settings › Streaming now name it, and the drawer says which of the two
  the stream in front of you is actually in.

- **"Let the pointer leave the stream" says when it applies.** It takes
  effect on the next connection, not the stream already running, which
  previously made it look like a switch that did nothing.

Version v0.3.49 — November 2, 2026

The pointer can leave a fullscreen stream, so a second monitor is reachable
without stepping out of the stream first.

## Changes

- **"Let the pointer leave the stream", in Settings › Streaming.** A stream
  takes the mouse away from this machine entirely: the cursor stops existing
  here and every movement goes to the host. That is what a game turning its
  camera needs, and on a desk with two screens it is a trap — a fullscreen
  stream cannot be stepped out of without a keyboard, and on macOS, where
  every fullscreen is a Space, that means Cmd+Tab out of the stream. Turned
  on, the pointer is sent as a position rather than as movement, so it stays
  a pointer here: it walks off the edge of the stream onto the next monitor
  and the local cursor comes back when it does. Off by default, because the
  cost belongs to games — a camera driven by mouse movement has nowhere left
  to move once the pointer reaches the window edge.

- **The client is told which pointer mode to use on every stream.** It is the
  one stream setting Dusk states both ways rather than leaving alone. The
  client remembers this one between runs, so a value set there previously
  would have left Dusk's toggle reading Off while the stream behaved as On —
  which is the shape of a fullscreen game with no mouse at all.

Version v0.3.48 — October 29, 2026

Dusk says which hosting service is actually running, and stops reporting
input as set up on a machine where it is not.

## Changes

- **Dusk says when it did not install the hosting service it is driving.**
  Dusk deliberately leaves an existing service alone, because overwriting
  one would discard whatever is in it. But it said nothing about having done
  so, and a Dusk quietly driving someone else's Sunshine presents that
  service's age and quirks as Dusk's own behaviour. This machine's panel now
  shows "Not installed by Dusk" when that is the case, and names the version
  alongside the one Dusk ships when the installed one is older.

- **Hosting's version is read on Linux.** It had never been reported there
  at all, so "this host is older than the one Dusk ships" could not be
  noticed even in principle. Dusk now asks the service's own program rather
  than whatever is first on the path — on the machine this was found on,
  those were two different Sunshines five months apart.

- **The input step checks the hosting service, not the machine.** It used to
  ask whether *some* system rule granted `/dev/uinput` — a true statement
  about the machine that can be an irrelevant one about the service, which
  may be sandboxed and never able to open that device. Marking it Done
  argued against looking further. There are three answers now, and the new
  one says what is wrong, what would fix it, and offers no button that
  cannot work.

- **Where two hosting services are installed, Dusk drives the newer.** It
  took whichever came first in a fixed list.

- **Reading hosting's version no longer destroys its log.** Asking Sunshine
  what version it is makes it open its log file, which truncated the log the
  running service already had open — so the first thing anyone would read
  while diagnosing a host was being wiped by Dusk looking at it. The version
  check now writes somewhere disposable.

Version v0.3.47 — October 29, 2026

A stream you are in keeps its controls, whatever the other machine has got
round to saying.

## Changes

- **A stream's stats and its End control no longer wait on the host.** The
  drawer showed what you were streaming — the live stats, the clipboard note
  and the button that ends the session — only once the other machine's own
  state said it was hosting. That state is the grid's last poll, up to five
  seconds old, so at the start of a stream the controls for it could be
  missing for the moment the host had not caught up: the one moment they are
  most wanted. What you are streaming is not something the host has to
  confirm, so a session Dusk is in now shows its own controls immediately.

Version v0.3.46 — October 29, 2026

A stream that failed no longer leaves the next one to fail the same way, and
a failure now says what it was asked for.

## Changes

- **A retry is no longer answered by the first failure's leftovers.** When a
  stream failed, the other machine could be left hosting a session nobody was
  in, and the next stream had to tell it to let go before it could start.
  Whether it needed to was read from the grid's last poll — which, on a retry
  seconds after a failure, could still say the machine was free while it was
  already holding the dead stream's session. The clear was skipped and the
  retry failed for the very reason the clear exists to remove. The machine is
  now asked directly, at the moment it matters. A stream dropped by the
  network is still left resumable, exactly as before.
- **A failed stream records what it asked for.** The log for a session kept
  the machine and the app but not the size, frame rate, bitrate or codec it
  asked for — those live in settings, where the next change overwrites them,
  so a failure read back a day later could not be told from the settings that
  caused it. Each stream now writes the client's arguments to its own log.

Version v0.3.45 — October 28, 2026

Streaming settings can now be set per machine, so a fast host and a modest
one no longer have to share one set.

## Changes

- **Per-machine streaming settings.** A machine's drawer gains a "Streaming
  for this machine" section: Resolution, Bitrate, Frame rate and Video codec,
  each starting at "Use default" — which shows the global value and inherits
  it — or set to override it for that machine alone. So a host with a strong
  GPU can be pinned to 120 fps and HEVC while a weaker one keeps the defaults.
  A machine you set nothing on streams exactly as before.

Version v0.3.44 — October 28, 2026

A stream that failed to connect no longer locks out the next one.

## Changes

- **A stuck client no longer blocks the next stream.** The streaming client
  runs one at a time: when a stream could not reach the other machine, its
  client stayed open on the error, and every stream started after that was
  turned away by it — with nothing on screen to say why. Dusk now clears a
  client still open from a previous stream before it starts the next one, so
  a stream always has the field to itself. Paired with the stale-session
  clearing from v0.3.43, a stream that went wrong on either side no longer
  has to be untangled by hand.

Version v0.3.43 — October 28, 2026

A machine left hosting a session nobody is in no longer turns away the next
stream, and how smooth a stream looks is now yours to set.

## Changes

- **A stale session no longer blocks the next stream.** When a streaming
  client went away without bowing out — a crash, a force quit, a dropped
  network — the host kept the old session running, and the next attempt to
  stream from it failed to connect rather than taking over. Dusk now clears
  a session the host is holding that nothing here is in, just before it
  starts, so the stream connects instead of being turned away. A stream you
  really are in is left alone.
- **Frame rate is a setting.** Streaming settings gains a Frame rate, beside
  Bitrate: leave it Automatic, or ask for up to 240 a second on a fast
  screen. A host that cannot encode that quickly simply sends fewer, so a
  rate higher than it can reach does no harm.

Version v0.3.42 — October 27, 2026

A stream that cannot reach the other machine now says so, instead of quietly
going back to Ready.

## Changes

- **A failed stream gives its reason.** Starting a stream to a machine that
  was asleep, or had gone off the network, put the card back to Ready as
  though nothing had been asked — the reason existed, but nowhere you could
  see it. The failure is now shown, in the client's own words: "Failed to
  connect to 192.168.50.146".
- **A session's log is worth keeping.** When a stream fails, Dusk's log for
  that session now holds the reason and the streaming client's own account of
  it, rather than a pointer to a file that a reboot deletes.

Version v0.3.41 — October 23, 2026

On a Mac you stream from, the mouse now works on whichever screen you switch to.

## Changes

- **The mouse follows a display switch on macOS.** After switching the
  stream to a Mac's second screen, the pointer stayed stuck on the main
  one, so the other screen could not be used. The host bundled into Dusk
  for Mac is updated and now moves the pointer on the screen being shown.
- Linux and Windows hosts are unchanged.

Version v0.3.40 — October 23, 2026

The in-stream display picker now shows only the screens the other machine actually has.

## Changes

- **Switching displays lists the host's real screens.** The overlay used to
  offer a fixed run of screens whether or not they existed. It now lists one
  entry per screen on the machine you are streaming from, and switching
  between them moves the stream to that screen.
- **No display switch on a one-screen host.** When the other machine has a
  single screen, "Switch display" no longer appears.
- **End the session from the overlay.** A new row ends the session on the
  other machine, not just this stream.
- **A dropped session says it can be resumed.** The device drawer now says
  so when a stream ended but the session is still running on the host.
- The other machine needs v0.3.40 too to report its screens; with an older
  one, the picker behaves as before.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.39 — October 23, 2026

Updating on Linux no longer leaves the old copy's files mounted.

## Changes

- **A restart into an update cleans up after itself on Linux.** Each update
  of the AppImage used to leave the previous copy's files mounted under
  `/var/tmp`, with a helper process to serve them, until the next sign-out.
  A machine updated several times in a day had several of each. The
  restart now lets go of them properly. The copy you update *from* still
  runs the old code, so this one update leaves one behind; after that,
  none.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.38 — October 23, 2026

A machine whose hosting has stopped answering securely now fixes itself, and the other machine says what is wrong.

## Changes

- **Hosting restarts itself when it gets stuck.** A stream that failed to
  start could leave hosting in a state where the machine looked up but no
  other machine could pair with it, stream from it, or end its session.
  Dusk on the host now notices within about ninety seconds and restarts
  hosting on its own, at most once every ten minutes.
- **The other machine says so instead of checking forever.** A card for
  such a machine used to sit on "Checking whether this machine is paired".
  It now explains that the machine is up but its hosting is not answering
  securely, and what to do about it.

The host has to run this version to restart itself; if it runs v0.3.37 or
earlier, turn hosting off and on again there, or update it from here.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.37 — October 22, 2026

Reach a Mac whose screen is asleep or locked.

## Changes

- **Connecting wakes a Mac's screen.** When you start a stream to a Mac,
  its screen now turns on first, so a Mac whose display had gone to sleep
  no longer refuses the stream. A locked Mac shows its lock screen in the
  stream, and you can type your password there.

A Mac that has gone fully to sleep still can't be reached. To help it wake
when you connect, turn on **Wake for network access** in its System
Settings › Energy (or Battery › Options on a laptop). The Mac has to run
this version for its screen to wake; if it runs v0.3.36 you can update it
from here.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.36 — October 22, 2026

Update your other machines from the one you're sitting at.

## Changes

- **Update a machine from here.** Each of your machines now shows which
  version of Dusk it runs. When one is behind, its panel offers **Update Dusk
  on this machine**: it fetches the release itself, installs it only if the
  signature checks out, and comes back the way it was, hidden in the tray if
  it was hidden. It says no if someone would lose a stream, apart from your
  own stream from it, which the panel warns will end.
- **Machines keep themselves up to date.** With **Update automatically when
  idle** on in Settings, which it is by default, Dusk checks once an hour
  and installs a new release only while nobody is streaming to or from that
  machine.
- **Restarting into an update brings the window back.** Pressing Restart
  after an update now reopens Dusk instead of leaving it closed.

This version has to be installed by hand once on each machine; from then on
it can be updated from your others. Linux `.deb` installs and Windows `.msi`
installs need someone at the machine to approve an update, so they can't be
updated remotely; the panel says so. A Windows machine shows an installer
progress window briefly while it updates.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.35 — October 22, 2026

Copy and paste now work across a stream.

## Changes

- **Your clipboard follows you through a stream.** Text you copy on either
  machine can be pasted on the other while a stream is running, on Windows,
  macOS and Linux in any mix. It is on by default and can be turned off with
  **Share clipboard while streaming** in Settings. It only shares with the
  machine streaming from this one, over an encrypted connection, and stops
  when the stream ends.
- **It picks back up on its own.** Turning sharing back on mid-stream, or a
  host that was briefly unavailable, reconnects without restarting the
  stream.
- **Very large copies stay put.** A copy over 1 MB is not sent, and the
  stream says so.
- **A GNOME Wayland host says why it can't share.** GNOME doesn't let a
  background app follow the clipboard, so sharing is off there and the
  device panel says so instead of looking broken.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.34 — October 22, 2026

Fewer sync, sign-in and pairing errors, and a title bar that behaves the same on every platform.

## Changes

- **Your machines show up without a restart.** A machine signed in after
  Dusk opened was not counted as yours until Dusk was started again. The
  list is now re-read every few minutes and whenever you press Refresh.
- **A sign-in GitHub no longer accepts says so.** The Account screen showed
  signed in while every check quietly failed. It now shows a notice with a
  **Sign in again** button.
- **Pairing says what actually went wrong.** A host that could not check
  your account, because its own sign-in lapsed or GitHub was unreachable,
  used to tell you to sign in on the other machine. It now says it could
  not check, and what to do there.
- **A locked keystore no longer resets hosting.** Turning hosting on while
  the system keystore would not answer rotated the host's password and
  restarted it. Dusk now refuses and says the keystore could not be opened.
- **The device grid stops flickering.** A machine could appear twice for a
  moment on every refresh, and one missed check sent it Offline. Cards keep
  their identity, keep a settled pairing state, and go Offline only after
  two misses in a row.
- **A stream that stalled on a bad log line no longer freezes.** Unusual
  text in the stream's output could block it with no error shown.
- **Hosting tells you when it is waiting on a restart.** If a restart keeps
  not happening, the Hosting panel says so and why, instead of every
  pairing machine being told to try again in a minute.
- **Quitting Dusk ends any running stream** instead of leaving it with no
  way to disconnect.
- **The typed PIN retries** like the automatic path, rather than failing
  once with "no device is waiting yet".
- **Errors read as sentences.** Some failures showed as "[object Object]".
- **A corrupt settings file is kept aside** rather than overwritten.
- **The title bar is the same on every platform.** A double-click on
  Windows and Linux maximized the window and put it straight back; the
  update badge sat in a different place on macOS; the bar did not dim when
  the window was not the active one. All three are fixed, and on macOS the
  bar no longer leaves space for the traffic lights in full screen.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.33 — October 22, 2026

Each stream now leaves a log behind, even if the computer freezes.

## Changes

- **Every stream keeps a log you can read after a reboot.** On Linux, what
  happened during a stream used to be kept only in memory, so a freeze took
  it with it. Each stream is now written to
  `~/.local/state/dev.dusk.app/streams/` as it runs and saved to disk every
  second. The last ten streams are kept.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.32 — October 21, 2026

A Linux host matches your screen when you pick up a stream where you left it.

## Changes

- **Picking up a stream on a Linux host now sizes its screen to yours.** If
  your last stream dropped instead of being quit, the next one carried on
  where it left off, but at the host's own screen size. The host now resizes
  its screen to yours as the stream resumes, and puts it back when you quit.
- **A Linux host puts its screen back by itself once a dropped stream is
  gone.** Before, it stayed at the other device's size until Dusk next
  started. Now it goes back after about two minutes with nobody connected.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.31 — October 21, 2026

Pairing without a PIN finishes after a stream that dropped.

## Changes

- **Pairing with a machine whose last stream dropped, instead of being
  quit, now finishes.** That machine went on counting itself as mid-stream
  for as long as the app the stream had started kept running, so it waited
  forever to finish pairing. Dusk now checks whether anyone is still
  connected, and finishes once nobody is. A stream that is really going on
  is still left alone.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.30 — October 21, 2026

Pairing without a PIN now finishes on Linux.

## Changes

- **A Linux machine pairing with one of your own machines no longer stops at
  "This machine couldn't save the pairing."** The other machine had already
  trusted it, but this one failed to record the pairing on its side. It now
  saves it, and pressing Pair again finishes without a PIN.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.29 — October 21, 2026

Your own machines pair without a PIN.

## Changes

- **Machines signed in to the same GitHub account now pair on their own.**
  Press Pair and the two exchange certificates, each vouched for by your
  account, with no code to read off one screen and type into the other. A
  machine that is in the middle of a stream finishes it first and pairs
  after. If anything gets in the way — an older Dusk on the other end, a
  machine that can't be reached, a host that says no — Dusk asks for the
  PIN exactly as before.
  - A brand-new install that has never paired anything still needs the PIN
    once.
- **A machine you take off your account stops being trusted.** Dusk
  removes it only once it is certain; a locked keychain or a sign-in it
  can't use leaves every pairing where it was.
- **A host whose certificate changes is paired again by itself**, and a
  card reads paired only when both machines trust each other.
- **Dusk is now free software under the GPL, version 3 or later.**

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.28 — October 21, 2026

Dusk installed from a `.deb` can now update itself.

## Changes

- **A Dusk installed from the `.deb` updates like every other one.** It
  finds the new version on its own, fetches it in the background, and
  offers **Restart to update** — asking once for permission to install,
  because the package manager needs it. Until now this was the one way of
  installing Dusk that meant downloading a file and typing a command, on
  the machines least likely to have anyone sitting at them.
  - Installing this release is the last manual one. A copy has to be
    carrying this change before it can use it, so update to v0.3.28 by
    hand and the ones after it look after themselves.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.27 — October 21, 2026

Streams from a Linux machine fit the screen watching them.

## Changes

- **A Linux machine can now give each stream a screen the size of the
  device watching it.** Turn it on in Settings › Hosting. An ultrawide
  gets an ultrawide picture from a host whose own monitor is nothing of
  the sort, instead of a smaller one with black bars down the sides. The
  host's own screen changes with it for the length of the stream and
  changes back afterwards — and now changes back too if a stream ends
  badly and never gets the chance.
- **Your own machines are no longer sometimes filed as other people's.**
  A machine that said who it was before Dusk had finished reading your
  account list was put under "Other machines on this network" and left
  there, which lasted until Dusk happened to be restarted at a better
  moment. Your account decides it now, every time it looks.
- **A machine with no screen of its own can be set up to do this.**
  `dusk screen on` from a terminal, alongside the existing `dusk setup`,
  `dusk signin` and `dusk status`, for a host in a cupboard.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.26 — October 21, 2026

Pairing works again with an up-to-date host.

## Changes

- **Connecting to a machine running a recent host no longer hangs on
  pairing.** Newer hosting software asks which pairing request is being
  approved, and Dusk was not saying — so the request sat waiting, timed
  out, and reported itself as a PIN that had been turned down. Dusk now
  looks the request up and approves it. Hosts that do not ask are
  unaffected, and nothing about how you connect has changed.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.25 — October 21, 2026

Signing in somewhere else now reaches a window that is already open.

## Changes

- **A window no longer keeps using a sign-in that has been replaced.** Dusk
  reads your sign-in when it starts and keeps it for as long as it runs. If
  you signed in again from somewhere else — a terminal, or another copy of
  Dusk — the open window never noticed, kept using the old one, and refused
  your own machines as belonging to a different account. It now checks again
  when GitHub turns the old one down.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.24 — October 21, 2026

One machine, one card.

## Changes

- **Your machines no longer appear twice.** Since the grid was split into
  your machines and everything else, a machine running an older Dusk
  showed up in both lists — once from your account with no address, once
  from the network with one. Dusk now recognises them as the same machine
  by name when the other end is too old to say who it is, and shows a
  single card with the address, as yours.
- **A machine signed in before address sharing existed can now receive
  it.** It was given a new key to receive with on every launch instead of
  keeping one, so addresses from your other machines would never have
  reached it.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.23 — October 21, 2026

No change you can see. The last release's fix is now proven rather than
assumed: the case it guards against — a keystore that will not answer —
could not be reached by a test before, and now is.

Version v0.3.22 — October 21, 2026

Signing in again keeps the machine you already had.

## Changes

- **A machine no longer becomes a different machine when the keystore is
  briefly unavailable.** Signing in again checks whether this machine is
  already signed in, and could not tell the difference between "it is not"
  and "the keystore would not say" — so a locked keyring or a dismissed
  password prompt gave the machine a brand new identity, left its old one
  stranded on your account as a duplicate, and cut it off from the
  addresses your other machines share. It now stops and says so instead of
  guessing.

If you have a machine listed twice on your account, the older entry can be
removed; it was this.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.21 — October 21, 2026

Only your own machines can read where your machines are.

## Changes

- **The addresses your machines share are now encrypted.** They are kept
  in a private list on your GitHub account, which v0.3.20 wrote in plain
  text. That list is unlisted rather than secret — anyone holding its
  address could read it — and where your machines answer is a map of your
  network. Each machine now seals its addresses so that only the other
  machines signed in to your account can open them.

Nothing to do: machines re-share their addresses, sealed, the next time
they notice a change. A machine that has not been signed in since this
release keeps working as before and simply shares nothing until it is.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.20 — October 21, 2026

Your machines are there when you are somewhere else.

## Changes

- **Machines reached over a VPN no longer have to be typed in.** Dusk finds
  machines by listening to the local network, and that does not reach
  across a VPN — so away from home your own machines were present in the
  grid but unreachable, unless you had added their address by hand on every
  machine you wanted to reach them from. Each machine now tells your
  account where it answers, and the others try that when the local network
  turns up nothing.

This uses a VPN you already run — Tailscale, ZeroTier or similar. Dusk
does not run a server of its own and still cannot reach a machine that is
not on one. Addresses are shared through the same private list that
already holds your machines, visible only to your account.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.19 — October 21, 2026

Your machines stay in the grid when they are switched off.

## Changes

- **A machine of yours no longer disappears when it stops hosting.** The
  grid showed what was announcing itself on the network, so a machine you
  own that was turned off — or that had its hosting uninstalled — simply
  vanished, which looks like Dusk losing it rather than like the machine
  being off. Every machine signed in to your account now keeps its card,
  and says it has not been found rather than claiming to be offline.
  Its card gives way to the real one the moment the machine turns up.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.18 — October 21, 2026

The grid says which machines are actually yours.

## Changes

- **"Your machines" now means your machines.** The grid listed everything
  on the network that can host, under a heading that claimed they were all
  yours — so someone else's computer looked exactly like one of your own.
  Machines signed in to your account now come first, and anything else
  that can host here is listed below as "Other machines on this network".
  Nothing is hidden: a machine missing entirely would just look like Dusk
  failing to find it. Pairing with one of those still asks for a PIN, as
  it always did.

When you are not signed in, Dusk cannot tell whose machines are whose, so
it shows one list exactly as before.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.17 — October 21, 2026

Pairing works the first time, not the second.

## Changes

- **First-time pairing no longer needs a second go.** The machine being
  connected to waited thirty seconds and then gave up — but a streaming
  client that has just started spends longer than that looking for the
  machine before it can pair at all, especially on a computer with several
  network connections. The second attempt always worked because by then it
  had warmed up. The host now waits as long as the client is allowed to
  take, so the first attempt is the one that works.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.16 — October 21, 2026

Pairing your own machines works again.

## Changes

- **"That PIN was not accepted" when nothing was wrong.** Connecting one
  of your machines to another could fail with that message even when both
  were signed in to the same account and everything else was right. The
  machine being connected to gave the other one five seconds to get ready,
  then gave up — and giving up stopped the machine that was still starting.
  It now waits long enough for a client that takes a moment to start, which
  is most of them.

If a PIN really is wrong, you will now wait half a minute to be told so.
That is the cost of not cutting off every pairing that was merely slow.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.15 — October 21, 2026

Dusk now says when a GitHub sign-in has run out.

## Changes

- **"You're not signed in to the same GitHub" when you were.** Signing in
  lasted eight hours. After that a machine could no longer check which
  machines are yours, so your own machines looked like strangers' and
  pairing asked for a PIN — while the app still showed you as signed in.
  Dusk now notices and says so, on the Account screen and in `dusk status`,
  instead of leaving you to guess.
- **`dusk status` shows the sign-in**, so a machine set up over SSH says
  whether it will actually pair without a PIN.

Signing in again fixes it. If you run your own GitHub app for Dusk, turn
off "Expire user authorization tokens" in its settings and sign-ins stop
running out at all — Dusk cannot renew them for you, because renewing
needs a client secret that an app on your own computer has nowhere safe to
keep.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.14 — October 20, 2026

Sign a machine in without a screen in front of it.

## Changes

- **`dusk signin`.** Signing in to GitHub is what lets your machines pair
  with each other without anyone typing a PIN, and until now it needed the
  window — so a machine in a cupboard could host, but could never be one
  your others recognised. This prints a short code, you enter it on any
  device you already have, and that machine joins the rest. It says so if
  the sign-in could not be kept, rather than leaving a machine that looks
  signed in and is forgotten at the next restart.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.13 — October 20, 2026

A machine that logs in on its own can now keep its sign-in.

## Changes

- **Hosting set up over SSH keeps its sign-in.** On Linux the place Dusk
  keeps secrets has to be unlocked, normally by the password you type at
  the login screen. A machine set to log in automatically never types one,
  so Dusk could not save anything: it looked set up, then forgot which
  machine it was at the next restart and quietly stopped being one your
  other machines recognise. `dusk setup --unlock-keyring` opens it for
  this restart, reading the password from standard input and leaving the
  keyring's own password untouched.
- **`dusk setup --store=tpm`, for a machine nobody logs in to.** Keeps
  Dusk's secrets sealed to that machine instead, so they survive a restart
  with nobody there. They can only be read back on the machine that wrote
  them — move the disk elsewhere and they are unreadable. If there is no
  TPM to seal to, the command refuses rather than storing anything in the
  clear.
- **`dusk status` says where secrets are kept**, and says so plainly when
  a locked keyring means nothing can be saved.
- **No more "systemctl did not answer" when it did.** Turning hosting on or
  off could take a few seconds longer than Dusk was willing to wait, so
  work that had succeeded was reported as having failed.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.12 — October 20, 2026

Set a machine up to host without sitting in front of it.

## Changes

- **`dusk setup` and `dusk status`.** A machine you only ever stream from
  often has nobody at it — a box in a cupboard, a headless Linux host, one
  you reach over SSH. Until now setting one up needed a desktop session and
  a mouse, because every step was a button. `dusk setup` carries out the
  same steps the Setup screen does, in the same order, and prints what it
  did and what is left. `dusk status` says whether hosting is installed,
  running, and set up. Running `dusk` with no arguments opens the window as
  before. Steps only you can finish are listed, with what to do, and do not
  count as a failure. A virtual display is never installed this way: that
  stays a thing you ask for.
- **Hosting comes back after a reboot on Linux.** Its background service was
  tied to a target that Ubuntu's GNOME never switches on, so it was set to
  start at sign-in and then quietly didn't. Only affects a host set up from
  this version onwards; one already installed keeps the service it has.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.11 — October 20, 2026

Setting up hosting works on Windows. It never did before this release.

## Changes

- **Install hosting on Windows.** Setup › Install hosting failed every
  time with "this installation package could not be opened", on every
  Windows machine, in every version that had the step. Dusk handed the
  installer's path to Windows in a way that cut it at the first space,
  and the path always has one. A Windows machine that already hosts was
  never affected: Dusk adopts what is there instead of installing.
- **No more flashing window.** Dusk checks whether hosting is on every
  five seconds, and on Windows each check opened and shut a console
  window. The checks now run out of sight.
- **A way to set hosting up from Settings › Hosting.** It said hosting
  was not installed and then offered nothing that could install it.
  There is now a button to Setup, where the step lives.
- **The window buttons sit straight on macOS.** They were a few points
  above the middle of Dusk's title strip.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.10 — October 20, 2026

Windows hosts can stream a screen the size of the device you're
connecting from.

## Changes

- **Stream a screen sized to the other device.** On a Windows host with
  the virtual display installed (Setup › Virtual display), turn on
  Settings › Hosting › **Stream a screen sized to the other device**.
  Windows asks for permission once. After that, connecting with
  Settings › Streaming › Resolution on **Match the host** streams at your
  own screen's size, for example 3440×1440 on an ultrawide, with no black
  bars. The host's own monitors switch off while a stream runs and come
  back when it ends. A screen size the host doesn't have streams at the
  closest one of the same shape.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.9 — October 20, 2026

Bitrate and video format settings, and the in-stream Dusk icon within
reach on NVIDIA Linux machines.

## Changes

- **Choose a bitrate.** Settings › Streaming › Bitrate is Automatic, which
  sizes it to the stream's resolution and frame rate, or a fixed 5 to
  150 Mbps. Lower it if the picture stutters; raise it if it looks blocky.
- **Choose a video format.** Settings › Streaming › Video codec is
  Automatic, H.264, HEVC (H.265) or AV1. Automatic picks the best one both
  machines can handle in hardware.

## Fixes

- **The Dusk icon stays inside the picture on NVIDIA Linux machines.**
  There the stream is drawn a different way, which put the icon in the
  window's corner. When the stream is narrower than the screen, that
  corner is in a black bar the mouse can't reach.
- **Matching the host's screen works with Windows hosts.** Windows'
  firewall blocked Dusk from asking a host its screen size, so streams
  fell back to 1080p. On each Windows host, update Dusk and run **Open the
  firewall for hosting** in Setup again; it now lets Dusk through as well
  as hosting, and clears any rule that was blocking Dusk.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.8 — October 20, 2026

A tidier window that holds still.

## Changes

- **The header stays put.** Switching between Machines and Settings no
  longer shifts the top of the window. Refresh and Add machine now sit
  beside the "Your machines" heading, with a count of your machines.
- **Machine cards say something useful.** An online machine shows how
  quickly it answers; an offline one shows when it was last seen.
- **This machine matches the rest.** It is a slim card showing whether
  hosting is on and at what address. Click it to open Hosting settings,
  or Setup if hosting isn't set up yet.
- **Settings is easier to scan.** The sidebar has icons, each switch sits
  on the same line as its label, and stacked settings have a divider
  between them.
- **Ending a stream from the drawer** uses a smaller button sized to its
  label.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.7 — October 19, 2026

Fixes v0.3.6 opening to an empty window.

## Fixes

- **Dusk opens to your machines again.** v0.3.6 waited on itself while
  gathering what the window shows, so it never finished: the window
  stopped at the Dusk header with nothing beneath it, every time. An
  install stuck on v0.3.6 still checks for updates and offers this one
  in the titlebar.

Everything from v0.3.6 is unchanged: streams at the host's screen size,
Settings › Streaming › Resolution, and the Dusk button staying inside the
picture.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.6 — October 19, 2026

Streams match the host's screen, and the Dusk button stays within reach.

## Streaming

- **Streams run at the host's screen size.** Until now every stream was
  1280×720. Dusk now asks the host's Dusk how big its screen is before a
  stream starts. A host that doesn't run Dusk, or runs an older version,
  streams at 1080p.
- **Settings › Streaming › Resolution** chooses something else: the size
  of the screen you're sitting at, or 720p, 1080p, 1440p or 4K. The
  bitrate follows the size.

## Fixes

- **The Dusk button stays inside the picture.** When the window's shape
  didn't match the stream's, as on an ultrawide, the picture had black
  bars and the Dusk button sat out in a bar where the mouse couldn't
  reach it. Only Linux with Vulkan got this right; Windows, Mac and
  Linux's other drawing paths now do too. On Windows the menu's buttons
  also missed clicks.

## Known limits

- While a game holds the mouse, the button can't be pointed at;
  Ctrl+Alt+Shift+O opens the menu.
- The titlebar has been checked on Linux, not yet on Windows or a Mac.
- On a Mac, hosting keeps running the previous version until it next
  restarts.
- Windows builds remain unsigned (SmartScreen: *More info* → *Run anyway*).
- Networking is LAN or your own VPN only, by design.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.4 — October 19, 2026

Your GitHub account is the only sign-in, and streaming works from the
Linux AppImage again.

## Pairing

- **Machines on your GitHub account pair with each other on their own.**
  No PIN, and nobody has to be at the other machine.
- **Dusk looks after the host's password itself.** There is nothing to
  sign in to apart from GitHub.
- **Let other devices pair** (Settings › Hosting) is off to begin with.
  Turn it on for phones, TVs or someone else's machine; each one then
  needs someone at this machine to allow it.

## Fixes

- **Streaming works from the Linux AppImage.** In v0.3.3 the streaming
  client inside the AppImage was damaged while it was being built, so every
  stream failed straight away. Hosting from the AppImage was broken the
  same way. The `.deb` was not affected.
- **A failed stream says why.** Dusk shows the reason the stream gave, or
  says that the streaming client crashed.

## Known limits

- This is the first update self-update delivers. A v0.3.3 Dusk offers it on
  its own; older versions need installing by hand.
- The titlebar has been checked on Linux, not yet on Windows or a Mac.
- On a Mac, hosting keeps running the previous version until it next
  restarts.
- Windows builds remain unsigned (SmartScreen: *More info* → *Run anyway*).
- Networking is LAN or your own VPN only, by design.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.3 — October 19, 2026

Dusk has its own titlebar and now keeps itself up to date.

## Updates

- **Dusk updates itself.** It looks for a new version shortly after it
  opens and every few hours after, and downloads it in the background.
- **It never restarts on its own.** When an update is ready, **Restart to
  update** appears in the titlebar, so a stream or a hosted session is
  never cut off. **Settings › About** has **Check for updates**.
- **This version has to be installed by hand.** From here on, Dusk
  updates itself.
- Updates come to the macOS app, the Windows installers and the Linux
  AppImage. A copy installed from the `.deb` updates through your package
  manager.

## Titlebar

- **On Windows and Linux, Dusk draws its own titlebar** with minimise,
  maximise and close. Close still follows the Startup setting: to the
  tray, or quit.
- **On a Mac, the window buttons sit over Dusk's own bar.**

## Fixes

- **Opening Dusk from the tray looks for machines again**, so a Dusk that
  started in the tray no longer shows the list from when it started.
- **Release builds pick up their installers reliably.**

## Known limits

- Self-update has not yet carried an install from one release to the next;
  v0.3.4 will be the first.
- The titlebar has been checked on Linux, not yet on Windows or a Mac.
- On a Mac, hosting keeps running the previous version until it next
  restarts.
- Windows builds remain unsigned (SmartScreen: *More info* → *Run anyway*).
- Networking is LAN or your own VPN only, by design.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.2 — October 19, 2026

Dusk can start when you sign in and wait in the tray.

## Startup

- **Open Dusk when you sign in**, in the new **Startup** section of
  Settings. On a Mac, Dusk has to be in Applications first.
- **Start in the tray** (the menu bar on a Mac) when opened at sign-in, so
  Dusk is ready to accept pairing and switch hosting without a window in
  the way.
- **Closing the window keeps Dusk running** in the tray by default. Turn
  this off to have closing the window quit Dusk.
- **Opening Dusk again shows the window** that is already running rather
  than starting a second copy.
- **On a Mac, Dusk's dock icon goes with its window.** It leaves the dock
  while Dusk waits in the menu bar or steps aside for a stream, and comes
  back with the window.

## Fixes

- **"Looking for machines" no longer stays on forever.** It shows for a few
  seconds when Dusk starts and after **Refresh**, while Dusk is actually
  looking. Dusk still notices a machine that appears later.

## Known limits

- The startup settings have been built for every platform but not yet run
  on each. Please report what you find.
- During a stream the stream's own window keeps its dock icon on a Mac.
- Hosting on a Mac has not been run end to end yet.
- Windows builds remain unsigned (SmartScreen: *More info* → *Run anyway*).
- Networking is LAN or your own VPN only, by design.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.1 — October 19, 2026

Hosting is now built into Dusk on macOS too.

## Hosting on macOS

- **Nothing to download.** Hosting ships inside Dusk as **Dusk Host**, a
  universal app for Apple Silicon and Intel, signed and notarized with Dusk.
  **Turn on hosting** registers it to start in the background when you sign
  in. Nothing is copied into Applications and there is no administrator
  prompt.
- **It shows as Dusk Host** in Screen Recording, Microphone and
  Accessibility, so the privacy steps name Dusk rather than another program.
- **Keep Dusk in Applications.** Hosting runs from inside Dusk, so Dusk asks
  to be moved out of the disk image first. If you move Dusk later, press
  **Turn on hosting** again to point hosting at the new place.

## Known limits

- Hosting on a Mac has not been run end to end yet; the build, signing and
  notarization are proven, the running service is not. Please report what
  you find.
- The macOS dock icon still does not step aside during a stream.
- Windows builds remain unsigned (SmartScreen: *More info* → *Run anyway*).
- Networking is LAN or your own VPN only, by design.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.3.0 — October 19, 2026

Dusk sets up a machine to host by itself, pairs your own machines without a
PIN, and keeps every setting in one place.

## Hosting without the setup

- **Hosting comes with Dusk** on Windows and Linux. Installing it no longer
  means a separate download, and Dusk registers it to start in the background.
- **No password to make up.** Dusk creates the host's sign-in itself and keeps
  it in the system keystore, so the sign-in form is gone. **Finish setting up
  hosting** on a host that was set up before Dusk replaces the password it
  had.
- **Set up this machine** runs every step that can be automated, in order:
  the background service, the firewall (one prompt on Windows, not two) and,
  on Linux, the input permission controllers need.
- **A virtual display on Windows**, for hosts with no monitor attached or
  for streaming at a resolution the monitor lacks. It is an optional step with
  its own confirmation, never part of **Set up this machine**. It installs the
  user-mode Virtual Display Driver (MIT, signed), pinned to release 25.7.23
  and checked against a hash written into Dusk.

## Pairing

- **Pair without typing a PIN** when the other machine runs Dusk. It shows
  **Allow** with your machine's name, and one press finishes the pairing.
  Dusk listens on TCP port 47850 for this; Windows asks to allow it once.
- **Sign in with GitHub** under Settings › Account, and machines signed in to
  the same account pair with each other with no prompt at all. It is
  optional. Dusk asks GitHub only for permission to keep one private gist
  listing your machines, which holds each one's name and public key. There
  is still no server of Dusk's own.

## Streaming

- Dusk steps aside once a stream starts and comes back when it ends.
- **Leave the stream** in the device drawer ends the stream and leaves the
  game running on the host.
- When a stream fails, the drawer says why.

## Settings

Everything that changes this machine is now under a **Settings** tab, split
into Account, Hosting, Setup, Host settings and About. The Machines tab
shows a summary of this machine with a link to the right section.

## Known limits

- None of this has run end to end between two real machines yet: hosting
  setup, PIN-free pairing, GitHub pairing, Leave the stream and the Windows
  display driver are unit-tested and compile-checked only. Expect rough
  edges and please report them.
- macOS still downloads hosting rather than bundling it, and its dock icon
  does not step aside during a stream.
- Windows builds remain unsigned (SmartScreen: *More info* → *Run anyway*).
- Networking is LAN or your own VPN only, by design.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.2.0 — October 19, 2026

Windows and Linux builds, and the in-stream overlay actually ships.

## Windows and Linux

Every release now builds all three platforms. The Rust side has been
cross-platform since the host backends were written and CI has compiled and
tested it on all three ever since; only the packaging was macOS-only, so none
of that work could reach anyone not on a Mac.

- Windows: an `.msi` for managed or scripted installs, and a per-user
  `-setup.exe` that installs without administrator rights.
- Linux: a `.deb` and an `.AppImage`, x86_64.

Both are **unsigned**. On Windows that means SmartScreen shows "Windows
protected your PC" on first run, and getting past it is *More info* → *Run
anyway*. Signing needs an Authenticode certificate, and every route to one
requires a verified organisation, so it waits until there is demand to
justify the cost.

## The in-stream overlay

Dusk streams through its own fork of Moonlight, which carries a floating
overlay — a draggable handle that opens a menu without leaving the stream.
No packaged build had ever actually contained that fork: a release build
looked for it only in a developer's sibling checkout, so every install fell
through to whatever Moonlight was on the machine. That streams perfectly well
and has no overlay, which is why the feature looked broken rather than
absent.

Builds now carry the client, and the device drawer says so when it is running
through a stock Moonlight instead of guessing.

The client also presents as Dusk Stream now, with Dusk's icon, rather than
announcing itself as Moonlight in the dock, the taskbar and window titles.

## Known limits

- The client path has still not been tested against a second machine.
- The Windows and Linux host paths are compile-checked and have not run on a
  real machine, so hosting from them is untested.
- A Mac cannot usefully run Sunshine, so `DUSK_MOCK=1` remains the way to
  work on the UI there.
- Networking is LAN or your own VPN only — no accounts, no relay, by design.

## Install

macOS: the `.dmg`, signed and notarized, universal. Windows: the `.msi` or
the `setup.exe`. Linux: the `.deb` where it fits, otherwise the `.AppImage`.

Version v0.1.0 — October 16, 2026

First tagged build, and the first one that is signed and notarized, so macOS
opens it without the unidentified-developer warning.

This is an early preview. The device grid is real and working; most of what
sits behind it is built but has not been exercised against a second machine.

## What works

- Device grid — every machine on the network appears as a card showing online,
  paired, and hosting state, fed by real mDNS discovery and `serverinfo`
  polling rather than fixtures.
- A manual address book alongside discovery, plus Moonlight's own host list as
  a source, for machines mDNS does not reach.
- Sunshine host control and the schema-driven config screens that replace
  Sunshine's web UI.
- Tray icon and first-run install paths for each platform.

## Known limits

- The client path (pair, list apps, launch via `moonlight-qt`) is built but has
  not been tested against a second machine.
- The config screens need a signed-in Sunshine host to exercise properly.
- A Mac cannot usefully run Sunshine, so `DUSK_MOCK=1` remains the way to work
  on the UI there.
- Networking is LAN or your own VPN only — no accounts, no relay, by design.

## Install

Download the `.dmg`, drag Dusk to Applications. The build is a universal binary
and runs natively on both Apple Silicon and Intel.
