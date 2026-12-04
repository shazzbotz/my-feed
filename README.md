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

### Reading the page
- **Newest from each source** sits at the top: the newest item you haven't seen or ignored from *every* source, so a channel that posts rarely is never crowded out by one that posts daily.
- Opening or playing an item marks it seen (it fades; tick *hide watched/read* to remove it). The **x** on a card ignores it for good; tick *show ignored* to review or restore (the arrow button) ignored items. A source you've fully caught up on is listed under "Caught up".
- Seen and ignored state is stored in your browser only, so it is per device.
- Every item has a **share** action. On a phone it opens the native share sheet, so you can send the link straight to another app, for example a language-learning app's importer (LingQ's mobile apps add themselves to the share sheet). On a desktop browser without sharing support it says **copy link** instead.

### Tips
- `maxPerSource`, `maxAgeDays` and `minPerSource` in `feeds.json` control how much history appears. Every source always keeps its newest `minPerSource` items even if they are older than `maxAgeDays`.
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
