# Reaction Studio for Mac

The publishing queue requires macOS 14 or newer.

## Publishing queue

Open **Publishing queue** from the Mac home screen. The queue reads numbered final
packages in `~/Documents/Ejeh Daily branding/04 Ready to Post` and checks them
against `videos.csv` in the parent folder. Allow Documents access if macOS asks.
The local catalog reader requires Python 3.9 or newer from Homebrew or the Xcode
command line tools. Files stay in the workspace. Refresh scans the folder immediately.
The ready list also refreshes every 20 seconds while visible.

Save a portrait JPEG named `video_cover.jpg` beside `video.mp4` in each numbered
folder. Aim for 1080 × 1920 and keep it at or below 2,000,000 bytes. **Custom cover**
identifies packages with a readable image. Click the cover during review to enlarge
it. Older videos keep a frame preview. The queue flags unreadable JPEGs and uses a
frame for those too.

Review shows which selected destinations will receive each JPEG. Instagram fetches
it from a temporary public link. Facebook and YouTube receive it after the video
upload. X receives a preview request before posting, which can use extra API credits.
TikTok stays manual. [Cover delivery](social-publishing.md#custom-video-covers)
explains the platform limits and the **Custom video covers** dashboard switch.

The queue checks the reviewed image before sending. If it changes, restore the
original or cancel the unsent entry and review it again. Older schedules keep their
original attachments. For a failed Facebook or YouTube cover, open **Published**,
expand the post and choose **Retry cover**. This sends the verified JPEG to the
original video ID, even after archiving. It leaves the video and its views in place.

1. Preview a video from its thumbnail. Select one or more videos or use **Select all**.
2. Choose **Review & publish** for immediate posting or **Schedule** for timed posting.
   Pick an existing YouTube, Instagram, Facebook or X account for each platform you
   want. The catalog holds one link per platform. TikTok stays manual.
3. Check the title, description, website link, YouTube visibility and post count.
   If a package has platform captions, review the text for each selected account.
   Otherwise the selected accounts share one caption.
4. For schedules, choose a start date and enter **Daily times** in local 24-hour
   time. The app assigns these times in video number order, skipping past times.
   Click the date or time beside any video to change it independently. Custom
   choices stay fixed when you change the start date or daily times. Use the
   undo arrow beside a video or **Reset all to daily times** to restore defaults.
   Open **Calendar** during review to see drafts alongside scheduled videos.
   Choose a day and click **Edit** on any draft, then **Apply**. You can return
   to **Videos** without losing your edits.
5. Leave **Archive after posting** off to keep the package in place. Turning it on
   moves the complete folder to `05 Archive/Published` once every selected destination
   has confirmed publication. **Show in Finder** opens the video for manual TikTok use.
6. Confirm with **Publish now** or **Schedule**. Scanning and selecting videos cannot
   publish anything. The queue processes one video at a time, with up to two uploads
   in parallel. Selected accounts are checked again before sending.

Each video in one batch needs a different minute. When a different batch has
already booked that minute, review the overlap and choose **Change times** or
**Schedule anyway**. Uploads run one video at a time, so a second video may
start late. Allowing an overlap does not bypass duplicate video checks.

Open **Calendar** from the queue toolbar to see saved schedules. To change an
unsent entry, cancel its upload under **In queue** and schedule it again.

Schedules are local. Keep Reaction Studio open and the Mac awake and online.
A scheduled job more than 15 minutes late goes to **Needs review**. Previously
confirmed posts are skipped. If a response is lost, check the destination before
enabling a retry. For a processed Instagram upload, use **Check status** and
**Finish Reel**. If saving the results failed, **Save results again** updates
the catalog without sending a confirmed post again. Publication IDs stay in
app history even when the platform returns no public link.

The queue preserves earlier rows, signatures, source links and TikTok status.
It updates the master CSV and package metadata together. Keep the MP4, captions
and metadata intact while queued. If a check fails, resolve the file mismatch
before retrying. The **Published** tab shows the posts and their available links.

## Admin switches

Open **/admin → App features → Mac publishing queue** on the configured backend.
All four switches default to on. The individual platform switches under **Posting**
also apply.

| Switch | What happens when you turn it off |
| --- | --- |
| Publishing queue | Hides the queue on the home screen and pauses queue uploads. Open an entry in **Publishing history** to cancel a pending upload. |
| Scheduled publishing | Pauses timed posts and hides **Schedule**. Immediate publishing stays available. |
| Calendar view | Hides both calendar views. You can still set a date and time beside each video. |
| Archive after posting | Hides the archive option and keeps completed packages in **04 Ready to Post**, including previously scheduled packages. |

Reaction Studio refreshes the switches at startup, when it returns to the
foreground and before processing due jobs. If the backend is unavailable, it
uses the last settings it received. An upload already in progress can finish.
When posting resumes, jobs over 15 minutes late go to **Needs review**.

## Publication history and retries

Keep the app open while uploading. At most two destinations upload concurrently.
When uploads finish, click **Home** in the results to return directly to your projects.
**Close** returns to the previous screen. The video preview also has a **Home**
button beside the title, and the back arrow takes you to the editor.
The history button on the home screen opens saved batches and delivery statuses.
Successful destinations are not automatically uploaded again. An interrupted request
may be marked **unknown** because the platform could have accepted it before the
connection failed. Use status checking where supported, and inspect the destination
before explicitly allowing a retry. TikTok inbox drafts require finishing the post
in TikTok. They appear as drafts in history.

YouTube Shorts can show a temporary frame while YouTube processes the video. Reaction
Studio waits for processing before sending your saved cover. Use **Publishing history**
and select the post to **Retry cover** or **Apply saved cover**. Check the preview
before confirming. Only the thumbnail changes. When you reopen an export, the app
looks for that export's own cover, including matching `_cover.jpg` files from older versions.

Publication metadata stays in Application Support. Tokens remain in Keychain.
This version does not continue uploading after quitting and does not synchronize
projects between Mac and iPhone. The analytics dashboard still shows its existing
single-account view per service.

## Developer checks

Run these checks from `app/`.

```sh
flutter analyze
flutter test
python3 -B -m unittest discover -s test -p 'test_*.py'
flutter test integration_test/macos_composer_test.dart -d macos
flutter build macos --release
flutter build ios --simulator --debug --no-codesign
```

The native integration test uses `/opt/homebrew/bin/ffmpeg` to generate silent
color fixtures and checks native export and frame geometry. Run backend tests
from `server/` using its existing Python environment.

### Development app identity

Debug builds are named **Reaction Studio Dev** with bundle ID
`com.round24.reactionStudio.dev`. Release builds retain **Reaction Studio** and
`com.round24.reactionStudio`. This keeps Finder/Launch Services from confusing the
installed app with integration-test builds, which can show a blank test window
when opened outside the test runner. Open `/Applications/Reaction Studio.app` for
normal use. Development preferences and project storage are separate.

### Keep Keychain access across local Mac releases

Copy `app/macos/Runner/Configs/Signing.xcconfig.example` to `Signing.xcconfig`
beside it and replace `YOUR_TEAM_ID` with your Apple development team ID. The
local file is ignored by Git. Use the same team and bundle ID for future releases.
Without this file, local builds use ad-hoc signing and macOS can prompt after
each rebuild.

After building, run the following from `app/` to check the signature before installing.
Look for the app identifier and Apple certificate in the designated requirement.
A requirement tied to a specific `cdhash` changes when the app is rebuilt.

```sh
codesign --display -r- --verbose=2 "build/macos/Build/Products/Release/Reaction Studio.app"
```

On the first launch with the new signature, macOS may ask about several saved
items named `flutter_secure_storage_service`. For each prompt from **Reaction
Studio**, choose **Always Allow** to remember access to that item. **Allow**
grants access once. Keep the login Keychain enabled.
