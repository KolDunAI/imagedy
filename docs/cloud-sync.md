# Project sync through Google Drive

Code: `lib/cloud/`, made after BlueSketchy's `app/lib/cloud/`. Projects lie in the "Multiedy" folder of the user's Drive, one file per project: `<folder name>.multiedy`, a ZIP of the project folder. The sync runs at start, on return to the app, once a minute and after every save.

| File | What it does |
| --- | --- |
| `cloud_sync.dart` | Who has changed; what to download, upload or split |
| `project_pack.dart` | Folder to file and back; signature of the content (no save time, no preview) |
| `google_drive.dart`, `google_auth.dart` | Drive API v3 and the sign-in |
| `cloud_dialog.dart` | Button on the project list, dialog |
| `android/.../GoogleSignIn.kt` | Sign-in on Android through Google Play services |

## Rules

- Edits are never overwritten. Edited on two devices: the project keeps the version from the cloud, the one from here becomes a separate project.
- Opened and closed without edits is not a change.
- The folder of an open project is not replaced (`ProjectLibrary.hold` / `release`, always before reading it). A message offers to update.
- A project is deleted in the cloud **only after Delete in the app** (`deleted` in `projects/.cloud.json`). A project that is just missing here (fresh install, lost data) is downloaded again.
- A deletion reaches the other devices, but an edit matters more. The file stays 30 days in the bin of the Drive and the folder 30 days in `projects/.trash` on the other devices.
- The whole folder gone from the Drive: projects are uploaded again.
- Everything that writes, packs or replaces a project folder goes through `ProjectLibrary.exclusive`.

## Google setup (once)

The app asks only for `drive.file`: it sees only files made by clients of its own Google Cloud project. Android and desktop clients must be in the same project, or the devices do not see each other's files. BlueSketchy's project is used.

1. Client of type Android: package `com.multiedy.multiedy` and the SHA-1 of the key that signs the APK. An APK built on another computer has another key and needs one more client.
2. Client of type Desktop app: its JSON is picked once in the app on a computer, or built in with `--dart-define=GOOGLE_CLIENT_ID=… --dart-define=GOOGLE_CLIENT_SECRET=…`. Never commit it: the repository is public.
3. The Google Drive API is on and the app is published ("In production"): in Testing the sign-in expires every 7 days.
