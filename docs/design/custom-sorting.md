# Custom sorting, hiding and renaming (issue #165)

**Status (2026-12-01): built, merged to main (PRs #204, #206, #207), unreleased.**
Playlist order + Sort A-Z (#204), Arrange Channels / "My order" (#206),
Organise from Your Phone (#207). Tested on the Chromecast with real data
(197 categories load in ~1.4 s; 17,313 channels in ~16 s, then every category
switch is local). Not built: hiding/renaming whole playlists on the page
(order only), resetting channel order from the page (use Arrange Channels →
Reset on the TV), My order in Android Auto. Server: `organizer_server.dart`;
backend `organizer_backend.dart`; page `organizer_page.dart`; dialog
`organizer_dialog.dart`. Not tested: touch dragging on a real phone.

Owner brief (2026-12-01): full custom ordering of categories and channels,
easy and self-explanatory; the same QR idea as "Enter it from your phone" for
a phone page where a power user can sort, hide, show and rename everything.

## Decisions (owner)
- Phone page covers: playlists (order, hide), categories (order, hide, rename),
  channels (order, hide, rename).
- **Draft + Save**: edits stay on the phone page until Save; Save applies them
  all at once. Closing the page without saving changes nothing.
- **One global channel order** (not one per category).
- The page's server lives **exactly while the QR code is on screen**: no
  timeout of its own. If the QR screen is gone and the server is somehow still
  up, the server must shut itself down and the open page must say so.

## What exists already
- Per profile: `hiddenCategories`, `categoryNames`, `categoryOrder`
  (`profile_service.dart`, `liveCategories()`), channel hide and rename
  (`ChannelCustom` in `channel_customisation.dart`, kept in preferences).
- `profiles.customChannelOrder` column exists but nothing uses it: left alone
  (it is a map, and backups carry it); the new order lives in `ChannelCustom`.
- Playlist order and A-Z (PR #204), `playlist_order.dart`.
- The QR server `phone_entry_server.dart` (LAN-only address, one-time token,
  Host check, bad-request limit).

## Data model
- `ChannelCustom.order`: `List<String>` of channel ids, the profile's global
  order. Channels not listed follow, in the normal order. Sort setting gets a
  third value, `custom` ("My order"), next to `az` and `provider`.
- Reordering a subset (one category's channels in the page, or a Move up/down
  on the TV) puts those channels back into the slots they already occupy in the
  global order, in the new order. So a category shuffle never disturbs other
  categories.
- Hidden and renamed work as today. Category and playlist settings reuse the
  existing fields.

## Phases (one PR each, each device-tested on the Chromecast)
1. **Channel order on the device.** `ChannelCustom.order`, `custom` sort mode,
   used by the channel list, TV guide, channel switcher and Android Auto.
   Hold OK a channel → Move up / Move down / Move to top; a plain-English
   "My order" choice in the sort toggle; Reset order. Pure functions + tests.
2. **Organiser server.** `organizer_server.dart`: sessions, JSON API
   (`GET /api/state`, `POST /api/save`), same safety rules as the entry
   server, no timer. Owner-alive check (see below). Tests.
3. **Organiser page + TV screen.** QR card under Settings → Live TV
   ("Organise from your phone"); the page: tabs Playlists / Categories /
   Channels, search, drag or up/down, hide/show, rename, Draft + Save,
   Reset. Big lists are paged/virtualised (18k channels).

## Session rules (phase 2)
- Up only while the QR dialog is open; the dialog calls `stop()` on close,
  Back, app pause and navigation away.
- Heartbeat: the page pings every few seconds. The server also checks an
  `ownerAlive()` callback every 2 s (the dialog is still mounted and the app
  is in the foreground); if it is false the server stops itself.
- A page whose server has gone sees a failed ping and shows "Session ended.
  Scan the code on your TV again." and disables Save, keeping the draft text
  on screen so nothing is lost silently.
- Save is accepted once per page load unless the page reloads state; a second
  phone is refused while one has the session (single active editor).
- A stale draft (the TV changed since the page loaded) is detected with a
  revision number; the page offers "Reload" rather than overwriting.

## Privacy notice (owner, 2026-12-01)
The user must be told, plainly, on **both the TV's QR screen and the phone
page**, that no data is ever sent outside their home: the page and everything
they change travel only between the phone and the TV over the local network, no
outside service is involved, and the code is open for anyone to audit on
GitHub (link to the repository). This must be true, so the server binds only
the LAN address, serves no third-party scripts, fonts or images, and makes no
outbound requests. A test asserts the page contains no external URLs other than
the GitHub link.
