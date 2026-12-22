<p align="center">
  <img src="ScreenRecorder/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="96" alt="">
</p>

<h1 align="center">Screen Recorder</h1>

<p align="center">
  Record a walkthrough. Cut the pauses. Keep the original.<br>
  A native screen recorder and editor for macOS.
</p>

<p align="center">
  <a href="#install"><b>Install on macOS</b></a><br>
  <sub>Apple silicon · macOS 26 or later</sub>
</p>

<p align="center">
  <img src=".github/assets/editor.png" width="1080" alt="The Studio Tour project in Screen Recorder. A cover spans the cut between two clips. The second clip plays at twice the speed.">
</p>

Press `⌃⌘Return` to open Screen Recorder. Choose a source with the arrow keys and press Return. Check the selection, then press Return to record. Press `⌃⌘Return` again to stop. In Quick Preview, share the video or press Return to edit from the current frame.

- **Keep each track separate.** Move the camera, turn down the system audio or replace the narration after you record.
- **Edit from the keyboard.** Split a clip with `C`, remove the previous slice with `X` and find any editor command with `⌘K`.
- **Stay on your Mac.** Recording, editing, transcription and export run locally. No account required.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/azrila-com/app-base/master/install.sh | bash -s "Screen Recorder"
```

1. Paste the command into Terminal. It puts the latest release in Applications and opens Screen Recorder. The recording controls also live in the menu bar.
2. To record a display or area, allow Screen Recording when macOS asks. Choose **Window** to pick one window in the macOS picker.

Run the command again to update.

Releases are not notarized by Apple. If you download [Screen-Recorder.zip](https://github.com/azrila-com/screen-recorder/releases/latest/download/Screen-Recorder.zip) yourself, macOS blocks the first open. Go to **System Settings → Privacy & Security** and select **Open Anyway**.

Want to try the editor first? [Download Studio Tour](https://github.com/azrila-com/screen-recorder/releases/download/v1.0.1/Studio-Tour.zip). Unzip it, open `Studio Tour.screenrec` and press Space. Compare the timeline with the seven-second MP4 in the same folder. You can also import your own video with `⌘I`. Neither option requires screen recording access.

## Record

<p align="center">
  <img src=".github/assets/recorder.png" width="750" alt="Screen Recorder with recording sources and recent projects on the left and input and recording options on the right.">
</p>

Search for a recording source or project, or use **All Items** to filter the list. Press Return or double-click a result to open it. Press `⌘K` for actions such as importing a video or opening speaker notes.

Choose **Entire Display**, **Window** or **Selected Area**. Drag to select an area or enter exact dimensions. For **iPhone or iPad**, connect the device, unlock it, trust the Mac and check the preview.

Turn on just the inputs you need. System audio is available for Mac recordings. Use the floating controls to pause or add a flag at a point you want to revisit.

## Edit

Use **Crop**, **Zoom** and **Mask** in the toolbar to work directly on the video. Open the **Canvas** menu in the inspector to switch between settings. Time labels show minutes, seconds and hundredths of a second.

| | |
| --- | --- |
| **Timeline** | Drag a clip edge to trim. Change the speed of one clip or click the gap above a cut to put the missing section back. |
| **Focus** | Zoom in on a click or use a loupe to magnify one detail while the rest of the screen stays in view. |
| **Appearance** | Change the background, frame, cursor and camera layout. Save the settings as a preset. |
| **Audio** | Adjust each track, add music or record a voiceover from the playhead. |
| **Captions** | Type captions or transcribe the microphone or voiceover. Export SRT, VTT or plain text. |
| **Transcript** | Correct a word without changing the video. To remove footage, select a range under **Edit by Transcript** and choose **Cut Words from Video**. |
| **Export** | Save an MP4 with H.264 or HEVC, a ProRes MOV, a silent GIF or a single PNG frame. |

For a demanding edit, open the preview size menu below the video and choose **Half** or **Quarter** quality. The speaker button mutes the preview and skips audio setup. Both settings leave the exported movie unchanged.

## Shortcuts

| Recorder | Action |
| --- | --- |
| `⌃⌘Return` | Open the recorder or stop recording |
| `⌘K` | Show actions for the selection |
| `⌘P` · `⌘I` | Browse projects or import a video |
| `⌥⌘3` · `⌥⌘4` · `⌥⌘5` | Choose a display, window or area |
| `⌥⌘P` | Pause or resume |
| `⌃⌥⌘F` | Add a flag |
| `⌥⌘/` · `⌥⌘.` | Toggle speaker notes or scrolling |
| `Esc` | Cancel the countdown or go back |

Change global shortcuts in Settings.

| Editor | Action |
| --- | --- |
| `⌘K` · `⌘/` | Search commands |
| `Space` | Play or pause |
| `J` · `K` · `L` | Play backward, toggle playback or play forward |
| `←` `→` · `⇧←` `⇧→` | Step one frame or one second |
| `C` · `X` | Split at the playhead or remove the previous slice |
| `⌘1` through `⌘9` | Switch inspector sections |
| `⌘Z` · `⇧⌘Z` | Undo or redo |
| `⌘S` · `⇧⌘S` | Save or save a copy |
| `⇧⌘E` · `⌥⌘S` | Export or quick export to a file |
| `⌘C` · `⌥⌘C` | Copy the current frame or the rendered movie |
| `⌘P` · `⌘O` | Browse projects or open one from Finder |

## Projects and privacy

- Projects are saved in `~/Movies/Screen Recorder` by default. Copy the entire `.screenrec` package to move a project. It contains the original media, edits, recorded events and added assets.
- Autosave runs every 30 seconds by default. Select a project and open **Actions** to **Restore Previous Save as Copy**. After an interruption, **Recover** can rebuild a copy from readable fragments.
- macOS manages camera and microphone access. Showing keyboard shortcuts in a video requires Accessibility access. This optional feature records Command combinations and skips ordinary typing and secure input.
- Automatic transcription depends on the Mac and language. Apple speech models may need a one-time download.
- **Review Before Sharing** looks for faces and sensitive text in sampled frames. It can miss things. Check the whole video and use an opaque **Cover** to hide private details. Share the exported video if the originals must stay private.

## Build

Use Xcode 27.2 or later. Swift Package Manager resolves [AppBase](https://github.com/azrila-com/app-base) on the first build.

```sh
git clone https://github.com/azrila-com/screen-recorder.git
cd screen-recorder
xcodebuild -scheme ScreenRecorder -configuration Release -destination 'generic/platform=macOS' -derivedDataPath build ARCHS=arm64 build
open "build/Build/Products/Release/Screen Recorder.app"
```

The project signs builds to run locally. To use your own development identity, add a `Local.xcconfig` file next to `Config.xcconfig`. Git ignores this file.

```xcconfig
CODE_SIGN_IDENTITY = Apple Development
DEVELOPMENT_TEAM = YOUR_TEAM_ID
```

The app uses Swift, AppKit and SwiftUI. [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos) and [AVFoundation](https://developer.apple.com/documentation/avfoundation/avcapturesession) supply the recording tracks. Playback and export share a [video compositor](https://developer.apple.com/documentation/avfoundation/avvideocompositing) and a [Core Image context](https://developer.apple.com/documentation/coreimage/cicontext).

## Releases

Each push to `master` starts a [release](https://github.com/azrila-com/screen-recorder/actions/workflows/release.yml). GitHub Actions builds for Apple silicon, signs the app and publishes [Screen-Recorder.zip](https://github.com/azrila-com/screen-recorder/releases/latest/download/Screen-Recorder.zip).

## License

[MIT](LICENSE)
