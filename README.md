# Wuber Tablet

A companion add-on for **Wuber** on **World of Warcraft Classic Era (1.60.1)**.
It speeds up everything around Wuber's summon flow — invites, your spot in the summon list,
and replaying Wuber's own calls.

Single file, no libraries, no dependencies besides Wuber itself.

## Tablet UI (v2.0.2)

The screenshots below show the in-game Wuber Tablet interface, with each image next to the tab it documents.

- WuberTablet is the **tablet companion** to Wuber's mobile-phone driver UI: it uses the same
  Inter fonts (`Wuber\Media\fonts`), the same night-violet / gold palette, pill tabs and flat
  cards as Wuber's `Theme/Tokens.lua`.
- **Wuber glass + rounded tablet frame**: Wuber's own `rounded.tga`, `rounded_edge.tga` and
  `shadow.tga` nine-slice art, 26px rounded corners, dark bezel, soft top sheen and Wuber's
  default "mix" translucency (top ~80%, bottom ~88% glass). Cards, tabs and buttons use
  Wuber's pill/14px radius.
- **Tablet status bar**: clock + Wuber Tablet brand on the left, Dynamic Island pill in the
  centre showing the active tab, and Wuber signal bars + battery on the right. A red-on-hover
  **X close button** sits at the top-right corner of the status bar, and a home indicator pill
  at the bottom centre; both close the window (minimap W or `/wt` reopens it).
- The whole window is **resizable** (drag the lower-right corner). Default 1040x720, bounds
  860x600 to 1800x1200. Every tab, table, chart, label and the status bar lays itself out again
  for the new size. The size is saved per profile in `WuberTabletDB.profiles[*].ui`.
- **Tooltips**: hover any column heading or short label (`St`, `Q`, `Up`, `Sum`, `S/h`, `G/h`,
  `Avg S/h`, `Avg G/h`, `Peak`, `Drv`, `Ask/h`, `Sum/h`, `Fare`, `Est g/h/driver`, `Best hr`,
  `Ord/24h`, ...) or any tab for a plain-English explanation.
- **Charts** (Live 24h orders, Crew 14-day gold, Riders 12h summons, Spots 24h est gold/hour and
  14-day own gold) are drawn area/line charts with horizontal + vertical gridlines, value and
  time axes, a gradient fill, point markers and a hover crosshair with a detailed tooltip.

## Summon & gold tracking (v1.5.3)

Wuber broadcasts a driver's **verified summons** count (`d.rank`, a lifetime counter Wuber only
increases for confirmed app rides). v1.5.3 uses it together with a seat-cycle fallback and
de-duplicates the two:

- **Verified rank deltas** — first sighting is only a baseline (lifetime rank is never counted).
  Every later increase adds a completed summon. If it matches a pending seat invite, the fare
  and location seen at invite time are used.
- **Seat-cycle fallback** — a `FreeSeats` drop (up to 4) opens a pending invite instead of
  counting immediately. It completes when seats come back after at least 15 seconds, or after a
  ride-length timeout (clamped 120–420 s, scaled by the driver's average summon time). Quick
  declines (seat returns in under 15 s) are ignored.
- **No double counting** — rank and seat signals are paired FIFO one-to-one. Guild-house/free
  rides still count as summons but add **0 gold**.
- **Gold** = completed summons × fare observed for that ride (0 for guild-house rides).
- **Spots observed Gold/h** — tracked drivers' completed gold divided by their tracked online
  seconds at each place (shown once a place has 30+ minutes of driver time); falls back to the
  hour-of-day demand formula when there is not enough observed data.
- **One-time reset** — old v1.5.2 summon/gold totals were collected with the broken
  instant-seat-drop heuristic, so the first `/reload` migrates tracking to schema 2 and resets
  those counters (uptime and time-per-place are kept).

> Note: Wuber does not publish other players' ledgers. **Verified rank** is exact for app rides
> that a rider reports; seat cycles catch non-app rides heuristically. Treat other drivers'
> gold and summon counts as strong estimates, not a receipt. Your own drive log is exact.

### Sold summons — Wuber verified summons (v1.5.7, per-sale rows in v1.6.0)

Sold is no longer guessed from drivers appearing/disappearing on Wuber's list (that fired on
price changes, pauses and relogs). It now comes straight from **Wuber's own verified-summon
counter** — the `N verified summons` Wuber shows when you hover a rider (driver beacon field 22,
`d.rank`):

- **Sold** column (Crew + Riders) = the driver's lifetime verified summons count, exactly what
  Wuber's tooltip shows.
- **Every increase** of that counter = one rider who asked through Wuber and arrived by this
  driver's summon → logged as one verified sale with the driver, the location where it was
  observed, the fare at that moment and the gold (`guild-house` free rides count as a sale but
  0 gold).
- **First sighting** only stores the baseline, so a driver's lifetime count is never added as
  new sales; after that, increases count (even if the driver was briefly out of range).
- **Where to see it** — sortable **Sold** column on Crew and Riders; selecting a driver shows
  `sold N verified (M logged while tracking, gold)` plus the last verified sale. `/wt trades`
  prints the leaderboard and recent verified sales, `/wt trades <driver>` his last 20.
- **Persistence** — last 40 logged sales per driver and last 1000 global sales in
  `WuberTabletDB.track` (14-day retention). Old guessed sales were cleared once by schema 3.
- **Verified tab (v1.6.0/1.6.1)** — every verified summon as its own row: **When** (timestamp the
  counter increase was sampled, ~5s accuracy), **Driver**, **Customer**, **Place**, **Fare**,
  **Gold**, **1h** (verified summons that same driver completed in the last 60 minutes — click
  to sort by who is busiest right now), **#** (driver's verified count after that sale).
  Sortable on every column. Customer
  nickname is filled for **your own** driver queue (Wuber shows rider names only to the driver);
  other drivers show `-` because Wuber's beacon only broadcasts the lifetime count, never rider
  names. `/wt verified` opens the tab, `/wt verifiedprint` prints recent rows.

## What it does

### Invite tab + Summon Simulator (v2.0.1)
The Invite tab is now a two-column tablet layout: invite engine settings on the left and a
**live Summon Simulator** card on the right.

**Simulator card**
- **Target spot** picker (< / > / BEST) using your tracked places, live Wuber places and history.
  **BEST** scans every known spot and picks the highest projected gold/hour for the current
  settings.
- **Spot data + projection**: demand orders/hour, fare, rivals, waiting customers, best hour and
  **EST gold/hour** for the chosen crew setup.
- **Toggles** (all simulated, nothing is cast/clicked/invited in game):
  - **SUMMON:ON/OFF** — auto-summon cast speed vs manual casts (~60% slower + occasional fails).
  - **CLICK:ON/OFF** — auto-click invite/confirm speed vs manual (~9s invites + 25% declines).
  - **SNIPE:ON/OFF** — ULTRA-AGGRESSIVE sniping: instantly claims every summon request at the spot and intercepts overflow riders from public chat / other spots (large extra demand stream). Captures ~100% of arrivals whenever a lock is free and never loses a snipe; only crew cast speed/clickers limit throughput. SNIPES counts riders grabbed.
  - **SNIPE AGGRO slider** — sets simulator sniper aggression from 0–100%. Lower values reduce rider capture and overflow demand; 100% uses the most aggressive model.
  - **CMP** — compares the crew presets at the selected spot and reports projected summons/hour and gold/hour.
- **AGGRESSIVE SNIPER (Invite tab / `/wt sniper on|off`)** — watches Trade/General/LFG/World + Say/Yell for summon requests at your spot, instantly whispers the rider and queues an invite. Re-whispers the same asker every few minutes (configurable), bypassing Wuber's slow once-per-hour/one-driver-turn AutoReply. No hooks, no `/run`, no protected calls.
  - **CREW 1L+2C** — cycles crew presets: 1 lock + 2 clickers (default), 2L+2C, 3L+2C, 1L+1C, 1L+0C. A Wuber portal needs 2 clickers; fewer makes casts much slower and fail often.
  - **Real-time 1x** — the simulator runs at real clock speed once started. Use **SIM 1H** for an instant 1-hour projection.
- **Lock cards**: three Warlock lock panels showing IDLE / INVITE % / SUMMON % with moving bars.
- **Live stats**: sim time, gold, summons, average gold/hour, lost orders, snipes won, rivals.
- **TradingView-style chart**: rolling simulated gold/hour (hover points for details).
- **Controls**: START/PAUSE simulation in real time, **SIM 1H** instant 1-hour projection, RESET.
- **Event log**: last simulated events (summons completed, snipe wins/fails, declined invites).

### 1. Fast invites
- Bulk-invites players from several sources at a controlled **rate per second** (with burst).
- Pulls names from **whisper**, **party**, **LFG search results**, **Wuber tables**, **friends** and **guild**.
- **Auto-accepts** incoming invites instantly (no popup).
- Optional **auto convert to raid** and **de-duplication**.
- Live counter: queue size, sent, actual invites/sec, current group size.

### 2. Your summon spot is always #1
- Wraps the functions inside Wuber's global tables and **re-sorts every list Wuber returns**
  so your entry is index 1 and its priority/weight/score is forced to the configured max value.
- Works on plain lists and nested "entry" tables, walks `__index` metatables too.

### 3. Keep-alive bump
- A timer re-fires Wuber's own `add / update / sync / refresh` calls, so your spot always
  looks like the freshest one.

> **Function hooks are disabled.** Wrapping Wuber functions taints Wuber's own channel and
> Blizzard's secure UI: nameplates, health bars and Edit Mode can throw taint errors. The add-on
> forces hooks off on every load, including older profiles. The Live, Crew, Riders, Customers and Spots tabs
> do **not** need hooks - they only read Wuber's tables (polling, no `W.Listen`).

### 4. Live overview + local history (works at level 1, read-only)
- **Drivers online** table: every Warlock Wuber hears, with name, location, state
  (open/busy/paused), price, queue (ahead + waiting), recorded uptime, estimated summons,
  estimated gold and how long ago she was heard. Click any column header to sort (default is
  **Location**; click again to flip direction).
- **Places** table: competition + customers per location — open drivers, busy drivers,
  waiting riders, asks per hour, bounty riders, lowest fare, **orders in the last 24h** and a
  status tag (calm / busy / crowded / no driver). Sortable by every column; click a row to
  select that place.
- **History graph**: 24 hourly bars (X = hour, Y = orders heard) for the selected place,
  hover a bar for peak drivers / waiting / bounty / lowest fare.
- **Local history tracker**: while you are online the add-on samples Wuber every 5 seconds
  and stores per-hour, per-place: new customer asks (orders), peak drivers, peak waiting,
  peak bounty riders, lowest fare. Kept 48 hours in `WuberTabletDB.history`, works on a
  level 1 character — no need to be a driver or to have the window open.
- **Driver tracking (Crew tab)**: per driver, persisted across logout/login: uptime, time per
  place, estimated completed summons (verified rank deltas + pending seat cycles, de-duplicated),
  estimated gold (summons x fare at completion; guild-house rides 0) and **Sold** verified
  summons (Wuber verified-summon counter, with logged verified sales and fare). Sort by gold, summons,
  sold, uptime, price, etc. Click a driver row to see a 14-day gold-per-day chart and
  all-time/today details plus the last sale. Full 14-day daily history is saved too.
- **Best spot & hours (Spots tab)**: aggregates orders, drivers, waiting, bounty and fares by
  **hour of day** per location (persisted forever, up to 100 places). Uses **observed Gold/h**
  from tracked drivers' completed rides / tracked time at that place once 30+ min of data exists,
  otherwise estimates gold/hour = demand/hour x fare / drivers. Shows the current best spot, best
  3 hours for the selected place, a 24-hour gold/hour curve, and your own gold tracker (see below).
- **Riders tab (`/wt riders`)**: recommended location right now + per-rider summons/hour,
  gold/hour and **Sold** verified summons (this hour, average per hour online, best hour, last sale
  zone-to-zone), a 12-hour summons-per-hour chart for the selected rider, and a locations
  overview (drivers, asks/h, fare, observed summons/h and gold/h from tracked riders, estimated
  gold/h per driver, best hour). Click a location row to select it in Spots.
- **Customers tab (`/wt customers`)**: live customers from Wuber's driver queue with a status
  column (requested -> accepted -> queued -> invited -> joined -> summoning -> summoned ->
  arrived -> paid). When the trade completes the customer is removed from the live list and
  kept in history with the gold his driver earned (driver payouts summary today + all-time,
  last 60 customers). History is saved in `WuberTabletDB.track.cust`.
- **Your gold tracker**: snapshots your money via `GetMoney()` on `PLAYER_MONEY` and every 60 s —
  current balance, today's net change, hourly closing balances (14 days) and daily high/low
  ranges (30 days). When Wuber's drive log is available, exact lifetime / session / today
  rides and gold from `Wuber.Drive` are shown; a 14-day daily net-change chart is drawn too.

> Note: other drivers' gold and summon counts combine Wuber's broadcast **verified rank** with
> pending seat cycles (fare at completion), de-duplicated; Wuber does not publish other players'
> ledgers. Your own driver numbers from Wuber's drive log are exact.

### 5. Record & replay
- Records every hooked Wuber call with its arguments.
- Replays them **N times**, with configurable delay, optionally **looped**.
- Per-function counters so you can see which Wuber function does the important work.

---

## Installation

1. Drop the `WuberTablet` folder into:
   `World of Warcraft/_forever_/Interface/AddOns/`
2. Make sure `Wuber` is installed as well (optional dependency).
3. Restart the client or type `/reload`.

TOC header:
```
Interface: 16001, 11509, 11507
SavedVariables: WuberTabletDB
SavedVariablesPerCharacter: WuberTabletCharDB
OptionalDeps: Wuber
```

---

## Opening the UI

| How | Action |
| --- | --- |
| Chat | `/wt` (or `/wtablet`, `/wtz`) |
| Minimap | blue **"W"** button — click to open, drag to move around the ring |
| Macro / keybind | put `/wt` in a macro (no `/run` scripts needed) |

The window has eleven tabs: **General · Invite · Spot · Live · Crew · Riders · Verified · Customers · Spots · Wuber · Help**.

---

## Slash commands

```
/wt                    open the window
/wt on | off           master switch
/wt scan               re-scan and hook Wuber
/wt probe              show detected namespaces + top hooked functions
/wt detect             show where Wuber stores YOUR spot
/wt go                 GO NOW: rescan + flush invites + force #1 spot
/wt now                force #1 spot immediately
/wt invite             pull names from all sources into the queue
/wt live               open the Live tab (drivers + places + graph)
/wt crew               open the Crew tab (driver gold/summons/uptime + chart)
/wt riders | recommend open the Riders tab (summons/hour + Sold verified summons + best locations window)
/wt trades [driver]   print verified-sales leaderboard + recent sales (or one driver's last 20)
/wt verified           open the Verified tab (one row per verified summon: time, driver, customer, place, fare, gold)
/wt verifiedprint      print recent verified-summon rows to chat
/wt sim [spot]         open Invite tab + Summon Simulator at a spot
/wt simrun             start / pause the simulator
/wt sim1h              fast-forward 1 simulated hour at the chosen spot
/wt simaggro N         set simulator sniper aggression (0–100)
/wt simcmp             compare crew presets at the current spot
/wt customers | cust   open the Customers tab (live status + paid history)
/wt spots | best       open the Spots tab (best place, best hours, your gold)
/wt places             print top places with orders/competition/demand
/wt drivers            print drivers online grouped by location
/wt record             start / stop recording Wuber calls
/wt play [n]           playback the recording n times
/wt reset              reset this character's profile
```

> Use the `/wt` commands only. Do **not** use `/run WuberTablet...` — Blizzard's
> "dangerous scripts" warning cannot be accepted from add-on code, so `/run` will just
> throw an `ADDON_ACTION_FORBIDDEN` error.

---

## UI tabs

### General

![General tab: addon settings and status](screenshots/general.png)

- Master switch.
- **Wuber hook depth** — how many levels deep to walk Wuber's tables (0–4).
- Toggle call logging and argument storage (needed for bump + replay).
- Buttons: **Scan Wuber now**, **Probe / dump**, **Find my spot**, **Reset profile**.
- Live info: Wuber detected or not, number of namespaces, hooked functions, error count,
  invites, bumps, lists forced #1, replays.

### Invite

![Invite tab: invite controls and summon simulator](screenshots/invite-simulator.png)

- Auto invite on/off, rate per second (1–40), burst per tick (1–20), flush interval (0.02–1.00 s).
- Stop inviting at group size (0 = off).
- Auto-accept incoming invites, auto convert to raid, de-duplicate.
- Source checkboxes: whisper, party, lfg, wuber, friends, guild.
- Buttons: **Rescan names**, **Clear queue**, **GO NOW**.

### Spot

![Spot tab: spot priority controls](screenshots/spot.png)

- Force my spot to #1 in every list Wuber returns.
- Auto-fire select / use / teleport calls.
- Keep-alive bump interval (0.25–15 s).
- Forced priority value (1–999999).
- Editable field-name lists: owner keys, priority keys, refresh label pattern, select label pattern.
- Buttons: **Bump spot now**, **GO NOW (bump + select + #1)**.
- Live counter: bumps, lists re-ordered.

### Live

![Live tab: driver and place tables with order history chart](screenshots/live.png)

- Top line: Wuber loaded or not, drivers online (open/busy), number of places seen, orders heard this hour.
- **DRIVERS ONLINE** table (6 visible rows, scroll with mouse wheel): Driver, Location, St,
  Price (H tag when a WUBER HOUR fare), Q (queue), Up (recorded uptime), Sum (verified rank +
  seat-cycle completions), Gold (summons x fare at completion), Seen. Click headers to sort
  (including gold/summons/uptime).
- **PLACES** table (5 visible rows): Place, Open, Busy, Wait, Ask/h, Bounty, Low, Ord/24h, Status.
  Click headers to sort; click a row to select it for the graph.
- **HISTORY** graph: 24 bars = the last 24 hours of orders for the selected place. Hover for
  details (orders, peak drivers, peak waiting, peak bounty, lowest fare).
- Data is built by the background sampler every 5 seconds while you are online and saved to
  `WuberTabletDB.history` (48 hours kept) and long-term hour-of-day / driver / money data in
  `WuberTabletDB.track`.

### Crew

![Crew tab: tracked drivers and gold-per-day chart](screenshots/crew.png)

- Every driver Wuber has heard, online or offline, with tracked totals: uptime, estimated
  summons, estimated gold, sold verified summons, last location, price, queue and last seen.
- 7 visible rows, scroll with mouse wheel. Click a header to sort by **gold, summons, uptime**,
  name, location, state, price or seen.
- Click a row to select that driver: detail line (all-time + today: gold, summons, uptime, top
  spot) and a **14-day gold-per-day** bar chart; hover a bar for date, gold, summons, uptime
  and place.
- History is saved per driver per day (14 days kept) and survives logout/login.

### Riders

![Riders tab: rider activity and location earnings](screenshots/riders.png)

- Top lines: **BEST SPOT NOW** (est gold/h per driver, drivers, ask/h, fare) and the top rider
  this hour.
- **RIDERS** grid (6 visible rows, sortable): Rider, Location, St, S/h (summons this hour),
  G/h (gold this hour), Avg S/h, Avg G/h, Peak (best hour), Sold (Wuber verified summons).
  Click a row for the driver's last-12-hours summons bar chart, exact paid-customer totals and
  last sale zone/fare/gap.
- **LOCATIONS OVERVIEW** grid: Location, Drv, Ask/h, Fare, Sum/h, Gold/h (observed tracked
  riders), Est g/h/driver and Best hr. The top row is the recommended spot.

### Verified

![Verified tab: timestamped verified summon rows](screenshots/verified.png)

- **VERIFIED SUMMONS** grid (fits tablet height, sortable on every column): When, Driver,
  Customer, Place, Fare, Gold, 1h (same driver's verified summons in the last 60 minutes,
  sortable to rank the busiest summoners right now), # (verified count after the sale). One row
  per increase of a driver's Wuber verified-summon counter (the tooltip's `N verified
  summons`). Top line shows total logged, last 1h, today's rows/gold, all-time gold and driver
  count.
- Customer nickname is known only for your own driver sales; Wuber never broadcasts other
  drivers' customers, so those rows show `-`. Timestamp is when the counter increase was
  sampled (every ~5s).

### Customers

![Customers tab: live customer and completed history panels](screenshots/customers.png)

- **LIVE CUSTOMERS** grid: Customer, Driver, Place, Status, Fare, Paid, Wait. Status updates
  live from Wuber's driver queue; on paid/done trade the row leaves this list.
- **PAID / FINISHED HISTORY** grid: Customer, Driver, Place, Status, Gold, When. Paid entries
  credit the driver's payout total (shown in the top line and on the Riders tab).
- Note: live customers come from Wuber's own driver queue (`W.Drive.customers`) and incoming
  requests (`W.incoming`). Wuber does not broadcast other drivers' customer names, so this
  tracks the customers Wuber shows to your client.

### Spots

![Spots tab: best locations and gold-per-hour charts](screenshots/spots.png)

- **BEST SPOTS** grid (5 visible rows, sortable, click a row to select): Place, Open, Wait,
  Ask/h, Best hr, Best g/h, Gold/h (observed tracked drivers once 30+ min of data exists, else
  demand/hour x fare / open drivers), built from your persisted hour-of-day history plus live
  Wuber data.
- **EST GOLD/HOUR BY TIME OF DAY** chart: 24 bars for the selected place, with the top 3 hours
  listed in the caption.
- **YOUR GOLD**: current money, today's net change, exact Wuber drive-log earnings (lifetime /
  session / today when available), and a 14-day daily net-change bar chart (hover for the
  day's gold range).

### Where the history is saved
World of Warcraft forces SavedVariables into
`World of Warcraft/_forever_/WTF/Account/<ACCOUNT>/SavedVariables/WuberTablet.lua` — an add-on
cannot write into its own AddOns folder. It is written on logout or `/reload` and loaded again
on next login, so all history persists automatically.

### Wuber

![Wuber tab: call recording and replay controls](screenshots/wuber.png)

- Start/stop recording, play x1, play xN, loop toggle.
- Playback delay and count.
- Scrollable list of the most-called hooked functions with a **replay** button per row.

### Help
- Quick reference of every command and how it works.

---

## How it works (for the curious)

```
WuberTablet.lua
├─ Event frame        ADDON_LOADED / PLAYER_LOGIN → Bootstrap, re-scan
├─ Config             per-character profile merged with defaults (WuberTabletDB)
├─ Hook engine        find globals whose name starts with "wuber" / "wb",
│                     wrap every function inside them with a Lua wrapper:
│                       - counts calls, stores last args
│                       - optional recording
│                       - post-processes returned tables → Spot.ProcessReturn()
│                     functions tagged "wubertablet" are skipped
├─ Invite engine      queue + token-bucket rate limiter, sources collectors,
│                     auto-accept via PARTY_INVITE_REQUEST
├─ Spot engine        force priority values, move own entry to index 1,
│                     bump timer re-fires refresh/sync/add calls,
│                     select timer fires select/use/teleport calls
├─ UI                 one window, 5 tabs, minimap button
└─ Slash commands     /wt, /wubertablet, /wt
```

All hooked calls are executed through `pcall`, so a broken Wuber function shows up in the
log instead of breaking the add-on.

---

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| `/wt` does nothing | check the add-on is enabled and not "out of date"; run `/wt probe` |
| "namespaces: NONE FOUND" | Wuber isn't loaded yet — log in with Wuber, then `/wt scan` |
| Spot not moved | increase **hook depth** on General, run `/wt detect` to see field names |
| Error about `ADDON_ACTION_FORBIDDEN` + `SetAllowDangerousScripts` | you executed a `/run` script; use `/wt` commands instead |
| Nothing invited | check the source tick boxes on the Invite tab and the master switch |
| Live tab empty | Wuber must be loaded; open Wuber once, then `/wt live` |
| Graph empty | history builds while online — leave the client running, come back later |
| Drivers not updating | `/reload` then `/wt live`; Wuber has to hear beacons first |
| Crew/Spots empty | leave the client online so the 5 s sampler collects data; `/wt crew`, `/wt spots` |
| Gold chart empty | money snapshots build as you log in / play; `/reload` saves them to WTF |

Useful debug flow:
```
/wt scan      → hooks Wuber
/wt probe     → what got hooked, call counts
/wt detect    → where your spot lives
/wt go        → do the thing
```

Errors from the add-on are caught and shown in the add-on log (and BugSack/BugGrabber if used).

---

## Files

```
WuberTablet/
├─ WuberTablet.toc     addon manifest
├─ WuberTablet.lua     the whole add-on (~3000 lines)
└─ README.md          this file
```

## Notes

- **Wuber function hooks are disabled** (General tab shows the disabled state).
  Wrapping Wuber's own Lua functions taints its secure buttons and leaks taint into
  Blizzard UI (causing `SpellStopCasting` / `SecureHandlers: Wrap frame cannot be used` errors).
  Leave them off for normal use: the Live tab, history, invites and slash commands need no hooks.
  When enabling hooks, only names matching the wrap-label filter (refresh/update/sync/sort/list/
  select/...) are wrapped, and never anything containing secure/button/macro/attribute/frame/listen.

- Profiles are per character (`WuberTabletDB.profiles["name-realm"]`).
- Wuber is only touched through its Lua globals; nothing in Wuber's files is modified.
- Classic Era only in practice — the APIs used are guarded so newer clients won't hard-error.
