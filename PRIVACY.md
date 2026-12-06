# Privacy Policy for AniTube

**Effective Date:** December 6, 2026  
**Repository:** https://github.com/conbott/AniTube

AniTube is an open-source, client-side media application for Windows and Android. Your privacy is central to how AniTube is built.

---

## 1. No Developer Backend, Tracking, or Analytics

- AniTube does **not** operate a central developer server, telemetry pipeline, crash-reporting service, or third-party analytics/advertising SDK.
- We do **not** collect, sell, rent, or share your personal information or viewing/reading habits with anyone.

---

## 2. Local On-Device Storage

By default, all application data is stored **locally on your device**:
- User preferences (theme, font scale, playback settings, DNS-over-HTTPS toggle)
- Bookmarks, watch history, read history, and offline downloads
- Optional local folder backup snapshots (e.g., `%LOCALAPPDATA%\AniTube\anitube_cloud_sync_v1.json` or a user-selected folder)

---

## 3. Optional Third-Party Sync & OAuth

AniTube only connects to external account services when **you explicitly choose** to sign in:

- **Google Account / Google Drive (`appDataFolder`):** Used solely to back up and restore your AniTube bookmarks, watch/read history, and preferences inside your own private Google Drive application data folder (`drive.appdata`, `userinfo.email`, `userinfo.profile`). AniTube cannot access any other files in your Google Drive.
- **AniList & MyAnimeList (MAL):** Used solely for user-initiated two-way watchlist and episode/chapter progress synchronization.
- **Appwrite (Optional Self-Hosted / Custom Project):** Used only if you configure your own Appwrite project credentials for cloud backup.

OAuth tokens are stored locally on your device solely to maintain your requested sync session.

---

## 4. Network Requests to Public Content & Metadata APIs

When you browse, search, stream, or read, AniTube sends direct requests from your device to public third-party metadata, subtitle, DNS-over-HTTPS (`1.1.1.1` / `cloudflare-dns.com` when enabled), and content providers. Those requests are subject to the respective third-party services' privacy policies.

---

## 5. How to Revoke Access or Delete Your Data

- **Disconnect Accounts in AniTube:** Open **Settings** in AniTube and sign out of Google, AniList, MyAnimeList, or Appwrite to remove stored session tokens from your device.
- **Revoke Google OAuth Access:** Visit your [Google Account Third-Party Access](https://myaccount.google.com/permissions) page and remove **AniTube**.
- **Revoke AniList / MAL Access:** Remove the authorized application from your AniList or MyAnimeList account settings.
- **Clear Local Data:** Clear the app's storage/data on Android, or delete `%LOCALAPPDATA%\AniTube\` (and any custom sync folder snapshot) on Windows.

---

## 6. Contact

For privacy questions or issues, please open an issue on the [AniTube GitHub repository](https://github.com/conbott/AniTube/issues).
