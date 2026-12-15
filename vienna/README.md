# Vienna RSS on GNUstep

I tested [Vienna RSS at ea0a4af](https://github.com/ViennaRSS/vienna-rss/tree/ea0a4af91db2421c17bc9c189b0ea0a4a96e2390) on Debian 13 with GNUstep Base 1.31.1 and Clang 19. The upstream desktop application did not launch. Its XML feed parser compiled and ran against GNUstep.

Run from the workspace root with Podman, Git and Python 3 available:

```sh
./vienna/run.sh
```

The script fetches the pinned source into `build/vienna/upstream`, attempts the original development build, then compiles and runs the parser in a rootless Podman container. The expected result is:

```text
make: xcodebuild: No such file or directory
PASS RSSFeedWithItemElementUnderRSSElement.rss
PASS RSSFeedWithItemElementUnderRSSAndChannelElement.rss
PASS RSSFeedWithContentElements.rss
PASS Atom title, ID, content and timestamp
```

The executable uses the upstream Objective-C XML parser, its RSS and Atom implementations, its date parsing, and its string extensions. The three RSS cases use the exact upstream fixture files and reproduce the upstream assertions in an Objective-C harness. The Atom case uses a local sample. GNUstep logged an `NSRegularExpression` implementation advisory during the Atom case and the assertions passed. [Upstream RSS tests](https://github.com/ViennaRSS/vienna-rss/blob/ea0a4af91db2421c17bc9c189b0ea0a4a96e2390/Vienna%20Tests/RSSFeedTests.swift)

The build generates the modified parser sources in `build/vienna/portable`. It supplies explicit property storage for Debian’s GNU Objective-C runtime, uses a synchronized section for date formatter initialization, and substitutes an Objective-C model for the Swift feed item. It uses GNUstep’s `NSURLComponents` for URL interpretation. That substitute can differ from Vienna’s URL cleanup, especially for malformed URLs. The harness exercises a short-lived process and does not check memory management under sustained use, feed fetching, database persistence, or article rendering. The upstream checkout retains its original license and headers. [Upstream license](https://github.com/ViennaRSS/vienna-rss/blob/ea0a4af91db2421c17bc9c189b0ea0a4a96e2390/LICENCE.md)

## What blocks the desktop app

| Boundary | Evidence |
| --- | --- |
| Build and startup | The original `make development` calls `xcodebuild`, which is absent in the Linux container. The Xcode project selects the macOS SDK. The app’s plist loads the `Main` storyboard and sets `ViennaApp` as the application class. |
| Swift and Objective-C | On the Linux host, Swift 6.4.3 fails to type-check the upstream `MainWindow.swift` at `import Cocoa`. Type-checking the upstream `XMLFeedItem.swift` reports that Objective-C interoperability is disabled at its `@objc` declarations. The Objective-C app controller imports the generated `Vienna-Swift.h`. |
| Browser and article rendering | The article view is built around Apple’s `WKWebView` API, including HTML loading and JavaScript evaluation. A port needs a Linux rendering backend and corresponding UI integration. |
| Apple services | The app imports Sparkle, Unified Logging and Uniform Type Identifiers. Replacing or disabling these integrations is additional work beyond getting a first window to load. |

A parser already runs with a small compatibility layer. A usable desktop build would need a Linux build target, a replacement for the Swift-to-Cocoa integration and main storyboard, and a rendering backend. That makes the current Vienna desktop application a substantial port.
