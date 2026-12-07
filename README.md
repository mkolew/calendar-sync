<p align="center">
  <img src="assets/hero.svg" alt="Two calendars side by side, each meeting in one copied to the other as a plain blue block" width="400">
</p>

<h1 align="center">Calendar Sync</h1>

<p align="center"><i>One person, several calendars, no double bookings.</i></p>

A macOS menu bar app for people who work across several calendar accounts. It copies each meeting into your other accounts as a bare `Busy` block, so colleagues in every organisation see when you are taken, and nobody sees what the meeting is.

It works with any account macOS can hold: Google, Microsoft 365, iCloud and others. It needs no app registration with Google or Microsoft, and it uses no AI.

```
[menu bar icon]
  Synced 14:05: 3 added, 1 removed
  Accounts
  ● Acme Google · Company        ▸
  ● Contoso Exchange · Client    ▸
  ○ iCloud · Personal            ▸
  Add account…
  ──────────────
  Sync now
  Preview…
  Pause automatic sync
  Sync period                    ▸
  Remove all blocks…
  Start at login
  ──────────────
  Quit Calendar Sync
```

## How it works

1. You add your accounts to macOS, in System Settings → Internet Accounts, with Calendars turned on. **Add account…** opens that pane.
2. In the menu, you tick **Include in sync** for each account that takes part.
3. A meeting in one included account becomes a `Busy` block in every other included account. To keep the blocks out of an account, such as a personal one, untick its **Receive Busy blocks**: its meetings still block the others.

The block carries the meeting's time and nothing else of the meeting: no title, no attendees, no location, no description. Its title is plain `Busy`, unless you tick **Show source in blocks here** for the account that receives it. Then the title says which account the meeting is in: `(CORP) Busy` if you named that account CORP, `(Company) Busy` if it only has a role. When you change the setting, a name or a role, the next sync renames the existing blocks.

## When a meeting gets no block

- An account that already holds the meeting gets no block for it. This covers a meeting that invites two of your addresses, and a meeting you forwarded from one account to another.
- Meetings you declined, cancelled meetings, events marked free and all-day events are skipped.
- An event titled `Busy` or `(…) Busy` is never copied, so a block can't be copied back.

The app knows your address in each account from the meetings it reads. If you are invited on another address, add it under the account's **Edit emails…**.

## The menu

- `●` is included, `○` is not. Each account has a submenu:
  - **Include in sync** turns the account on or off.
  - **Role** labels it Personal, Company, Client, Other or None. Every included account blocks every other one, whatever its role.
  - **Name…** gives the account your own name, such as the company's. Name and role only show in the accounts where **Show source in blocks here** is ticked.
  - **Receive Busy blocks** is on by default. Untick it for an account that must block the others but get no blocks itself; the next sync removes the blocks it already has.
  - **Show source in blocks here** titles the blocks in this account after the account each meeting is in. It is off by default. Tick it for your own company's calendar, to see where a block comes from; leave it off for a client, so they only see `Busy`.
  - **Calendar** picks the calendar that is read and that receives the blocks. Leave it on the account's main calendar: colleagues only see that one when they check if you are free.
  - **Also read** ticks more calendars of the account, such as a family calendar. Their events block the other accounts too. Blocks still go only to the calendar picked under **Calendar**.
  - **Edit emails…** adds your other addresses in that account.
  - **Delete account…** opens the account in System Settings, where macOS asks you to confirm.
- **Sync now** fetches fresh data and syncs, from the start of this week onwards.
- **Preview…** lists the blocks a sync would add and remove, without changing anything.
- **Pause automatic sync** is on when you first start the app. Look at the preview, then untick it.
- **Remove all blocks…** deletes every block the app added, in all accounts, and pauses automatic sync. Use it when a sync went wrong. Your own events are not touched.
- **Sync period** sets which meetings are copied: This week, 2 weeks, 1 month, 2 months or 3 months. The period always starts at the beginning of this week, so the days already past are included. It moves forward each week, so a later meeting gets its block when it comes inside. Recurring meetings get one block per occurrence in the window.

While unpaused, the app syncs when a calendar changes and every 5 minutes.

## Limits

- **Colour.** macOS can colour a calendar, not a single event, so the blocks take the colour of the calendar they are in.
- **Accounts macOS can't add.** If an organisation refuses the sign-in in Internet Accounts, the app can't write to that account. You can still subscribe to its published calendar link in the Calendar app: the account then blocks your others, but gets no blocks itself.
- **Add account… and Delete account…** press the buttons in System Settings for you. This needs the Accessibility permission and English button labels. Without them the pane opens and the menu's first line says what to click.
- **Beyond the window** you look free. Pick a longer **Sync period** if people book you far ahead.

## Safety

- The app deletes only blocks it created. It recognises them by a marker in the block's notes, `[calendar-sync:…]`, and by a record in `state.json`.
- The marker is a hash. It shows nothing about the meeting.
- Settings and the record live in `~/Library/Application Support/calendar-sync`. Nothing leaves your Mac except the blocks themselves, which macOS sends to your calendar accounts.

## Build

Needs macOS 14 or later and the Command Line Tools (`xcode-select --install`).

```bash
./build.sh install
```

This builds `build/Calendar Sync.app`, copies it to `~/Applications` and starts it. macOS asks for calendar access on the first start. The app is signed for your Mac only, so build it yourself rather than share the binary.

If you rebuild often, run this once first:

```bash
./make-cert.sh
```

It creates a signing certificate in your login keychain, and `build.sh` signs with it from then on. Without it, macOS sees each build as a new app and asks for calendar access and Accessibility again. The first build after it asks to use the key: choose **Always Allow**.

Checks from a terminal:

```bash
"build/Calendar Sync.app/Contents/MacOS/Calendar Sync" --self-test
```

```bash
"build/Calendar Sync.app/Contents/MacOS/Calendar Sync" --list
```

```bash
"build/Calendar Sync.app/Contents/MacOS/Calendar Sync" --dry-run
```

`--self-test` checks the sync rules, `--list` prints the accounts, and `--dry-run` prints what a sync would change.

## License

MIT. See [LICENSE](LICENSE).
