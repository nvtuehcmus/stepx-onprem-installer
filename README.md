# StepX — On-premise edition

Install StepX on your own server. Everything runs on a single machine; your data stays on it.

## Requirements
- A Linux server: Ubuntu 22.04 / 24.04 / 26.04 or Debian 12 / 13, x86-64 or ARM64 CPU, with `sudo`.
- Internet access to activate the licence, pull Kubernetes and the data stores, and receive updates.
- RAM/CPU/disk details and the full steps: see `install_guide.html`.

## Install
1. Download `install.sh` from this repository (**Code → Download**, or the **Releases** page).
2. Run:

   ```bash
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

## Safety
- `install.sh` pins the kit's SHA-256 and refuses any other kit — so `install.sh` is the only file you need to obtain from here.
- The manifest inside the kit is Ed25519-signed; an installed machine verifies the signature before every update.
- The kit contains **no** source code, source maps, or StepX secrets.
