# Standalone manager (`org.tvroot.manager`)

The on-TV manager as an ordinary app with its own app id: you open it from
the Apps list, nothing in the firmware launches it, and
`com.samsung.tv.ghservice` stays stock. It is the same four pages (`STATUS`,
`MODULES`, `LOGS`, `PAIRING`) built without the root chain, so it needs
another boot path for root: the
[AT-HUB hook](../../modules/at-hub-persistence/README.md).

Why bother: a manager squatting `ghservice` is launched by Samsung's
`ghdaemon` at every boot **and every 8 hours** after it, so its window keeps
appearing over whatever is on screen.

Measured on an S95F (`T-RSMFDEUC-0090`, Tizen 9). Nothing here has been run
on another model.

## Build

```sh
TV_FRAMEWORK_DIR=/path/to/dotnet.tizen/framework \
  dotnet build boot-agent/boot-agent.csproj -c Release \
    -p:Standalone=true -p:TvTfm=net6.0
```

`Standalone=true` defines `STANDALONE` (no chain, see `RunStandalone`) and
names the assembly `org.tvroot.manager`. `TvTfm` overrides the target
framework; the S95F ships a net6.0 framework, older TVs keep the
`netcoreapp3.1` default.

## Install

Root is required, so the hook (or the squat) must already work. Put these
four files in one directory on the TV, byte-exact (base64, see the
[hook README](../../modules/at-hub-persistence/README.md#deploying-files-through-the-host-cli)):

- `org.tvroot.manager.dll` and `org.tvroot.manager.runtimeconfig.json` from the build
- `tizen-manifest.xml` from this directory
- `icon.png`: a copy of [`docs/assets/tvroot-manager-icon.png`](../../docs/assets/tvroot-manager-icon.png)
  (binary files are only allowed under `docs/assets/`), or any PNG of your own

then, as root:

```sh
cat install.sh | SRC=<that directory> sh
```

and **reboot**. The app cannot start before that: `pkginfo-server`, amd and
the app catalogue all load their databases at boot, and
`systemctl restart pkgmgr-info.service` is refused on this firmware.

`cat uninstall.sh | sh` removes everything again. `install.sh` copies the
three databases it writes to into
`/opt/usr/share/selfroot/backups/manager-standalone/` on its first run.

## What the installer has to be replaced with

`tpk-backend` is on the TV and has the root-only modes used for factory
apps (`-y <pkgid>`, `--preload-rw`, `--skip-check-reference`), but all of
them stop at `Unsigned applications can not be installed`. `install.sh`
does the installer's steps by hand instead:

| Step | Installer step | Without it |
| --- | --- | --- |
| App files under `/opt/usr/apps/<id>`, owner 201 | unpack | nothing to run |
| `security-manager-cmd --manage-apps a`, platform level | `StepRegisterSecurity` | no Smack label, rules or cynara privileges |
| Rows in `.pkgmgr_parser.db` | `StepRegisterApplication` | "not available for the user" |
| `internal/default/platform` in `package_privilege_info` | (from the signature level) | process exits at once: `dotnet-launcher-inhouse` checks the package's privilege list (`HasPlatformPrivilege` in `libdotnet_plugin.so`) |
| `apps_rw/<id>` with `data`, `cache` and symlinks | `StepCreateStorageDirectories`, `StepCreateGlobalAppSymlinks` | process exits at once |
| Entry in `.webappservice.db` (`widgetinfo`) + icon | installer signal to WAS | runs, but is not in the Apps list |

The catalogue entry is cloned from an existing sideloaded (`install_type =
'user'`) app, because those rows carry several undocumented fields. On a TV
with no sideloaded app that step is skipped and the manager is opened with
`app_launcher -u 5001 -s org.tvroot.manager`.

A root-agent session has its own mount namespace with a stub `/etc/passwd`;
`security-manager-cmd` fails there, so the scripts run it through
`nsenter -t 1 -m` when they detect that.

## What the manager needs from the boot runner

It runs as `User::Pkg::org.tvroot.manager` and can only write and read
`User::App::Shared` objects. The hook's `runner.sh` therefore labels the
marker directories (not only the existing markers) and the module logs, and
honors safe mode (`selfroot-ui/safe-mode` or
`/opt/usr/share/selfroot/safe-mode`: every module, the bridge included, is
skipped for that boot).

## Not done

- No `on-boot` variant: this app is the UI only.
- Updating the manager means replacing `bin/org.tvroot.manager.dll`; there
  is no version check.
- Whether WAS keeps a hand-added catalogue entry across its server syncs
  has only been observed over one reboot.
