---
name: bsv-model-download
description: Download open-weight AI models stored on the BSV blockchain with the bsv-model-download script. Use when the user wants a model from the BSV blockchain.
---

# bsv-model-download

Download an open-weight AI model stored on the BSV blockchain.

The script reads the model's manifest from the BSV blockchain. It downloads the file pieces from the blockchain over HTTPS through public BSV gateways and APIs. It checks each piece and each complete file against the SHA-256 hashes in the manifest. Files keep their original names and folder structure from the source repository.

## Install

macOS and Linux (Python 3.8 or later, nothing else to install):

```sh
curl -fLO https://github.com/bitcoinsv-data/bsv-model-download/releases/latest/download/bsv-model-download.py
```

If your system doesn't have curl, you can use wget:

```sh
wget -O bsv-model-download.py https://github.com/bitcoinsv-data/bsv-model-download/releases/latest/download/bsv-model-download.py
```

To check your Python version, run `python3 --version`. If Python is missing, ask the user, then install it from python.org or with your system's package manager.

Windows 10 (version 1803 or later) and Windows 11 (nothing else to install):

```powershell
curl.exe -fLO https://github.com/bitcoinsv-data/bsv-model-download/releases/latest/download/bsv-model-download.ps1
```

## Before you start

Run `list`. If the user has not named a model, ask which one they want. Run the dry run below. It shows each file's size in bytes. Tell the user the total size and the folder the files will be saved in. Download only after the user agrees. Ask before installing software or changing system settings. Leave at least 20 GB free on the drive; never fill the disk.

## Usage

On macOS and Linux:

```sh
python3 bsv-model-download.py list
python3 bsv-model-download.py download MODEL --dry-run
python3 bsv-model-download.py download MODEL
```

On Windows:

```powershell
powershell -ExecutionPolicy Bypass -File bsv-model-download.ps1 list
powershell -ExecutionPolicy Bypass -File bsv-model-download.ps1 download MODEL -DryRun
powershell -ExecutionPolicy Bypass -File bsv-model-download.ps1 download MODEL
```

`MODEL` is a model from the list, e.g. Qwen/Qwen3-0.6B-GGUF, or a manifest ID (TXID_VOUT). `list` shows the available models and their manifest IDs. `--dry-run` (`-DryRun` on Windows) lists the files, sizes and SHA-256, then stops. The files are saved inside the current folder, in a folder named after the part of the model name after the slash (Qwen3-0.6B-GGUF for Qwen/Qwen3-0.6B-GGUF). To use another folder, add `--local-dir DIR` (`-LocalDir DIR` on Windows). To download only some files, add their paths after the model name, as `--dry-run` shows them. Run `download --help` (`-Help` on Windows) for every option.

Large models take a long time to download. Run the download in the background or without a time limit, and wait for it to finish. When the output is not a terminal, the script shows no progress line. It prints `FILE: OK` when each file is checked, then a last line that starts with `Done:`. Run the same command again, from the same folder, to resume an interrupted download.
