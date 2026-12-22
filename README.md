# StepX — On-premise edition

Install StepX on your own server. Everything runs on a single machine; your data stays on it.

## Requirements
- A Linux server: Ubuntu 22.04 / 24.04 / 26.04 or Debian 12 / 13, x86-64 or ARM64 CPU, with `sudo`.
- Internet access to activate the licence, pull Kubernetes and the data stores, and receive updates.
- RAM/CPU/disk details and the full steps: see `install_guide.html`.

## Install
```bash
curl -fLO https://raw.githubusercontent.com/nvtuehcmus/stepx-onprem-installer/main/install.sh
sudo bash install.sh
```

`install.sh` downloads the kit for this machine's CPU from the latest release, checks its SHA-256, then installs.
To check the machine first without changing anything: `sudo bash install.sh --check`.

### Offline install (optional)
Download the kit for your CPU from the **Releases** page into the same folder as `install.sh`:
- `uname -m` prints `x86_64` → `stepx-<release>-amd64.tar`
- `uname -m` prints `aarch64` → `stepx-<release>-arm64.tar`

then run `sudo bash install.sh` (it uses the kit beside it instead of downloading).

## Licence
StepX issues the activation key. Until it is activated, the installation does not run the AI features.

## Updates
In the portal: the **Update** button. For the command line, and for when the portal is unreachable: see `install_guide.html`.

## Uninstall
`uninstall.sh` removes StepX **completely**: the application, all its data, every key, the backups and the logs.
Nothing can be recovered afterwards. To keep the data, first run `sudo stepx backup` and copy the file to another machine.

```bash
curl -fLO https://raw.githubusercontent.com/nvtuehcmus/stepx-onprem-installer/main/uninstall.sh
sudo bash uninstall.sh
```

It lists what it is about to delete, and starts only after you type `delete everything`.
To keep the backups and the logs: `sudo bash uninstall.sh --keep-backups`.

- Only what StepX put on the machine goes. Your own files, firewall rules and swap stay as they were, and it refuses to
  run where there is a Kubernetes that StepX did not install.
- The licence key stays tied to the removed installation until StepX frees it.
- Deleting is not wiping: before you give the disk to somebody else, erase it.

## Safety
- `install.sh` pins the kit's SHA-256 and refuses any other kit — so `install.sh` is the only file you need to obtain from here.
- The manifest inside the kit is Ed25519-signed; an installed machine verifies the signature before every update.
- The kit contains **no** source code, source maps, or StepX secrets.
