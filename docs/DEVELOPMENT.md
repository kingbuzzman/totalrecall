# Developing totalrecall

## Build from source

Needs macOS 26 or later and the Xcode Command Line Tools (`xcode-select --install`).

```sh
make              # builds build/bin/totalrecall and build/bin/transcribe
make install      # copies both into ~/.local/bin (override with PREFIX=/some/dir)
make build-app    # builds build/TotalRecall.app, the menu bar app; needs Xcode, for actool
make install-app  # copies it into ~/Applications (override with APP_DIR=/some/dir)
make build        # builds everything: both tools and the app
```

`make lint` runs two linters, which split the work: **swift-format** owns the layout (`make format` rewrites the code
to it, as configured in `.swift-format`), and **SwiftLint** checks what it does not: complexity and length, likely bugs,
and Swift that has a clearer or faster idiom, as configured in `.swiftlint.yml`, which turns its layout rules off
(`Tests/.swiftlint.yml` raises only the length limits, for test suites). SwiftLint is downloaded into `build/` the
first time, its release binary pinned by version and checksum. Speaker identification is let off its size rules,
declaration by declaration, until it is cleaned up (see `TODO.md`).

`make build-app` compiles the app's icons, `Resources/AppIcon.icon` (made with Icon Composer) and the menu bar icons
in `Resources/Assets.xcassets`, with `actool`, which comes with Xcode, not the Command Line Tools. The app is signed
like the tools, as `local.totalrecall.app`, so macOS keeps its permissions across rebuilds.

The tools are a Swift package (`Package.swift`) built through `make`, which first downloads and compiles
[speexdsp](https://speex.org/) (echo cancellation) for the package to link into totalrecall, so the binary needs nothing
installed, and embeds each tool's `Info.plist` with the version from `VERSION` as `<VERSION>-dev<commit>.YYYYMMDD.HHMMSS`,
the commit it was built from and the local time of the build, which may hold changes not committed yet; a CI build
reports `<VERSION>-dev<commit>`, that commit as it is, and only a release build (`make FINAL=1`) reports `VERSION` as is.
Recordings and speakers' clips say which version made them, in their metadata. Make sure `~/.local/bin` is on your `PATH`. Everything a build makes goes in `build/`, which `make
clean` deletes.

`make` also builds the speaker models `transcribe --identify-speakers` uses into `transcribe`: each Core ML package's
model and weights, a section of its binary each, which Core ML loads from memory, so the tool is still a single file and
writes nothing to disk. `Models/SpeakerEmbedding.mlpackage` is WeSpeaker's ResNet34-LM (CC BY 4.0), which tells voices
apart, converted from its ONNX export by `scripts/convert-speaker-model.py`; `Models/SpeakerSegmentation.mlpackage` is
pyannote's segmentation-3.0 (MIT), which finds who talks when, rebuilt from its ONNX export's weights by
`scripts/convert-segmentation-model.py`. Both scripts check the conversion against the original; only rerun one to
change its model (`uv run scripts/convert-speaker-model.py`). `transcribe`'s unit tests load the packages from
`Models/` instead.

`make` signs both tools with the code-signing certificate `TotalRecall Local` from your keychain, so macOS keeps their
microphone and speech permissions across rebuilds. Create it once in Keychain Access: Certificate Assistant → Create a
Certificate, named `TotalRecall Local`, Identity Type Self-Signed Root, Certificate Type Code Signing. Use another
certificate with `CODESIGN_IDENTITY="Apple Development: …"`, or none with `CODESIGN_IDENTITY=`; CI builds are not
signed.

## How it works

`totalrecall` uses Core Audio process taps to capture system audio directly, so there is no driver, no audio
rerouting, and nothing to reconfigure.

- **Channels.** Your mic goes on the left channel, system audio on the right. `--no-speaker-isolation` mixes both into
  both channels instead.
- **Echo cancellation.** Without headphones the mic also hears the other participants through the speakers. Because
  totalrecall has the exact system audio, it uses it as the reference for a speexdsp acoustic echo canceller and strips
  that audio back out of your mic channel. In testing on MacBook Pro speakers this lowered the echo by ~13–15 dB; it
  reduces the "everyone twice" effect a lot but does not remove it completely.
- **Device switching.** The mic tracks the macOS system input. Switching is make-before-break: the old mic keeps
  recording until the new one delivers real audio, which hides the ~2 s AirPods need to switch Bluetooth into their
  call profile. If a capture stops delivering audio it is rebuilt, and any gap is filled with silence so the two
  channels stay in sync.
- **Crash safety and quick saving.** While recording it writes raw audio to `<output>.partial.caf`, which a crash
  leaves readable. At the same time `LiveEncoder` converts the audio into the requested format, into
  `<name>.encoding.<ext>`, on a queue of its own, with AVFoundation or, for `.mp3`, an ffmpeg fed on its stdin. So on
  Ctrl-C saving only finishes that file and renames it. If converting fails, or falls more than 2 minutes behind,
  the partial recording is converted instead, as before. `.caf` needs no conversion.
- **Start of recording.** Recording starts the moment the captures run, not after the microphone's first sound: a
  capture that delivers later, as AirPods do while they switch, starts with silence. The noise suppression goes on
  learning the room as it records. The counter starts at that moment and the file covers exactly the time it shows.
- **System audio permission.** Apple offers no public way to check or request it (without it, recordings silently get
  no system audio), so `totalrecall` uses macOS's undocumented TCC functions for it; see
  `Sources/TotalRecall/Devices/SystemAudioPermission.swift`. If a macOS update removes them, `totalrecall` records
  without the check.

## Code layout

`make` builds two binaries from `Sources/`, plus the code they share. The recorder and the transcriber are libraries,
each with a small command-line target on top, so the menu bar app runs both in its own process:

| Folder | Contents |
| --- | --- |
| `TotalRecall/` | The recorder library (layout below), and `totalrecall`'s `Info.plist` |
| `TotalRecallCommand/` | `totalrecall`'s entry point: the command-line tool (`runCommandLine` in `TotalRecall/App/`) on the Mac's audio |
| `Transcribe/` | The transcriber library: `CommandLine/` (arguments and the tool), `Transcription/` (what the tool and the app share: audio sources, one recognizer per speaker, the echo filter, the transcript printer), and `Speakers/` (telling people apart by voice, and the database of those remembered) |
| `TranscribeCommand/` | `transcribe`'s entry point |
| `TotalRecallApp/` | The menu bar app: `Model/` (`AppModel`, notifications, today's meetings from Calendar.app through EventKit), `Menu/`, `Transcript/`, `Settings/` and `Windows/` |
| `AppEngine/` | What the app records and transcribes with, on the audio hardware it is given, so it can be tested whole: `RecordingEngine`, which records and transcribes as `record-meetings` pipes the tools, but streaming through a pipe in the same process, and `RecordingProgress`, where the recordings stand from its events |
| `AppSupport/` | What the app decides without a user interface, so it can be tested, as `record-meetings` decides it: which events are meetings, which to record next, whether to ask first, and when to warn of them (`MeetingSchedule`, `Wakefulness`), the folders recordings go in, the formats it offers, changing who said a transcript's lines (`VoiceSearch`, `TranscriptFile`), and the assistant's turns: how often each agent is asked, what it remembers, and what it writes (`AgentPacing`, `AgentMemory`, `AgentOutput`) |
| `Shared/` | The WAV stream format between `totalrecall` and `transcribe -`, the input both tools feed their audio converters through, the error type, stop signals, and the version |
| `CSpeexDSP/` | The module map through which `totalrecall` uses speexdsp |

Inside `TotalRecall/`, each folder is a layer that only uses the ones below it:

| Folder | Contents |
| --- | --- |
| `App/` | The command-line tool and its options, and the only code that exits: it checks the output and permissions, starts the session, saves on a stop signal; the recording session (startup, writer timer, saving), status output |
| `Capture/` | System-audio tap, microphone capture with make-before-break switching, and the supervisor that restarts stalled captures |
| `Recording/` | Per-channel timelines, echo cancellation, the file or stream it writes to, the live encoder, and export to the final format |
| `Devices/` | `AudioHardware`, all a recording asks of the hardware, and `MacAudio`, the Mac's own through Core Audio; Core Audio property helpers, input-device discovery, the microphone and system audio permissions |

`TOTALRECALL_RAW=1` also saves the unprocessed mic and system audio as `<output>.raw.caf`, for tuning the processing
against real recordings.

Files are named the Swift way: after the main type they declare (`StatusLine.swift`), `Type+Topic.swift` for an
extension (`AppModel+Notifications.swift`, `Date+ShortTime.swift`), or after their topic for free functions
(`StopSignals.swift`). The larger targets group files by feature in folders; the small ones stay flat.

`totalrecall`, `transcribe` and the app log to one place: `log show --predicate 'subsystem == "local.totalrecall"'
--last 1d` shows their failures, which macOS keeps; `log stream` with `--info` shows everything as it happens.

Code below the command-line tools (`runCommandLine`) reports failures by throwing. Formatting follows `.swift-format`: run `make format` to apply it
and `make lint` to check it. `make lint` also checks the GitHub workflows for security problems with
[zizmor](https://docs.zizmor.sh), run through `pipx` (`brew install pipx`) at the version the Makefile pins.

## Testing

```sh
make test                          # everything, a 2-minute drift test included; needs what is below
make test TESTS=RecorderTests      # a subset (a swift test --filter)
make test-parallel COPIES=3 TESTS=RecordingTests  # several runs at once, on one build
make coverage                      # the same tests on a build instrumented for coverage
```

No test is skipped for what this Mac lacks: without the test devices below, ffmpeg (`brew install ffmpeg`), or on-device
speech recognition, the tests that need them fail and say what to install. Only on GitHub's machines, which have no
speech recognition, are the tests that transcribe skipped; see [CI on a real Mac](#ci-on-a-real-mac). The memory soak
test, which only measures, runs only given `TRANSCRIBE_SOAK_MINUTES` (see `Tests/TranscribeTests/MemorySoakTests.swift`).

The tests use [Swift Testing](https://developer.apple.com/documentation/testing) and live in `Tests/`:

| Target | Tests |
| --- | --- |
| `TotalRecallTests` | totalrecall's logic: options, the timeline and recorder (alignment, splicing, padding, mixing, the end at the stop), echo cancellation, output files and formats, resampling, sample-rate watching, make-before-break mic switching and capture restarts (with fake sessions), the status line, stop signals, input-device lookup |
| `TranscribeTests` | transcribe's logic: arguments, speaker detection, mixing, the transcript and its live line, language picking, audio sources, the people remembered and how alike they sound (`SpeakerOverview`, which `transcribe speakers` and the People window share) |
| `AppEngineTests` | The app's recordings whole, on made-up hardware (`Tests/VirtualAudio`) with speech from the system voice: recording a meeting into its folder, transcribing it as it goes, saving it, the Trash, a missing microphone, no permission; and `RecordingProgress` |
| `SharedTests` | The WAV stream writer and reader, including malformed streams |
| `AudioLabTests` | The click-track analysis the end-to-end tests rely on, and the player tool's failures |
| `IntegrationTests` | The binaries end to end: totalrecall's command line, transcribe on speech from `say`, and totalrecall recording as a process: what only the tool shows on either kind of audio, and with real audio, what only Core Audio's devices show |

The recording tests play click tracks into fake microphones and speakers, and check what totalrecall records of them.
Every click track is locked to the host clock, so the analysis can find every click in a recording and report lost
audio, silence, which mic was recorded when, and drift between the channels, in milliseconds. Fake mics can appear,
disappear, become the system input, change sample rate, or stay silent for a while before delivering audio, which is
how AirPods look to totalrecall. The tests cover recording, every stop signal, hard kills, encoding by macOS and by
ffmpeg, and streaming to stdout; and, with real audio, switching to a new or slow-starting input, sample-rate changes,
a preferred `--mic` disappearing and returning, rapid switching, echo cancellation, and staying in sync for two
minutes. What the recorder does with the audio, such as mixing, every format's container, and the microphone
switching itself, is tested in `TotalRecallTests`. Recordings and logs are kept in `build/test-results`.

### Virtual and real audio

The recording tests run one of two ways, as `AUDIO_TESTS` says:

- **Virtual**, the default: `Tests/TotalRecallHarness`, a test executable, runs totalrecall's command-line tool on
  `VirtualAudio` (`Tests/VirtualAudio`), an `AudioHardware` whose microphones and system audio are made up from a file
  the test writes and changes as it goes (`VirtualAudioWorld`); `AppEngineTests` record on it too. Everything above
  the hardware is the tool's own: the options, the recorder, echo cancellation, encoding, stop signals and saving. It
  uses nothing of the Mac's audio, so it needs no devices installed and no permission granted, leaves the Mac's sound
  settings alone, and any number of runs record at once. The tests of what only Core Audio's devices show, such as
  following the system input, are skipped: on made-up devices they would show only what `TotalRecallTests` does, with
  fake captures, in a moment.
- **Real**, `AUDIO_TESTS=real`: the released `totalrecall` on the Mac's own audio, through Core Audio. `Tests/AudioLab`
  makes each fake microphone a temporary aggregate device wrapping a BlackHole loopback device that a click track plays
  into, and plays the speakers' clicks on another; each test switches the system input and output to them, and
  restores them afterwards. Every click track plays from a process of its own (`Tests/AudioLabPlayer`): totalrecall's
  system-audio tap, which records what every process plays, lost the speakers' clicks when they all played from the
  test process. One run at a time, with every recording test, the device tests included. This is what CI runs, and
  what to run when a change touches the captures, the tap or following the system input. It needs three BlackHole
  devices, and fails without them:

  ```sh
  brew install --cask blackhole-2ch blackhole-16ch blackhole-64ch
  ```

`make test-parallel COPIES=3 TESTS=RecordingTests` runs the tests three times at once, virtual, on one build (SwiftPM's
lock on it is skipped, as the copies only read it), each copy with its recordings, logs and output in
`build/test-results/copy-N`, sharing out the Mac's cores between them for the time limits (`scripts/test-timeouts
--width`). Without it, two `make test` at once take turns, as SwiftPM lets one at a time use the build.

`make coverage` builds the tools and the tests once with coverage instrumentation, runs the tests with the end-to-end
ones on those builds, the recording tests on real audio, as CI runs them, unless `AUDIO_TESTS` says otherwise, prints
line coverage per file, writes an HTML report to `build/coverage/html`, and fails if coverage drops below
`COVERAGE_MIN` percent (75, set in the `Makefile`).

CI (`.github/workflows/integration.yml`) runs `make test` and `make coverage` on GitHub's macOS runners, shows the
coverage in the job summary, and uploads the HTML report and the recordings. There,
`.github/scripts/grant-audio-permissions.sh` grants the microphone and system-audio permissions nobody can click
"Allow" for; it refuses to run outside CI. The released binaries are the uninstrumented ones `make test` tested.

### CI on a real Mac

GitHub's machines have no on-device speech recognition, so every test that transcribes is skipped there. The final
build, from `master`, which is released, is therefore built and tested only on a real Mac. The candidate, from a push
to `next/release`, and a pull request labeled `real-mac`, from a branch of this repository (not a fork's, whose code
would then run on the Mac), are built there if the Mac is up within 5 seconds, and on GitHub's `xcode-27` machines
otherwise, with a warning. Everything else runs on GitHub's machines as above. The workflow's first job, `plan`,
decides which: for the final build it waits up to 10 seconds for the Mac and fails if it is not up, and
`build and test` itself also refuses to build the final version anywhere else.
Adding or removing the label runs the pull request's integration again (`.github/workflows/real-mac.yml`), on the Mac
or off it.

To be that Mac, run, and leave running:

```sh
scripts/ci-runner
```

It registers this Mac with GitHub through your `gh` login as a runner for one job at a time, labeled `totalrecall-mac`,
runs that job with the Mac kept awake, removes the runner and registers a fresh one, until Ctrl-C. GitHub's runner is
downloaded into `~/Library/Caches/totalrecall/actions-runner` the first time and after each new version. The jobs run
as you, with your Xcode, so a release is built with the Xcode on this Mac. So only your jobs run: before any step of a
job, `scripts/ci-runner-job-started.sh` fails it unless your `gh` login started it, and re-ran it if it was re-run, and,
for a pull request, its branch is in this repository rather than a fork. Set up the Mac once:

- The test devices, ffmpeg and pipx (for `make lint`'s zizmor):
  `brew install --cask blackhole-2ch blackhole-16ch blackhole-64ch` and `brew install ffmpeg pipx`.
  `scripts/ci-runner` warns when they are missing, and the job fails at its start without them.
- The microphone and system-audio permissions, for the terminal you run `scripts/ci-runner` in: macOS asks the first
  time the tests record. The permissions script CI uses on GitHub's machines needs System Integrity Protection off, so
  it is not used here.
- In the repository's Actions settings, require approval to run workflows for all outside contributors, as the
  repository is public.

The 10-second check asks GitHub whether the runner is online, which the workflow's own token may not, so it uses the
`RUNNER_STATUS_TOKEN` secret: a fine-grained token for this repository alone, with only Administration read access,
that expires the next day. `scripts/runner-token.sh` opens GitHub's page to create it, takes the token pasted back,
checks that it reaches this repository's runners and no other's, and saves the secret. A secret can't be read back, so
it also keeps the token in `~/Library/Caches/totalrecall/runner-status-token`, readable by you alone, with when the secret
was saved. It checks that one first, and stops there if the secret is still that token, saved by nothing else since,
and the token still lists the runners and lasts another hour, by the expiry GitHub sends with each answer; otherwise it
says why and asks for a new one. `scripts/ci-runner` runs it first. When the Mac is not up, or the token has expired, `plan` fails and says
so: start `scripts/ci-runner`, then re-run the failed jobs.

Known limit: with real audio, totalrecall's system-audio capture also hears the fake mics' playback, so echo
cancellation sees the "voice" in its reference signal. The echo test therefore checks only that echo is reduced, not
that the voice is untouched.

## Releasing

The version lives in `VERSION`; the build writes it into both tools. To release, add a `## <version>` section to
`CHANGELOG.md`, bump `VERSION`, start `scripts/ci-runner` (see [CI on a real Mac](#ci-on-a-real-mac)) and push to `master`.
The integration workflow builds both tools on that Mac and tests them, as the final version (`FINAL=1`) only on a push to `master` whose `VERSION` has no tag yet, and as
`<VERSION>-dev<commit>` everywhere else; only if the tests pass does `.github/workflows/release.yml` check that
`v<VERSION>` has no tag yet and publish a GitHub release with the tag, that section as its notes, and the
`totalrecall-<VERSION>-macos-arm64.tar.gz` that integration built, after checking that both tools in it are the final
version. `make release FINAL=1` builds the same tarball locally, in `build/`.
