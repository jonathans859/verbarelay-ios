# VerbaRelay for iOS

The iPhone and iPad app for [VerbaRelay](https://github.com/garo-pro/verbarelay), a
self-hosted transcription service that runs Whisper on the computers you already own.

## What it does

- Transcribe recordings from any app: Share, then VerbaRelay. Voice Memos, WhatsApp
  and Telegram voice messages, audio and video files from Files. The share sheet
  transcribes right there, without opening the app.
- Transcribe audio or video files chosen in the app.
- Several recordings at once, shared together or chosen together: they are transcribed
  one after another on one screen. A summary of all of them comes first; each recording
  follows under its own heading (VoiceOver's headings rotor jumps between them), with
  its summary folded behind a Summary button and its transcript below. Copy or share
  everything in one go. Each recording is also saved to the history on its own.
- Shows progress as it happens: uploading, waiting for a free computer, which
  computer is transcribing, and the text so far.
- When the transcript is done, VoiceOver moves to it. The text is split into
  paragraphs so you can move through it piece by piece. Copy or share it with one tap.
- Choose the language or let the server detect it.
- Choose which of the server's computers transcribes (Settings, Computer), and whether
  another one may step in when it is busy or offline. Needs `allow_peer_selection = true`
  on the server; otherwise the server chooses and the transcript says so.
- When the server is unavailable or not set up, the iPhone transcribes the recording
  itself with Apple's speech model (iOS 26). It uses the language chosen in the app,
  or the iPhone's language.
- Apple Intelligence fixes punctuation and capitalisation before the text is shown. It
  never changes the words: only punctuation and case are taken from its answer. A
  summary follows below the transcript: the key points as a plain list, one per line,
  with only what was said (names, numbers, dates, decisions, tasks), no retelling and
  no guesses.
- History of every transcript and its recording, including those from the share sheet.
- Playback from any point: each paragraph has VoiceOver rotors for words, sentences and
  lines; a double tap plays from there, again pauses. Magic tap pauses or continues,
  and the speed goes up to double.
- Voice messages from WhatsApp, Telegram and Signal (Opus in Ogg) are rewrapped as CAF
  on arrival, without re-encoding, so they can be played back and transcribed on the
  iPhone too.
- Share a recording and close the share sheet, leave the app, or lock the phone: the
  server keeps transcribing, and a notification says when the transcript is ready (or
  failed). Tap it to read the transcript; it is also in History. The upload and the
  wait for the result are handed to iOS's background transfer service, and the server
  keeps the job running without the phone listening (needs a VerbaRelay server with
  kept jobs: the `VerbaRelay-Job-Id` header). Punctuation clean-up and the summary run
  when the transcript is first opened.
- If the server fails while the app is closed, the notification offers to transcribe
  the recording on the iPhone instead: opening VerbaRelay starts it.
- Transcribing on the iPhone itself continues in the background too (iOS 26 continued
  processing, with progress on the Lock Screen), but locking the phone may still stop
  it on some iOS versions; the app keeps the screen on while it is open.

With an older server the app still works: iOS keeps the upload's connection open until
the transcript is done, without live text.

## Setup

1. On the server, create a token for the phone:
   `verbarelay-server tokens create iphone`
2. In the app, open Settings, enter the server address (for example
   `transcribe.example.com:8443`) and the token, and choose
   "Save and test the connection".

The token is kept in the Keychain, shared only with the app's own share extension.
The address must use https.

## Layout

- `VerbaRelayKit/`: Swift package with the server client (including kept jobs that
  outlive the connection), server-sent events parser,
  the upload body writer (streams large files from disk), paragraph grouping, word
  times, the punctuation transfer and the Ogg Opus to CAF converter. No
  Apple-only frameworks except the URLSession transport, so it builds and tests on
  Linux and Windows.
- `Shared/`: code used by both the app and the share extension (settings, the
  transcription model and screen, file handling, VoiceOver announcements).
- `App/`: the app.
- `ShareExtension/`: the share sheet extension.
- `project.yml`: the XcodeGen spec. The Xcode project is generated, not committed.

## Building

```sh
cd VerbaRelayKit && swift test     # any platform with Swift 6
xcodegen generate                  # macOS, then open VerbaRelay.xcodeproj
```

## CI and TestFlight

- `ci.yml`: package tests on Linux.
- `testflight.yml`: package tests and a simulator build on macOS. Pushes to main are
  signed and uploaded to TestFlight by the shared `jonathans859/apple-ci` pipeline.
  The upload runs once the repository variable `ASC_APP_ID` holds the App Store
  Connect app id.
- `release.yml`: publishing a GitHub release sends that build to external testers.

Repository secrets: `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8`, `APPLE_TEAM_ID`,
`APPLE_DEV_CERT_P12`, `APPLE_DEV_CERT_P12_PASSWORD`. Variables: `ASC_APP_ID`,
optionally `TESTFLIGHT_EXTERNAL_GROUPS` and `APPLE_CACHED_CERT_IDS`.

## License

MIT
