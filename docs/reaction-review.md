# Reaction review

Open a recorded project and tap **Review** or **Export → Review before export**.
The check is optional. Reopen it after making changes to see the updated mix.

- **Source playing** measures the time the source runs in the edited timeline, even if
  muted. Pauses, still images and end holds do not count. Removing a pause can join
  two stretches of playback.
- **Your speech** uses the camera mic and recorded voice-overs at their current volumes.
  The review uses caption timing when available and Apple's sound classifier for speech
  estimates. The mic meter shows the loudest quarter-second RMS level across these tracks.
  Use headphones when recording. A mic can pick up the source from the speakers.
- **Music or singing** estimates where these sounds occur in the final mix, including
  sounds you added. The classifier uses overlapping windows and can miss short events.
  A dash means the estimate is unavailable.
- **Mix / source correlation** compares the rendered mix to the source track at the
  same edit times. A value near 1 indicates very similar waveforms. Even small timing
  differences can lower it. Silence or incompatible sample rates can leave it unavailable.
  This comparison uses your own source file and has no access to YouTube's catalog.

The editor renders temporary audio on the device and removes it after the check.
It needs the separate tracks from your project to measure your voice. A flattened
video cannot tell it which person was speaking.

## Act on a timestamp

Tap a suggested stretch to seek there, or its mic button to record a voice-over.
**Lower source while I talk** uses transcribed phrases and the full spans of audible
voice-over clips. **Pause source while I talk** freezes the source and silences its
audio for estimated speech intervals, then resumes from the held frame.
For a replay, tap the video strip at the point where you want to jump back and
choose **Replay 3s**. Both timing edits keep the camera running and can push later
source footage past the end of the take. Check the ending and use Undo if needed.

## Separate a performance on your Mac

Install uv and FFmpeg. From the repository root, supply the original source video
and a new destination directory.

```sh
tools/separate-source "$HOME/Downloads/performance.mp4" "$HOME/Downloads/performance-tracks"
```

The first run downloads Python packages and Demucs model weights. The audio stays on
the Mac. Copy both WAVs to Files on your iPhone. Choose **Audio → Import vocals and
backing**, select both files together, and identify **vocals.wav** when prompted.
The files must start with the source and match its duration within 0.25 seconds.

The editor starts with vocals up and backing muted. **Video** controls both tracks.
Your mic stays independent. Switch off **Use separated tracks** to restore the original
soundtrack. The two tracks follow source cuts, speed changes and pauses. Separation can
leave some sound from the other track. Listen to the result before exporting.

## Optional online services

Configure your own keys under **Settings → AI services**. Each action asks before
sending audio and may charge your account.

- **Audio → Separate vocals and backing** sends the entire source audio to
  [Demucs on fal.ai](https://fal.ai/models/fal-ai/demucs/api). The mobile upload
  is limited to 8 MB of extracted AAC. Use the local workflow for larger files.
- **Check music** in Review or Publish sends up to eight samples of up to ten seconds
  to [ACRCloud](https://docs.acrcloud.com/reference/identification-api/identification-api).
  Samples cover up to 80 seconds continuously. Longer edits have gaps. The times
  mark sample starts. When the project returns [humming matches](https://docs.acrcloud.com/reference/identification-api/metadata/humming),
  the first candidate is shown separately as a possible melody. In Review, tap a
  result to seek to that sample. Stop prevents further requests after the current one.

A match or a lack of matches cannot establish permission or predict a Content ID
claim. An isolated vocal can still contain the song. Commentary prompts are editing
suggestions and do not guarantee monetization.

## Whistle Studio

Open a recorded reaction in the editor and tap **Whistle**. The first scan runs on
the iPhone. For best results use headphones so the camera microphone captures
your performance cleanly. The scan uses the camera recording before edits and
voice cleanup. It cannot separate your whistle from music already on that mic.

1. Check the gold pitch traces and uncheck mistakes. The detector measures one
   pitch every 40 ms using YIN and looks for sustained, nearly pure tones from
   600 to 4,000 Hz. Apple's whistling classifier helps when available. A flute
   or synth can trigger it. Quiet, short or low whistles can be missed.
2. Choose **Natural** for the unprocessed tone or **Clear** for a gentle boost.
   **Studio** and **Concert** add progressively more echo. **Solo** brings the
   whistle forward and silences the backing through each selected phrase.
   Enhancing a detected phrase generates a separate mic file for the entire
   recording. The original stays available. Voice cleanup and enhancement
   take turns on the mic.
3. Adjust backing volume during the selected phrases. It starts at 50%.
   At 100% whistle ducking is off. This applies to the source and extra sounds
   with ducking enabled. If speech overlaps, the lower volume wins.
4. Tap **Apply to edit** and listen. Tapping a phrase time applies the settings
   and jumps to the phrase. Amber marks on the timeline follow cuts. To mark
   a missed note, position the playhead and open **Whistle** again. A manual
   marker lowers the backing for up to two seconds without adding a pitch effect.

**Review** estimates whistling from the mic and voice-over mix until you apply
a scan. After that it uses your selected camera markers, including manual ones.
Marked whistle time is counted separately from estimated speech. When the mix
is substantially louder than the mic, Review may suggest pausing the source for
four seconds. This changes source timing and can shorten the ending. Other added
sounds can still play. Use **Export markers as CSV** to share times in seconds
on the edited timeline. The file includes speech, whistles, music and whistle
time with the source paused or muted.

This is an editing aid. [YouTube's upload checks](https://support.google.com/youtube/answer/57407)
and [reused content review](https://support.google.com/youtube/answer/1311392)
are separate processes. A whistle or a lower backing level cannot guarantee
clearance or eligibility.
