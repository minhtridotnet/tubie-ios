# Contributing

Pull requests are welcome: bug fixes, new features, translations, support for more devices.

## Building locally

Follow BUILD-LOCAL.md on Linux / WSL. The included GitHub workflow can also run
the builds and compatibility audit when Actions is enabled. Submit a pull request
to main with your validation results; only the maintainer may merge.

## Ground rules

- **The classic package targets iOS 5.0.** Do not use APIs introduced after iOS 5 without a runtime check; for the
  files in `src/` such a call is a compile error (see the pragma in `src/TBCommon.h`). No Swift,
  no `NSURLSession`, no storyboards or xibs.
- Objective-C with ARC, UI built in code with frames and autoresizing masks, like the existing screens.
- Network requests go through `TBHTTP` / `TBHTTPRequest` / `TBTLSSocket`; the player gets its media through
  `TBMediaProxy`. The system networking stack cannot negotiate TLS with today's servers on iOS 6.
- User-visible strings go through `L(@"English text")`; add the Czech translation to
  `Resources/cs.lproj/Localizable.strings` (other languages are welcome as new `.lproj` folders).
- Never commit keys or tokens. `tools/local.json` and `Config/TBServiceConfig.h` are ignored for that reason.
- Keep a change focused, and add a line to `CHANGELOG.md` when it is visible to users.

## In the pull request

Say what you changed and how you tested it: device, iOS version, or "not tested on a device" if you
could only build it. Only an iPad 2 on iOS 6.1.3 is available to the maintainer, so reports from
iPhones and other iOS 6 devices are especially useful.
