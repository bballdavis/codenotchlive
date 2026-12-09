---
title: Visual tour
description: Every CodeNotchLive screen, from pairing to the Lock Screen, and the relay dashboard.
---

What CodeNotchLive looks like, screen by screen. The phone screenshots use
**Try demo rings** apart from the Settings sheet, so they match what you see
before pairing anything.

## Pair your phone

On first launch the app asks for a pairing code. **Try demo rings** shows
moving sample rings without a computer or relay, so you can look around first.

<div className="cnl-shots">

![The welcome screen: the codenotchlive wordmark, Pair Device and Try demo rings](/img/tour/welcome.webp)

![The Pair Device sheet: Scan QR Code, or paste a pairing link and tap Connect](/img/tour/pair.webp)

</div>

**Pair Device** takes a code from either place:

- **Codenotch on your computer:** Settings → Phone → Connect a Phone. This is a
  direct connection on your own network.
- **Your relay's dashboard:** Add phone. Use this to reach your rings from
  anywhere. See [Run a relay](managed-relay.md).

Scan the QR code, or paste the link if you're pairing on the same device that
shows it.

## The rings

The notch at the top of the screen is the one on your computer: one ring per
provider, in the same order and colours. The big figure is the current
window; the small one under it is the weekly window. The dock at the bottom
names the computer, says how fresh the reading is, and holds **Go Live**.

<div className="cnl-shots">

![The ring dashboard: Claude, Codex and Cursor rings in a notch, over the gradient backdrop](/img/tour/dashboard.webp)

![The Claude card: session, all-models and Fable limits with reset times, token stats, a 30-day chart, a working session and today's project cost](/img/tour/detail-claude.webp)

![The Codex card: 5-hour and weekly limits, unused resets, token stats and a 30-day chart](/img/tour/detail-codex.webp)

</div>

Tap a ring to open its card, and tap it again to close it. A card shows what
that provider reports:

- **Limits:** each window, how much is used and left, and when it resets. A
  tick on the bar marks your pace when Codenotch shows it.
- **Tokens:** lifetime and peak tokens, the longest chat, and your current and
  longest streaks.
- **Today and the last 30 days:** token totals and a daily chart.
- **Sessions and projects:** sessions that are working or waiting on you, and
  what each project cost today or this week.

Providers that report less, such as Cursor's single plan-usage bar, get a
shorter card.

## Live Activity

Tap **Go Live** to put the rings on the Dynamic Island and the Lock Screen.
They keep updating while the app is open. To keep a locked phone current,
turn on push in your relay (see [Relay dashboard](#relay-dashboard) below).

<div className="cnl-strips">

![The compact Dynamic Island: a Claude ring on the left and a Codex ring on the right](/img/tour/island-compact.webp)

![The expanded Dynamic Island: Claude, Codex and Cursor rings with their percentages and a green live dot](/img/tour/island-expanded.webp)

![The Lock Screen: the compact Live Activity card under the clock](/img/tour/lock.webp)

</div>

- **Compact Island:** two rings, one either side of the camera. Settings can
  switch this to one ring and a percentage.
- **Expanded Island:** touch and hold the Island to see every ring with its
  figures.
- **Lock Screen:** the same rings in a card. The green dot means the reading
  is current. If the computer goes quiet, the dot gives way to the reading's
  age.

## Settings

Tap the gear in the dock.

<div className="cnl-shots">

![Settings, Connection: the paired computer with Refresh, Pair Again and Disconnect; below it the Lock Screen style](/img/tour/settings-1.webp)

![Settings, Live Activity: Compact and Large Lock Screen styles, Backdrop and Glass backgrounds, Go Live, Go live automatically, and the Dynamic Island style](/img/tour/settings-2.webp)

![Settings, Notch and Rings: the notch at the top or bottom, and the ring options that come from Codenotch](/img/tour/settings-3.webp)

</div>

| Section | What you can change |
| --- | --- |
| **Connection** | Which computer or relay the phone reads. **Refresh** asks the computer to read its providers now. **Pair Again** scans a new code. **Disconnect** forgets the pairing on this phone. |
| **Live Activity** | The Lock Screen card, **Compact** or **Large**, on a **Backdrop** or **Glass** background. **Go Live** starts or ends the activity, and **Go live automatically** starts it each time the app opens. |
| **Dynamic Island** | **Two rings**, or **Ring and %**. **Island ring** picks the provider on the Island's left: **Fullest** always leads with the fullest ring, or pin one provider there. |
| **Notch** | The notch at the **Top** or **Bottom** of the screen. The dock moves to the other end. |
| **Rings** | Shown here, but set in Codenotch on your computer: whether percentages show used or left, the reading under each ring, where the weekly ring sits, and the accent colour. |

## Relay dashboard

The [relay](managed-relay.md) has its own private dashboard, at
`http://127.0.0.1:8795` by default. It lists the phones paired to the relay
and the computers linked to it. These screenshots are of a new relay.

![The relay dashboard: the codenotchlive relay notch above empty Phones and Computers lists, each with an add button](/img/tour/relay-dashboard.webp)

<div className="cnl-shots cnl-shots-wide">

![Pair your iPhone: a one-time QR code and pairing link that expires in five minutes](/img/tour/relay-invite.webp)

![Link a computer: paste a pairing link copied from Codenotch's Connect a Phone](/img/tour/relay-link.webp)

![Relay settings: the time zone for times on the page, and Live Activity push, which needs an APNs key](/img/tour/relay-settings.webp)

</div>

- **Add phone (+):** shows a one-time QR code and link. Scan it with
  CodeNotchLive. It works once and expires after five minutes.
- **Link a computer (+):** in Codenotch, open Settings → Phone → Connect a
  Phone, copy the link, and paste it here. Every phone paired to the relay
  can then choose that computer.
- **Settings (gear):** the time zone used for times on the page, and
  **Live Activity push**, which keeps locked phones current. Push needs an
  APNs key from the app's publisher; see
  [Run a relay](managed-relay.md#push-live-activity-updates).
