# My Feed

A calm, personal dashboard for the YouTube channels and RSS feeds **you** choose.
Newest first. No algorithm, no recommendations, no accounts, no server.

- Videos play inside the page (privacy-friendly `youtube-nocookie` player, suggestions limited to the same channel), so you never land on YouTube's home page or sidebar.
- Articles from any RSS/Atom feed show up in a "Reading" section.
- Items you've watched or read fade out; one toggle hides them.
- It's one static HTML page, rebuilt automatically every day by GitHub and hosted free on GitHub Pages. Open the link on your phone or laptop.

> **Ads:** the embedded player can still show YouTube ads. Use a blocker such as uBlock Origin (Firefox, including Firefox for Android) or YouTube Premium.

## Set up your own (about 10 minutes)

1. Click **Use this template** at the top of this repo, then **Create a new repository**.
   - A *public* repo gets free GitHub Pages hosting. Anyone with the link can see your page and therefore your source list.
2. Edit **`feeds.json`** in your new repo (pencil icon on GitHub is fine):
   ```json
   { "name": "Channel Name", "group": "Science", "type": "youtube", "handle": "@theirhandle" }
   { "name": "Some Blog",    "group": "Tech",    "type": "rss",     "url": "https://example.com/feed.xml" }
   ```
   `group` is the filter tab the item appears under.
3. In your repo go to **Settings → Pages**, and under *Source* choose **GitHub Actions**.
4. Go to the **Actions** tab, pick **Refresh and publish dashboard**, and click **Run workflow**.
5. When it finishes, your link appears under Settings → Pages. Bookmark it or set it as your phone's home page.

It then rebuilds daily and whenever you change `feeds.json`. To change the time, edit the `cron` line in `.github/workflows/refresh.yml` (it is in UTC).

### Meant to stop (set a stop time)
Tap **Set a stop time** at the top and pick a number of minutes, or a clock time. While it runs:
- Videos that **could not finish before the stop time are hidden**, and more drop away as time passes. Each video shows its length. A video whose length isn't known yet stays visible, marked **?**.
- Lengths: YouTube won't let cloud servers (like GitHub's) read video lengths, so the page measures any missing ones **in your own browser** with YouTube's official embedded-player API (one hidden, paused player at a time, a few seconds on first visit) and remembers them on that device. If you build locally on your own PC, lengths are filled in by the build instead.
- When a video ends, the player closes and **nothing else starts**. Nothing is queued.
- At the stop time you get a calm **Time's up** screen.

This is self-discipline, not a lock: it runs in the page, so you can end it or reload. It works well as a promise you set up before you start, in the spirit of [ClockwiseTV](https://www.clockwisetv.com/our-approach).

### Watch later and ignore
- The **clock** on a card saves it to **Watch later** (button in the top bar). It leaves the front page but stays there until you watch it to the end or remove it, even after it has dropped out of the recent feed. The stop time also filters this list, so it's a good place to pick something that fits.
- The **x** ignores an item for good.
- Both are stored in your browser only, so they are per device.

### Filter rules
Open **Edit sources**, then the gear on a source (or the settings below the list):
- **Shorts**: hide them everywhere, then set individual channels to **allow** (for a channel that only posts Shorts, say) or the reverse. Each source can follow the default, hide, or allow. When the build can ask YouTube directly it is exact. On GitHub's servers YouTube refuses that question, so Shorts are caught by a `#shorts` tag in the title, or by a length of a minute or less once your browser has measured it. A Short of one to three minutes without the tag can slip through.
- **Only keep** items containing certain words, or **block** items containing words. Words match titles (and summaries for articles) ignoring case, and `/regex/` works too.
- Sources that go quiet, return nothing, or lose everything to your rules show a notice at the top of the page.

### Importing and exporting sources
In **Edit sources**, **Import** accepts an **OPML** file (the standard export from nearly every feed reader) or a YouTube **subscriptions.csv** from [Google Takeout](https://takeout.google.com) (choose YouTube > subscriptions). Duplicates are skipped. **Export OPML** gives you a file to take elsewhere. Large imports make the daily build slower, since each video's length and Shorts status is looked up once and then cached.

### Reading the page
- **Newest from each source** sits at the top: the newest item you haven't seen or ignored from *every* source, so a channel that posts rarely is never crowded out by one that posts daily.
- Opening or playing an item marks it seen (it fades; tick *hide watched/read* to remove it). The **x** on a card ignores it for good; tick *show ignored* to review or restore (the arrow button) ignored items. A source you've fully caught up on is listed under "Caught up".
- Every item has a **share** action. On a phone it opens the native share sheet, so you can send the link straight to another app, for example a language-learning app's importer (LingQ's mobile apps add themselves to the share sheet). On a desktop browser without sharing support it says **copy link** instead.

### Tips
- `maxPerSource`, `maxAgeDays` and `minPerSource` in `feeds.json` control how much history appears. Every source always keeps its newest `minPerSource` items even if they are older than `maxAgeDays`.
- `staleDays` (default 120) sets how long a source can be silent before the page flags it. `"durations": false` skips video-length lookups (the stop-time filter then can't judge videos).
- Non-English feeds (Korean, Japanese, etc.) work; the build honours each feed's own text encoding.
- If a YouTube handle won't resolve, put the channel's ID in the entry instead: `"channelId": "UC..."`.
- If a source can't be fetched, the page shows a small notice and carries on with the rest.

## Run it locally (Windows)

```powershell
powershell -ExecutionPolicy Bypass -File build.ps1 -Open
```

Writes `dashboard.html` next to the script. Requires only Windows PowerShell 5.1 (built in).

## How it works
`build.ps1` reads `feeds.json`, fetches each feed (YouTube channels have public RSS feeds), and fills `template.html` with the results. Watched/read state lives in your browser's local storage and never leaves your device.
