# Third-Party Notices

AniTube is licensed under the [MIT License](LICENSE). It incorporates or depends on the following open-source software packages and prebuilt native libraries.

## Dart & Flutter Dependencies

Most Dart/Flutter packages declared in `pubspec.yaml` and locked in `pubspec.lock` are distributed under permissive open-source licenses (BSD-3-Clause, MIT, Apache-2.0):

| Package | Purpose | Typical License |
| --- | --- | --- |
| `flutter` | UI framework | BSD-3-Clause |
| `cupertino_icons` | Icon assets | MIT |
| `provider` | State management | MIT |
| `http` | HTTP client | BSD-3-Clause |
| `html` | HTML5 parser | BSD-3-Clause |
| `shared_preferences` | Local key-value storage | BSD-3-Clause |
| `cached_network_image` | Image caching | MIT |
| `crypto` | Hashing & digests | BSD-3-Clause |
| `google_fonts` | Typography loader | Apache-2.0 |
| `video_player` | Video player plugin | BSD-3-Clause |
| `encrypt` | AES/encryption helpers | BSD-3-Clause |
| `archive` | ZIP / EPUB parsing | MIT |
| `url_launcher` | External URL hand-off | BSD-3-Clause |
| `flutter_web_auth_2` | Mobile OAuth browser flow | MIT |
| `package_info_plus` | App version metadata | BSD-3-Clause |
| `flutter_local_notifications` | Local OS notifications | BSD-3-Clause |
| `workmanager` | Android background tasks | MIT |
| `timezone` | Timezone database & scheduling | BSD-2-Clause |
| `flutter_lints` (dev) | Static analysis rules | BSD-3-Clause |

Please refer to each package's upstream repository or pub.dev page for exact license texts and copyright notices corresponding to the versions resolved in `pubspec.lock`.

## Bundled Native Media Components (`fvp` / `libmdk` / FFmpeg)

Distributed Windows and Android builds bundle the `fvp` Flutter plugin (BSD-3-Clause), which ships prebuilt **`libmdk` (MDK SDK)** and **FFmpeg** binaries for hardware-accelerated video decoding and playback:

- **`fvp`**: <https://github.com/wang-bin/fvp> (BSD-3-Clause)
- **`libmdk` (MDK SDK)**: <https://github.com/wang-bin/mdk-sdk> — subject to its upstream prebuilt binary license terms.
- **FFmpeg**: <https://ffmpeg.org/legal.html> — prebuilt binaries packaged with `mdk-sdk` are subject to their applicable LGPL/GPL license terms and source-offer obligations depending on the build configuration shipped by `mdk-sdk`.

Users redistributing AniTube binaries should verify compliance with the exact license terms of the `fvp` / `mdk-sdk` / FFmpeg build artifacts included in their release bundle.
