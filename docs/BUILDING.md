# Building Optician

```sh
brew install xcodegen swiftlint
make install   # build, sign, put Optician.app in /Applications and open it
make check     # lint, names, tests, x86_64 typecheck, translations: what CI runs
```

`make help` lists the rest. The Xcode project is generated from `project.yml`, so don't commit it.

`dev.sh` signs with your Apple Development certificate if you have one, so macOS keeps the Accessibility permission from build to build. Without one it signs ad hoc, and the permission has to be granted again after every build. Set `OPTICIAN_SIGN_ID` to choose a certificate.

The app is stripped of its symbols, which were more than half of it. To read a crash report, use `build/xcode/Build/Products/Release/Optician.app.dSYM` from the same build.

## Merging from Crisp

Optician follows [Crisp](https://github.com/didriksg/Crisp), which changes daily. To keep merges easy, the code still uses Crisp's names: the `Crisp` folder and module, the `crisp.` settings keys, the `com.crisp.app` log subsystem. Only what people see says Optician.

```sh
git remote add upstream https://github.com/didriksg/Crisp.git   # once
git fetch upstream && git merge upstream/main
scripts/brand-strings.py                                        # new strings that say Crisp
make check
```

Crisp updates itself with Sparkle. Optician has no releases to update to, so Sparkle and `UpdateService` are gone; keep them out when a merge brings them back.

What must stay Optician's own, so both apps can be installed: the bundle ID and product names (`project.yml`), the control socket, the command line link, and the Application Support folder.

## Changing what the screen shows

Anything that can leave someone with a black or unreadable screen goes through `DisplayTrial`. Apply it with `.forAppOnly`, so macOS takes it back if the app dies, and make it permanent only after Keep. `docs/display-notes.md`, "Signal format", has the measurements behind this.
