# bsv-model-download

Download an open-weight AI model stored on the BSV blockchain.

The script reads the model's manifest from the BSV blockchain. It downloads the file pieces from the blockchain over HTTPS through public BSV gateways and APIs. It requests pieces from several services in parallel and tries another service if one fails. It checks each piece and each complete file against the SHA-256 hashes in the manifest. Files keep their original names and folder structure from the source repository. Run the same command again to resume an interrupted download.

## Install

macOS and Linux (Python 3.8 or later, nothing else to install):

```sh
curl -fLO https://github.com/bitcoinsv-data/bsv-model-download/releases/latest/download/bsv-model-download.py
```

If your system doesn't have curl, you can use wget:

```sh
wget -O bsv-model-download.py https://github.com/bitcoinsv-data/bsv-model-download/releases/latest/download/bsv-model-download.py
```

To check your Python version, run `python3 --version`. If Python is missing, install it from [python.org](https://www.python.org/downloads/) or with your system's package manager.

Windows 10 (version 1803 or later) and Windows 11 (nothing else to install):

```powershell
curl.exe -fLO https://github.com/bitcoinsv-data/bsv-model-download/releases/latest/download/bsv-model-download.ps1
```

## Usage

```sh
python3 bsv-model-download.py list
python3 bsv-model-download.py download Qwen/Qwen3-0.6B-GGUF
python3 bsv-model-download.py download Qwen/Qwen3-0.6B-GGUF Qwen3-0.6B-Q8_0.gguf
```

On Windows:

```powershell
powershell -ExecutionPolicy Bypass -File bsv-model-download.ps1 list
powershell -ExecutionPolicy Bypass -File bsv-model-download.ps1 download Qwen/Qwen3-0.6B-GGUF
powershell -ExecutionPolicy Bypass -File bsv-model-download.ps1 download Qwen/Qwen3-0.6B-GGUF Qwen3-0.6B-Q8_0.gguf
```

`list` shows the available models and their manifest IDs. `download` takes a model name or a manifest ID (TXID_VOUT). To download one file, add its path after the model name or manifest ID, as `--dry-run` (`-DryRun` on Windows) shows it.

Options for `download`:

| macOS and Linux | Windows | Description |
| --- | --- | --- |
| `--local-dir LOCAL_DIR` | `-LocalDir DIR` | folder for the files (default: the model name) |
| `--sha256 SHA256` | `-Sha256 HASH` | SHA-256 of the manifest, to check a manifest ID that is not in the list |
| `--server URL` | `-Server "URL,URL"` | use this server instead of the built-in list: an ordinals server, or a URL with `{txid}` that returns raw transactions, e.g. a BSV node: `http://127.0.0.1:8332/rest/tx/{txid}.bin`. For several servers, repeat `--server`, or on Windows separate them with commas. |
| `--dry-run` | `-DryRun` | list the files, sizes and SHA-256, then stop |
| `--verify-source` | `-VerifySource` | also compare every file with the source repository |

## Using your own BSV node

To download from your own BSV node instead of the public gateways and APIs, give its REST URL with `--server` (`-Server` on Windows). The script then reads the manifest and the pieces from the node only: it requests the raw transaction of each piece and extracts the piece from it.

The node must keep the full blockchain (not pruned), with the transaction index on (`txindex=1`) and the REST interface on (`rest=1`).

```sh
python3 bsv-model-download.py download Qwen/Qwen3-0.6B-GGUF --server 'http://127.0.0.1:8332/rest/tx/{txid}.bin'
```

On Windows:

```powershell
powershell -ExecutionPolicy Bypass -File bsv-model-download.ps1 download Qwen/Qwen3-0.6B-GGUF -Server "http://127.0.0.1:8332/rest/tx/{txid}.bin"
```

`127.0.0.1:8332` is a node on the same computer, on its default port. For a node on another computer, use that computer's address, and allow your computer on the node with `rpcallowip`. The REST interface has no password, so allow only computers you trust.

## Checksums

Each release includes `SHA256SUMS`. To check the script, download `SHA256SUMS` into the same folder:

```sh
curl -fLO https://github.com/bitcoinsv-data/bsv-model-download/releases/latest/download/SHA256SUMS
```

Then, on Linux:

```sh
sha256sum -c SHA256SUMS --ignore-missing
```

On macOS:

```sh
shasum -a 256 -c SHA256SUMS --ignore-missing
```

On Windows, the last command prints `True` when the script matches:

```powershell
curl.exe -fLO https://github.com/bitcoinsv-data/bsv-model-download/releases/latest/download/SHA256SUMS
(Get-FileHash bsv-model-download.ps1).Hash -eq (Select-String -SimpleMatch bsv-model-download.ps1 SHA256SUMS).Line.Split(' ')[0]
```

## Network access

Downloading the script: `github.com`, `release-assets.githubusercontent.com`.

Running the script: `ordinals.gorillapool.io`, `ordfs.network`, `api.1sat.app`, `app.reactonchain.com`, `anvil.sendbsv.com`, `ord-rtr-bsv.com`, `api.whatsonchain.com`, `satoshi.io`, `api.ordnet.io`, `junglebus.gorillapool.io`. With `--server`, only the servers you give. With `--verify-source`, also `huggingface.co`.

Behind a proxy, set the `HTTPS_PROXY` environment variable; both scripts use it.

## License

MIT
