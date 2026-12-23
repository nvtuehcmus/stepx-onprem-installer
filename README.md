# StepX — On-premise edition

Install StepX on a machine of your own. Everything runs on that one machine, and your data stays on it.

## What gets installed

You download one small script. It fetches the kit for your CPU from the latest release here, checks its SHA-256, and sets up:

- **StepX**: the server, the portal, the chat widget and the admin page, in one container.
- **The data stores**: PostgreSQL, MongoDB, Qdrant, Redis and SeaweedFS.
- **k3s**, a small Kubernetes: it keeps all of that running and starts it again with the machine.
- **The command `stepx`**: status, logs, backup, restore, update, uninstall.

On a Mac all of it lives in one Docker container.

## Requirements

|        | Linux                                                                 | Mac                                        |
| ------ | --------------------------------------------------------------------- | ------------------------------------------ |
| System | Ubuntu 22.04, 24.04, 26.04 or Debian 12, 13, with `sudo`              | Apple chip, M1 or newer                    |
| CPU    | x86-64 with AVX, or ARM64 from ARMv8.2-A. 2 cores, 4 advised          | 2 cores for Docker, 4 advised              |
| RAM    | 8 GB, 16 GB advised                                                   | 16 GB, 8 GB of them for Docker             |
| Disk   | 25 GB free, 80 GB advised, SSD                                        | 25 GB free, 80 GB advised                  |
| Also   | a server or virtual machine of its own, without another Kubernetes    | Docker Desktop or Rancher Desktop, running |

The install downloads a little over 1 GB from GitHub and Docker Hub.

There is no installer for Windows yet. On a Windows Server, create an Ubuntu virtual machine in Hyper-V.

## Install

On Linux:

```bash
curl -fLO https://raw.githubusercontent.com/nvtuehcmus/stepx-onprem-installer/main/install.sh
sudo bash install.sh
```

On a Mac, without `sudo`:

```bash
curl -fLO https://raw.githubusercontent.com/nvtuehcmus/stepx-onprem-installer/main/install_mac.sh
bash install_mac.sh
```

To look first whether the machine will do, without changing anything, add `--check`. If the install breaks off, run the same command again: it goes on from where it stopped.

### Without fetching the kit

Download the files for your machine from the **Releases** page into the folder of the script. It then uses those:

- Linux, `uname -m` prints `x86_64`: `stepx-<release>-amd64.tar`
- Linux, `uname -m` prints `aarch64`: `stepx-<release>-arm64.tar`
- Mac: `stepx-<release>-arm64.tar` and `stepx-box-<release>-arm64.tar.gz`

k3s and the data stores still come from the internet.

## After the install

The installer ends with the password of the admin page. It is shown only once.

The admin page opens on that machine only, at `http://127.0.0.1:8780`, name `admin`. For a server without a screen, run this on your own computer, leave it open, and use that address there:

```bash
ssh -N -L 8780:127.0.0.1:8780 -L 8781:127.0.0.1:8781 you@your-server
```

On the admin page, set the **address** where people open StepX, choose the **AI** and type its API key, and make a link for the **owner** to set their password. Every step is in `install_guide.html` (in Vietnamese).

## Licence

Every feature works without a licence key. The portal and the chat widget then say that StepX is not activated. StepX issues the key; type it on the admin page, page **Licence**.

## Updates

- With an active licence: the admin page, page **Updates**, shows a newer release and installs it.
- Otherwise: download `install.sh` again (on a Mac `install_mac.sh`) and run it the same way. The data stays.

## Uninstall

`uninstall.sh` removes StepX **completely**: the application, all its data, every key, the backups and the logs. Nothing can be recovered afterwards. To keep the data, first run `sudo stepx backup` and copy the file to another machine.

```bash
curl -fLO https://raw.githubusercontent.com/nvtuehcmus/stepx-onprem-installer/main/uninstall.sh
sudo bash uninstall.sh
```

It lists what it is about to delete, and starts only after you type `delete everything`. To keep the backups and the logs: `sudo bash uninstall.sh --keep-backups`.

On a Mac it is `stepx uninstall --everything`, or `stepx uninstall` to keep the backups.

- Only what StepX put on the machine goes. Your own files, firewall rules and swap stay as they were, and it refuses to run where there is a Kubernetes that StepX did not install.
- The licence key stays tied to the removed installation until StepX frees it.
- Deleting is not wiping: before you give the disk to somebody else, erase it.

## Safety

- `install.sh` and `install_mac.sh` know the SHA-256 of their files and refuse any other, so the script is the only file you need to obtain from here.
- The manifest inside the kit is signed with Ed25519. An installed machine verifies the signature before every update.
- The kit contains **no** source code, source maps or StepX secrets.

## Terms of use

StepX is proprietary software, a product of Tecurix. You may install and run it
as described above; you may not copy, redistribute or reverse-engineer it. The
full terms, in Vietnamese and English, are in [LICENSE](LICENSE).
