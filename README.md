# vero

vero is a Go library and a command with which a desktop app is built once,
as a Go program on a Mac, and shipped to macOS, Windows, Linux and the BSDs
with native windows and controls on each. The app's logic is one Go
program, and each system has a small front end in its own toolkit: SwiftUI
on the Mac, GTK 4 on Linux and the BSDs, and WPF on Windows.

## Purpose

A desktop app has two jobs. One is the real work, such as syncing files,
talking to a server or indexing a library. The other is showing that work
in a window that looks and behaves as the person's system expects. vero
gives the two jobs to two programs.

- **The worker** is a Go program that holds the app's state and does the
  real work. It is the same program on every system.
- **The front end** draws the window. On each system, a small native front
  end starts the worker and talks to it over a pipe in JSON, one message
  per line. When the worker's state changes, every window redraws.

Because the worker is plain Go without cgo, it cross-compiles from a Mac
to every system that Go supports. vero uses that to build, test and
release everything from one machine.

- `vero new` writes the worker and a starter front end for each system.
- `vero gen` writes a typed binding for each front end from the worker's
  Go types, so that the windows and the worker cannot drift apart.
- `vero ship` installs the app on each system as a user would, in
  containers and virtual machines, plays a scripted test, records a GIF of
  each window, and publishes installers, package repositories and an
  install page with built-in updates.

[How vero works](docs/how-vero-works.md) explains the pieces in more depth
and ends with a glossary.

## When to use it and when not to

Use it when all of the following are true:

- the app's work can be written in Go and run without cgo;
- the app should look native on each desktop system, rather than draw one
  interface of its own everywhere;
- the developer works on a Mac with Apple silicon, from which every
  system is built, tested and released.

Do not use it in these cases:

- **The window must be written only once.** Each system has its own front
  end in its own language and toolkit. `vero new` writes a starter for
  each, and the developer adapts all three.
- **The worker needs C libraries.** The worker must build without cgo on
  every system. Code that is specific to one system goes behind a build
  tag or into the [kit](kit/README.md).
- **The release is built on Linux or Windows.** The tools, the tests and
  the signing all run on a Mac.
- **Mobile, the browser, WASI or Plan 9 are the main targets.** These build
  and run, but `vero ship` does not test or record them (see
  [the lab](docs/lab.md)).

## Installation

vero needs a Mac with Apple silicon, [Homebrew](https://brew.sh), Go
(`brew install go`) and Xcode from the App Store. Install the command, then
the tools that building and testing on other systems need, as follows.

```bash
GOBIN=$(brew --prefix)/bin go install github.com/imclaren/vero/cmd/vero@latest
vero setup
```

`vero setup` uses Homebrew to install tools such as Docker and qemu. It
asks for an Apple ID so that it can notarise Mac builds, and it is safe to
run again. Without it, an app can still be built and run on the Mac.

The Go library is `github.com/imclaren/vero`, and its module requires Go
1.22 or later. The kit of per-system helpers is a separate module,
`github.com/imclaren/vero/kit`, so that the core library has no
dependencies.

## Usage

The following steps make an app, run it on the Mac, change it and ship it.
They take about ten minutes.

**1. Make an app.**

```bash
vero new jotter
cd jotter
```

This writes a Go module with an example worker in `cmd/worker`, a SwiftUI
app in `macos/`, a GTK app in `gtk/`, a WPF app in `windows/`, and a
`vero-app.toml` that describes the app. `vero new jotter --tray` makes a
window app with an icon in the menu bar and the tray, and
`vero new jotter --menubar` makes an app that lives in the menu bar and the
tray.

**2. Run it on the Mac.**

```bash
cd macos && ./build.sh
VERO_PROFILE=dev ./.build/debug/Jotter
```

A window opens that shows the worker's state, with a button for each
request that the worker handles. `VERO_PROFILE=dev` keeps this copy's
files and settings apart from any copy that is later installed for real.
Always set it when running a development build.

**3. Change the worker.**

Open `cmd/worker/main.go`. The state is the `Status` struct, and each
`vero.Update` or `vero.UpdateWith` call is a request that the window can
send. Add a field to the state and a handler that changes it.

```go
type Status struct {
    Jobs    []Job  `json:"jobs"`
    Working bool   `json:"working"`
    Since   string `json:"since"`
    Note    string `json:"note"`    // new
}

type SetNote struct {
    Text string `json:"text"`
}

vero.UpdateWith(state, "setNote", func(s *Status, req SetNote) error {
    s.Note = req.Text
    return nil
})
```

Then write the bindings again and rebuild.

```bash
cd ..
vero gen
cd macos && ./build.sh
```

The window now shows the new field and offers the new request. The same
change reaches the GTK and WPF front ends with no further work, because
`vero gen` wrote their bindings too.

**4. Ship it.**

```bash
vero ship --plan      # which systems this Mac can build and test
vero ship --no-release
```

The second command installs the app on every system that this Mac can
run, plays the test in `vero-app.toml`, and records each window. The
results are in `~/.cache/vero/test-results/index.html`. When they are
correct, release the app with the following command.

```bash
vero ship --notes "First release."
```

This writes a complete install site to `dist/site`. Copy it to any static
host, or pass `--upload user@host:/path`. Later, `vero upgrade` moves the
app to a newer vero.

### Where it runs

The GTK app is one app, unchanged on every operating system on which it
runs.

| | |
|:---:|:---:|
| **macOS**<br><a href="example/menubar-app"><img src="docs/screenshots/macos.gif" width="300"></a><br>SwiftUI, on the Mac itself. | **Windows**<br><a href="example/wpf-app"><img src="docs/screenshots/windows.gif" width="300"></a><br>WPF, in a Windows 11 virtual machine. |
| **Linux**<br><a href="example/gtk-app"><img src="docs/screenshots/linux.gif" width="300"></a><br>GTK 4, in a container, and on Chromebooks. | **FreeBSD**<br><a href="example/gtk-app"><img src="docs/screenshots/freebsd.gif" width="300"></a><br>The same GTK app, in a virtual machine. |
| **OpenBSD**<br><a href="example/gtk-app"><img src="docs/screenshots/openbsd.gif" width="300"></a><br>The same GTK app, in a virtual machine. | **NetBSD**<br><a href="example/gtk-app"><img src="docs/screenshots/netbsd.gif" width="300"></a><br>The same GTK app, in a virtual machine. |
| **DragonFly**<br><a href="example/gtk-app"><img src="docs/screenshots/dragonfly.gif" width="300"></a><br>The same GTK app, emulated on x86. | **illumos**<br><a href="example/gtk-app"><img src="docs/screenshots/illumos.gif" width="300"></a><br>The same GTK app, on OpenIndiana. |

Android, iOS, the browser, WASI and Plan 9 also build and run. Their
examples are described in [the lab](docs/lab.md).

### Further reading

The walkthrough above continues, with the same app, on three pages. Each
is a set of numbered steps, with the command to run and what it should
show.

1. [Build the app](docs/build-the-app.md). A real screen on each system,
   a sign-in kept in the keychain, and a check that the worker builds
   everywhere.
2. [Test the app](docs/test-the-app.md). The app installed and driven by
   a script on Debian, FreeBSD and Windows, from the Mac.
3. [Ship the app](docs/ship-the-app.md). The first release, the site,
   updates, signing, and Homebrew.

The references are the following:

- [How vero works](docs/how-vero-works.md), which explains the reasons
  for the design and ends with a glossary;
- the [Go reference](https://pkg.go.dev/github.com/imclaren/vero);
- the [kit](kit/README.md) of per-system helpers;
- the [packaging details for each system](cmd/vero-repo/README.md).

A coding agent that works on an app reads [AGENTS.md](AGENTS.md), which
`vero new` copies into every app. Work on vero itself is described in
[CONTRIBUTING.md](CONTRIBUTING.md).

## Testing

The following commands check vero itself. Each was run on a Mac with Apple
silicon, and each passed.

```bash
gofmt -l .                                      # prints nothing
go vet ./...                                    # says nothing
go test -race ./...                             # the worker, the router and the lock
(cd cmd/vero && go test ./...)                  # the vero command, about four minutes
(cd cmd/vero-repo && go test ./...)             # the packaging
(cd kit && go test ./...)                       # the kit
(cd bindings/python && python3 -m unittest)     # the Python binding, against a real worker
swift build                                     # the Swift package compiles
go test -run Wasm .                             # the WASI worker, under wasmtime
GOOS=js GOARCH=wasm go test -run InThisProcess \
    -exec="$(go env GOROOT)/lib/wasm/go_js_wasm_exec" .   # the in-process worker, in node
```

The WASI test runs only when wasmtime is installed, and the last command
needs node.

The following slower commands are for a change to a binding, a starter or
the protocol. They were not run for this page, because they build every
starter, start simulators or boot an emulated virtual machine.

```bash
scripts/test-starters.sh        # vero new from this checkout, with each front end built
scripts/test-bindings.sh        # cancellation in the Swift and C# bindings
scripts/run-ios.sh --test       # the Go tests in the iOS Simulator
scripts/run-plan9.sh --test     # the Go tests on 9front, in an emulated VM
```

The Plan 9 run takes a few minutes. It is the only test of the file lock
that uses Plan 9's exclusive-use bit rather than `flock`.

Three tests have conditions:

- The Swift generator's test in `cmd/vero` builds against a checkout whose
  folder is named `vero`, because SwiftPM names a package after its folder.
- `TestTheLabNamesEveryTarget` fails when Go adds a target that the table
  in [the lab](docs/lab.md) lacks. Add the target to the table.
- `TestTheDocsLinksWork` fails when a relative link in any Markdown page,
  this one included, names a missing file or heading.

To test an app made with vero, rather than vero itself, see
[Test the app](docs/test-the-app.md).

## Limitations

- **Everything is built on a Mac with Apple silicon.** The command, the
  cross-compilation, the virtual machines and the notarisation all assume
  one. A developer without such a Mac cannot build or release.
- **Each system has its own front end.** The worker is written once, but
  the windows are written in SwiftUI, in Python with GTK 4, and in C# with
  WPF. A change to what a window shows is made in each front end.
- **The worker cannot use cgo.** A Go package that needs C does not build
  for every system, so such code must stay behind a build tag.
- **The whole state is sent on every change.** vero sends the whole state
  to every window each time its JSON changes. A large state is therefore
  encoded and sent again for every small change. Data that is too large
  for that, such as a long list, is better fetched on request through
  `vero.Handle`.
- **A handler holds the state's lock.** While a handler that changes the
  state runs, no other such request is answered. Slow work must run in a
  goroutine of its own and write its result back with `state.Do`.
- **The lab is not tested by `vero ship`.** Android, iOS, the browser, WASI
  and Plan 9 are packaged by `vero release`, but they are not installed,
  tested or recorded. The worker builds for Solaris and AIX, and nothing
  has been run on either.
- **DragonFly and illumos are slow to test.** They run in emulated virtual
  machines, so their part of a full run takes the longest.
- **A lost signing key stops updates.** The first release makes the key
  with which installed copies check updates. If the key is lost, those
  copies never update again, so it must be backed up.

## Licence

vero is released under the MIT licence. The terms are in
[LICENSE](LICENSE).
