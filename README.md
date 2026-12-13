# YouPiP

Enables native Picture-in-Picture for videos in the iOS YouTube app. Play a video and dismiss the app to start PiP.

- Captions: show captions in Picture in Picture, including Legacy PiP.
- Use PiP Button: add a PiP button over the video control overlay to activate PiP instead of dismissing the app. The button can sit at the top or bottom of the overlay.
- Use Video Tab Bar PiP Button: add a PiP button in the video tab bar to activate PiP instead of dismissing the app. App restart is required.
- Unrestricted PiP Activation: allow PiP from the overlay button, the video tab bar button, or by dismissing the app.
- Disable PiP for Mini Player: disable PiP while playing a video in the mini player.
- Legacy PiP: use AVPlayerLayer for PiP. This reportedly fixes a speedup bug. App restart is required. On iOS 11 - 13 this is always on.
- Non-backgroundable PiP: enable PiP for non-backgroundable video, when the installed YouTube version supports it.

## Build it yourself

Use iOS 15+ SDK and latest THEOS.

Also clone [YTVideoOverlay](https://github.com/PoomSmart/YTVideoOverlay) and put it in the same directory as this project.

## Sideloading

Ensure that you inject YTVideoOverlay tweak alongside YouPiP, as YouPiP depends on YTVideoOverlay to work.

## No stream, tap to retry

On iOS 11 - 13, YouPiP forces Legacy PiP to work around PiP compatibility. It also forces the video player to be `AVPlayer`, which only supports HLS playlist. When YouTube server doesn't return HLS data, YouTube app fails to play the video and reports `No stream, tap to retry` error. The same will happen when you use AirPlay, as it uses `AVPlayer` as well.

This behavior is account-based. It can happen in one account but not the other.

It is recommended to use a dedicated iOS YouTube client that works without issues while still using `AVPlayer`, check out [Opaline)](https://github.com/verback2308/Opaline).
