# To do

- **Speaker identification: rebuild it, with an interface.** In order, each step feeding the next:
  1. ~~**Model**~~: done. Benchmarked against ReDimNet b2/b5 and ResNet293-LM on LibriSpeech and the AMI meetings
     through call-quality Opus: none beats the current WeSpeaker ResNet34-LM on real meetings. Kept; prints are
     labelled by model.
  2. ~~**Database**~~: done. People → voices → clips; the app's in Application Support, `transcribe`'s in
     ~/.transcribe. That old file still holds the earlier layout's tables beside the new ones; delete it to start clean.
  3. **Clip collector:** mostly done. A clip is 5–15 s of one person talking alone, as the segmentation model hears
     it, without a pause over 0.5 s, its print clearly that person's once the call is over; a new person is saved only
     with a clip. Missing:
     - keep the 20 clips spread across calls, not just the 20 longest (clips record which call they came from);
     - re-print everyone's clips when the model changes (each clip has its print now, saved from the call; clips kept
       before that have none, and are never flagged).
  4. **Identifier:** who talks when is done (segmentation model, regrouped when the call ends, transcript rewritten).
     Recognizing someone now needs their clips to agree with their voice (one voice drifted to someone else's,
     2026-11-24). Missing: recognize people by their clips alone, not the running average of each voice's
     prints, whose old weight is capped at 100 so one long call outweighs the rest; save who spoke when,
     per recording, next to the transcript (spans, person, a waveform sketch), for the timeline. Calendar attendees may
     narrow candidates, never decide alone (they're offered as names in the transcript window now).
  5. **People window:** mostly done (list, play a person or a clip, rename, merge with a % and a warning, forget,
     flag, remove or move a clip that sounds like someone else, to them or a new person, drop a recording to learn its
     voices). Missing:
     - confirm renaming saves (now saved as it's typed; untested by hand).
  6. **Timeline:** each channel's waveform with color-coded blocks per person, like iMovie's tracks; click to play,
     reassign a block to fix it, which also makes it a sure clip of that person. The transcript window reassigns lines
     now (by hand, or by voice from a few marked), but only in the text: it doesn't teach People yet.

- **Voice math in one place:** `SpeakerIdentifier+Remembering` and `SpeakerDatabase` each do it their own way. The
  weighted average of two prints is in both `blend` (called from `save()`, the old weight capped at
  `rememberedPrints`) and `foldVoices` (uncapped); "who is nearest, within a cutoff" is in `recognize()`, `unify()`
  and `owner(of:)`; and the cutoffs are split across both (`sameVoice` 0.38, `soundAlike`, `clipLimit` in
  `SpeakerIdentifier`, `samePerson` 0.35 in `SpeakerDatabase`), which let recognizing drift looser than merging. Move
  them into one type both call; keep the cap and the per-caller rules as parameters.

- **CPU and memory:** identifying speakers costs about 2.2% of a core live, both channels, and 200 MB, on top of
  transcribing; aim for under 1%. Nearly all of it is the segmentation model's LSTMs on the CPU (they don't run on the
  Neural Engine; voice prints do). Levers, each to benchmark: the model in 16 bits (about 30% less CPU, 0.3% of frames
  change), or no identification on your microphone (half; see above).

- **⌘P with the menu open:** `HiddenPeopleItem` is an AppKit workaround to keep the item hidden, and untested. Replace
  it with a visible "People… ⌘P" menu item, or confirm it works.

- **Dead code:** `ClipCutter.swift` and `ClipCutterTests.swift`, unused since clips come from the segmentation model;
  delete them (`git rm`).

- **Echo canceller warm-up** (`EchoCanceller.warmUp`, `Recorder.pendingWarmUp`, `SpeexStage.warmUpNoiseSuppressor`):
  it still runs, on the few milliseconds the captures deliver before `startRecording()`, looping those frames for 2 s
  to teach the noise suppressor the hiss. Without it, `SpeexStage` says, every recording starts with about 2 s of hiss
  fading out. Listen to the first seconds of a recording with and without it before removing it.

- **People saved before today** count their prints at 1.5 s each (a print is 5 s now, so the People window overstates
  how long they were heard), keep separate voices from earlier merges until merged again, and have clips without
  prints, which are never flagged. Forget them, or clear the databases, and let recordings learn them again.

- **`transcribe` on a file it can't open** says "The operation couldn't be completed (com.apple.coreaudio.avfaudio
  error 2003334207)"; say that the file doesn't exist, or isn't audio.

- **Release candidate from next/release:** written, untested. `candidate.yml`, run by `integration.yml` once the tests
  pass on a push to next/release, replaces the one prerelease tagged `rc-next-release` (never Latest) with that run's
  tarball and app. Check it on the first push: the old candidate and its tag go, the new one carries
  `VERSION-dev<commit>`. Not for other branches (yet).

- **Recording tests off this Mac's audio:** `RecordingTests` change the Mac itself: the default input, output and
  alert devices, fake microphones every app sees, BlackHole devices, and a tap of every process. So they take over
  the output device while they run, pull AirPods over from a phone (macOS makes them the system input mid-test), and
  only one run at a time can go per Mac: two would restore each other's defaults, delete each other's fake mics
  (`removeFakeMicrophones()` removes every `audiolab-*`), and hear each other's clicks in the same BlackHole devices
  and the tap. Run them in a macOS VM instead (Tart, or UTM: its own Core Audio, no Bluetooth), one per run to run
  them in parallel, as GitHub's machines already are; maybe `scripts/ci-runner` in one. Meanwhile, touch less here:
  the tests naming their mic with `--mic` need no default input, and the echo test's `setDefaultInput` is redundant
  now; try leaving the output alone (the tap takes every process wherever it plays, but may follow the default
  output's clock); only the switching tests (`switch`, `switch-slow`, `flapping`) need the system input changed.
  Running several on one Mac would also need each run's own loopback devices and a tap of only its processes, which
  no longer tests the global tap.

- **Updates from the About page:** a "Check for updates" button showing the latest release and the release candidate
  (GitHub's API, no token: the repo is public), each with Install when its version differs from the running one, so
  going back from the candidate to Latest works too. Install downloads the zip, checks it against its `.sha256`, unpacks
  it with `ditto`, re-signs it with "TotalRecall Local" if the keychain has it (same identifier,
  `local.totalrecall.app`, so macOS keeps the microphone and screen recording permissions; ad hoc otherwise, and macOS
  asks again), then quits while a detached script swaps the bundle and reopens it. The app only, not the tools in
  ~/.local/bin. The first signing asks to use the key: Always Allow.

- **Quiet microphone in the 2026-11-13 recording** (−50 dB, the speakers bleeding into it 70 ms late): record a minute
  with `TOTALRECALL_RAW=1` in the same setup to tell the setup from the echo canceller's processing.

- **[maybe] Keep the system audio in stereo:** the tap is stereo (`stereoGlobalTapButExcludeProcesses`), but
  `SystemAudioCapture` mixes it to mono so it fits the left channel, the microphone in the right. Explore keeping
  both: one track as it was heard (system in stereo, microphone in the middle), the default when played, plus the
  microphone and the system each alone, as tracks of one .m4a/.mov/.mkv (`AVAssetWriter`, one input each) or files
  beside the recording. Not as 3–4 channels of one track: players take them for center or surround speakers, AAC
  needs a layout and MP3 has two at most. Call apps mostly send mono voice, so it pays off for music and video.
  `Transcription` reads two or more channels as system left, microphone right; it would pick the tracks instead.
