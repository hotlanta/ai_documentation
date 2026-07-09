# Local AI Documentation Workflow with OpenCode — Setup Guide

![Local AI documentation workflow](images/local_ai_doc_workflow_architecture.svg)

This guide covers the complete setup for an offline AI agent that can convert docx files to Asciidoc, check for correct Asciidoc syntax,lint AsciiDoc files against Vale style rules and edit them in place, and add manage the files in Git by adding a git commit with appropriate message. 

The stack is the following:

- **Ollama** (local LLM runtime, running in Docker Desktop)
- **OpenCode** (AI coding agent, running in WSL)
- **Vale-MCP** (linter MCP server, already cloned)
- **filesystem-mcp-server** (file read/write MCP server, to be cloned)
- **mcp-server-git** (git operations MCP server, to be cloned/installed)
- **Writing-style + AsciiDoc skills + Asciidoc conversion skill** (loaded automatically by OpenCode)

All repos live under `D:\hotlanta_git\`. All AsciiDoc source files live under
`D:\hotlanta_git\asciidoc-conversion\sources\`. The Vale config and rules live at
`D:\hotlanta_git\vale_linter\`.

---

## Prerequisites

Before you begin, install the following on Windows:

| Tool | Version | Purpose |
|---|---|---|
| Docker Desktop | Latest | Runs Ollama and Open WebUI containers |
| WSL 2 (Ubuntu 24.04 recommended) | Built into Windows 11 | Runs OpenCode |
| Node.js 20 LTS or higher | LTS | Builds filesystem-mcp-server; runs Vale-MCP |
| Git | Latest | Clones repos |
| uv (Python package manager) | Latest | Runs mcp-server-git (Python-based) |

### Install WSL 2

Open PowerShell as Administrator and run:

```powershell
wsl --install -d Ubuntu
```

Reboot when prompted. On next login, Ubuntu will finish installing and prompt
you to create a Linux username and password. Then confirm WSL 2 is active:

```powershell
wsl --set-default-version 2
wsl -l -v
```

You should see `VERSION 2` next to your Ubuntu distro.

### Install Node.js (in WSL)

```bash
curl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash -
sudo apt-get install -y nodejs
node --version   # should print v20.x.x or higher
```

### Install uv (in WSL, for Git-MCP)

```bash
curl -LsSf https://astral.sh/uv/install.sh | sh
source $HOME/.local/bin/env
uv --version
```

### Install Docker Desktop

Download and install from [docker.com/products/docker-desktop](https://www.docker.com/products/docker-desktop/).
During setup, make sure **"Use WSL 2 based engine"** is selected in
Settings → General. This lets Docker containers communicate naturally with WSL.

#### Optimize Docker Desktop

In Docker Desktop, go to Settings->Resources->WSL integration, click Enable integration with my default WSL distro and use slider to Enable integration with additional distros: Ubuntu

Edit your C:Users/<username></username>/.wslconfig file based on your system. I used the following:

```
[wsl2]
memory=12GB
processors=12
swap=4GB
localhostForwarding=true
```

---

## Should you use the WSL installation method?

Short answer: **yes**, and this guide uses it throughout.

The OpenCode docs say WSL is the recommended path on Windows for good reason.
Several of OpenCode's features (terminal control sequences, file-watcher events,
Unix socket communication with MCP servers) work more reliably under a Linux
process than under a native Windows one. The practical difference in day-to-day
use is small, but you will spend less time debugging edge cases.

The alternatives and their trade-offs:

- **Chocolatey / Scoop / npm global on Windows native** — works, but MCP
  stdio servers can be unreliable when mixing Windows and Linux path separators
  in the same session. Use this only if you cannot enable WSL.
- **Docker container** (`docker run ghcr.io/anomalyco/opencode`) — fully
  isolated, but you lose direct filesystem access to `D:\hotlanta_git\` without
  careful volume mounting, and the TUI rendering can degrade in some terminals.
- **WSL + OpenCode server mode** — the setup in this guide. OpenCode runs its
  TUI inside WSL; you access your Windows files through `/mnt/d/`. All MCP
  servers also run in WSL via the same process tree, which avoids any
  Windows/Linux IPC friction.

One practical note: when OpenCode runs in WSL, your Windows paths become
`/mnt/d/hotlanta_git/...` inside the Linux environment. The `opencode.json`
config in this guide uses WSL-style paths (`/mnt/d/...`) throughout, since
Windows-style paths (`D:/...`) can cause MCP server launch failures when Node.js
is spawned from a Linux process. Use `/mnt/d/` paths consistently in
`opencode.json` to avoid this.

---

## Step 1 — Run Ollama in Docker Desktop

### Why Docker for Ollama?

Running Ollama in Docker keeps the model runtime isolated and restartable
without touching your Windows system environment. Docker Desktop on Windows
with WSL 2 does not expose GPU acceleration to Ollama containers directly —
if you have an NVIDIA GPU and want GPU inference, see the note below.
CPU-only inference still works and is adequate for editing and linting tasks
on smaller models.

### Start the Ollama container

If you don't already have an Ollama container, open PowerShell or Windows Terminal and run:

```powershell
docker run -d `
  --name ollama `
  -v ollama:/root/.ollama `
  -p 11434:11434 `
  ollama/ollama
```

Flags explained:

- `-d` — run in the background
- `--name ollama` — gives the container a stable name for later `exec` commands
- `-v ollama:/root/.ollama` — persists downloaded models to a named Docker
  volume so they survive container restarts
- `-p 11434:11434` — exposes the Ollama API on `localhost:11434`, which is
  where OpenCode will look for it

Verify it is running:

```powershell
docker ps
# You should see ollama/ollama in the list with status "Up"
```

Test the API:

```powershell
curl http://localhost:11434
# Expected output: "Ollama is running"
```

**Note:** If you are having resource constraints and/or a non-NVIDIA GPU, it might be better to install and run Ollama natively and not use Docker Desktop.

### Pull a model

OpenCode requires a model that supports **tool calling** and has a context
window of at least 64k tokens. The default Ollama context of 4k will not work.

Example options:

| Model | Size | Tool calling | Notes |
|---|---|---|---|
| `qwen2.5-coder:7b` | ~5 GB | ✅ | Best starting point on 8–16 GB RAM |
| `qwen3-coder:8b` | ~6 GB | ✅ | Stronger at agentic tasks |
| `qwen3:8b` | ~6 GB | ✅ | Good general reasoning |
| `qwen3-coder:30b` | ~20 GB | ✅ | Needs 24+ GB RAM |

Pull your chosen model:

```powershell
docker exec -it ollama ollama pull qwen2.5-coder:7b
```

This downloads the model into the `ollama` Docker volume. The download is
several gigabytes — it runs once and is cached for all future starts.

### Bake a high-context variant (required)

Ollama defaults to a 4k context window even for models that support much more.
Tool calls fail silently at 4k because the schema alone exceeds the budget.
You must create a saved variant with a larger context using a Modelfile.

A Modelfile is an Ollama concept — similar syntax to a Dockerfile but completely
different. It is not a Docker image layer; it creates a new entry in `ollama list`.

In PowerShell, navigate to your project directory and create the Modelfile:

```powershell
cd D:\hotlanta_git\ai_documentation
New-Item Modelfile -ItemType File
notepad Modelfile
```

Add these two lines, then save and close Notepad:

```
FROM qwen2.5-coder:7b-instruct-q4_K_M
PARAMETER num_ctx 16384
```

Copy the Modelfile into the Ollama container and build the variant:

```powershell
docker cp Modelfile ollama:/tmp/Modelfile
docker exec -it ollama ollama create qwen2.5-coder:7b-instruct-16k -f /tmp/Modelfile
```

Verify it appears in your model list:

```powershell
docker exec -it ollama ollama list
```

You should see `qwen2.5-coder:7b-instruct-16k` alongside the original.

Use `qwen2.5-coder:7b-instruct-16k` (not the base name) everywhere in your
OpenCode config from here on.

**To delete a variant** (for example if you created one with the wrong context size):

```powershell
docker exec -it ollama ollama rm qwen2.5-coder:7b-instruct-16k
```

**Note on context size:** 16384 tokens uses roughly 1–1.5 GB of additional RAM
on top of the model's base weight (~4.7 GB). This is comfortable on 16 GB RAM
and sufficient for OpenCode's tool-call schema plus several pages of AsciiDoc
content. If you later need more headroom, rebuild with `num_ctx 32768` — that
uses 2–3 GB additional RAM.

### GPU acceleration (optional, NVIDIA only)

Docker Desktop with WSL 2 does not expose NVIDIA GPUs to containers by default.
To enable it:

1. Install the [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/install-guide.html) inside WSL.
2. Restart Docker Desktop.
3. Replace the `docker run` command above with:

```powershell
docker run -d `
  --name ollama `
  --gpus all `
  -v ollama:/root/.ollama `
  -p 11434:11434 `
  ollama/ollama
```

Verify GPU is visible:

```powershell
docker exec -it ollama nvidia-smi
```

### Keep the container running across reboots

```powershell
docker update --restart unless-stopped ollama
```

This makes Docker Desktop restart the Ollama container automatically whenever
Docker starts.

---

## Step 2 — Install OpenCode in WSL

Open a WSL terminal (search "Ubuntu" in Start, or run `wsl -d Ubuntu` from PowerShell).

### Install OpenCode

```bash
curl -fsSL https://opencode.ai/install | bash
```

Then restart your shell or source your profile:

```bash
source ~/.bashrc
opencode --version
```

### Install the OpenAI-compatible provider adapter

OpenCode uses the AI SDK to talk to Ollama. The adapter package is installed
locally per-project or globally:

```bash
npm install -g @ai-sdk/openai-compatible
```

### Initialize OpenCode for your project

Navigate to your AsciiDoc sources directory through the WSL mount path:

```bash
cd /mnt/d/hotlanta_git/asciidoc-conversion
opencode
```

Inside OpenCode, run:

```
/init
```

This analyzes the project and creates an `AGENTS.md` file in the project root.
Commit it to git — it helps OpenCode understand the project structure on future
sessions.

---

## Step 3 — Clone and build filesystem-mcp-server

Clone into your WSL home directory — not the Windows drive. Cloning into
`/mnt/d/` causes `chmod` failures and npm permission errors because NTFS does
not support Linux file permissions.

```bash
cd ~
git clone https://github.com/cyanheads/filesystem-mcp-server.git
cd filesystem-mcp-server
npm install
```

Do not use `npm run build` — it picks up the Windows `tsc` binary via PATH
leakage and fails. Build using the local TypeScript binary directly:

```bash
node node_modules/typescript/bin/tsc
```

Verify the build output exists:

```bash
ls dist/index.js
```

You should see `dist/index.js`. The full WSL path is
`/home/YOUR_USERNAME/filesystem-mcp-server/dist/index.js` — use this in
`opencode.json`, not a Windows-style path.

The server confines all file access to the directory you set in
`FS_BASE_DIRECTORY`. It will refuse reads and writes outside that path.
For this workflow, `FS_BASE_DIRECTORY` is set to
`/mnt/d/hotlanta_git/asciidoc-conversion/sources` — the agent can only touch
`.adoc` files under that folder.

No further configuration is needed. The server starts on-demand when OpenCode
launches it as a child process.

---

## Step 4 — Set up Git-MCP

The official Anthropic `mcp-server-git` is a **Python package**, not a Node.js
package. It is installed and run with `uvx` (from the `uv` Python manager
installed in Prerequisites), not cloned as a repo.

### Install via uvx (recommended)

No cloning needed. `uvx` downloads and caches it on first use:

```bash
uvx mcp-server-git --help
```

If that prints usage information, the server is ready. OpenCode will invoke it
the same way via the `command` array in `opencode.json`.

### Alternative: Node.js-only option

If you prefer not to install `uv`, use the community TypeScript port instead:

```bash
npm install -g @mseep/git-mcp-server
```

Then update the `git` entry in your `opencode.json` to:

```jsonc
"git": {
  "type": "local",
  "command": ["mcp-server-git", "--repository", "D:/hotlanta_git"],
  "enabled": true
}
```

The uvx approach is preferred because the official server is maintained alongside
the MCP spec and handles all standard git tools (status, diff, log, commit,
branch, etc.).

---

## Step 5 — Configure Vale-MCP

Vale-MCP is already cloned at `D:\hotlanta_git\Vale-MCP\`. You only need to
build it if the `build/` directory does not exist:

```bash
cd /mnt/d/hotlanta_git/Vale-MCP
ls build/index.js 2>/dev/null || (npm install && npm run build)
```

Vale itself must be installed separately — Vale-MCP is a wrapper that calls the
Vale binary, not a reimplementation of it.

### Install Vale in WSL

```bash
sudo snap install vale
```

After snap installs Vale, `/snap/bin` may not be on your PATH yet. Add it
permanently:

```bash
echo 'export PATH="$PATH:/snap/bin"' >> ~/.bashrc
source ~/.bashrc
vale --version
```

Or via the official install script if snap is unavailable:

```bash
curl -sfL https://install.goreleaser.com/github.com/errata-ai/vale.sh | sh
sudo mv ./bin/vale /usr/local/bin/
```

### Verify Vale finds your config

```bash
cd /mnt/d/hotlanta_git/vale_linter
vale --config=.vale.ini .
```

If Vale reports style warnings or errors, the config and styles are working.
If it reports "no files found," add a test `.adoc` file or run Vale against a
specific path.

No further setup is needed for Vale-MCP. The `VALE_CONFIG_PATH` environment
variable in `opencode.json` points it directly at your `.vale.ini`.

---

## Step 6 — Configure OpenCode

Create or edit the global OpenCode config. In WSL:

```bash
mkdir -p ~/.config/opencode
nano ~/.config/opencode/opencode.json
```

Paste the following (replace `YOUR_USERNAME` with your WSL username, e.g. `ericszegedi`):

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
   "instructions": "Only load skills and call MCP tools explicitly requested in the prompt. Do not proactively load reference files from a skill unless the task requires them. When linting, use the Vale MCP tool only. When editing files, use the filesystem tool only. Do not call the Git MCP tool unless the prompt explicitly asks for a commit or diff.",

  // --- Model ---
  "provider": {
    "ollama": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "Ollama (local)",
      "options": {
        "baseURL": "http://localhost:11434/v1"
      },
      "models": {
        "qwen2.5-coder:7b-instruct-16k": {
          "name": "Qwen2.5 Coder 7B 16k",
          "tools": true
        },
        "qwen3:4b-asciidoc-review": {
          "name": "Qwen3 4B AsciiDoc Review",
          "tools": true
        },
        "qwen2.5-coder:7b-asciidoc-review": {
          "name": "Qwen2.5 Coder 7B AsciiDoc Review",
          "tools": true
        }
      }
    }
  },
  "model": "ollama/qwen2.5-coder:7b-asciidoc-review",

  // --- MCP servers ---
  // All paths use WSL-style /mnt/d/ — Windows-style D:/ paths cause
  // MCP server launch failures when Node.js is spawned from WSL.
  "mcp": {
    "vale": {
      "type": "local",
      "command": [
        "node",
        "/mnt/d/hotlanta_git/Vale-MCP/build/index.js"
      ],
      "environment": {
        "VALE_CONFIG_PATH": "/mnt/d/hotlanta_git/vale_linter/.vale.ini"
      },
      "enabled": true
    },
    "git": {
      "type": "local",
      "command": [
        "/home/YOUR_USERNAME/.local/bin/uvx",
        "mcp-server-git",
        "--repository",
        "/mnt/d/hotlanta_git"
      ],
      "enabled": true
    },
    "filesystem": {
      "type": "local",
      "command": [
        "node",
        "/home/YOUR_USERNAME/filesystem-mcp-server/dist/index.js"
      ],
      "environment": {
        "FS_BASE_DIRECTORY": "/mnt/d/hotlanta_git/asciidoc-conversion/sources",
        "MCP_TRANSPORT_TYPE": "stdio",
        "MCP_LOG_LEVEL": "info"
      },
      "enabled": true
    }
  },

  // --- Permissions ---
  "permission": {
    "edit": "ask"
  }
}
```

Save and close the file.

### Verify provider connectivity

Inside OpenCode (run `opencode` from any directory), type:

```
/models
```

You should see `Ollama (local)` as a provider with your model listed under it.
Select it and send a short test message to confirm responses are coming back.

---

## Step 7 — Add skill files

OpenCode discovers skills from a fixed set of folder paths. For skills you want
available in every project on this machine, use the global location:

```
~/.config/opencode/skills/<skill-name>/SKILL.md
```

For skills specific to one repo, use:

```
<repo-root>/.opencode/skills/<skill-name>/SKILL.md
```

### Install the writing-style skill

First create the skills directory, then unzip the skill file into it:

```bash
mkdir -p ~/.config/opencode/skills
cd ~/.config/opencode/skills
unzip /mnt/c/Users/YOUR_USERNAME/Downloads/writing-style.skill
```

If the file is not in Downloads, locate it first:

```bash
ls /mnt/c/Users/YOUR_USERNAME/Downloads/
```

Verify the skill landed correctly:

```bash
ls ~/.config/opencode/skills/writing-style/
```

This produces:

```
~/.config/opencode/skills/
└── writing-style/
    ├── SKILL.md
    └── references/
        ├── hpe-rules.md
        ├── base-rules.md
        ├── additional-rules.md
        └── asciidoc-rules.md
```

The skill is immediately discoverable — no restart needed between sessions.

### Finding skill files in Windows File Explorer

Paste this path directly into the File Explorer address bar and press Enter:

```
\\wsl.localhost\Ubuntu\home\YOUR_USERNAME\.config\opencode\skills\
```

You will see the `writing-style` folder and can browse or add skills directly
from Windows without using the terminal.

### Verify skill discovery

Inside OpenCode, run:

```
/skills
```

You should see `writing-style` listed with its description. The skill is loaded
on demand: the agent sees the name and description in every session but only
reads the full file content when it calls the `skill` tool with that name.
This keeps idle token usage near zero.

### Adding future skills

Each new skill is a folder with a `SKILL.md` inside it. The folder name must
match the `name` field in the `SKILL.md` frontmatter and must be lowercase
alphanumeric with hyphens only (e.g., `api-docs`, `release-notes`).

For global skills (available everywhere):

```bash
mkdir -p ~/.config/opencode/skills/my-new-skill
# Place SKILL.md and any reference files inside that folder
```

For project-scoped skills (available only in one repo):

```bash
mkdir -p /mnt/d/hotlanta_git/asciidoc-conversion/.opencode/skills/my-new-skill
# Place SKILL.md inside that folder
```

Skills in project-scoped locations take precedence over global ones with the
same name. Reference files (like the `references/` subfolder in `writing-style`)
are not a formal OpenCode concept — they are plain markdown files that the
`SKILL.md` instructs the agent to load using the `read_file` tool. You can
use any folder structure inside a skill folder that makes sense for your content.

**Frontmatter requirements** — every `SKILL.md` must start with:

```yaml
---
name: your-skill-name
description: One sentence that tells the agent when to use this skill (max 1024 chars).
---
```

If the frontmatter is missing or the `name` field does not match the folder
name, OpenCode will silently skip the skill.

### Editing an existing skill

Two options depending on whether you prefer the terminal or File Explorer.

* Option 1 — Edit directly in File Explorer (easiest):
Paste this in the File Explorer address bar:

```
\\wsl.localhost\Ubuntu\home\ericszegedi\.config\opencode\skills\writing-style\references\
```

Open asciidoc-rules.md in any text editor (Notepad, VS Code, whatever you prefer), make your changes, and save. That's it — OpenCode picks up the change automatically on the next session, no restart needed.

* Option 2 — Edit in WSL terminal

```bash
nano ~/.config/opencode/skills/writing-style/references/asciidoc-rules.md
```

Make your changes, then Ctrl+O, Enter, Ctrl+X to save.
If you want to keep the .skill zip in sync (so you have a portable backup to share or reinstall from), re-zip it after editing:

---

## Day-to-day workflow

### Starting a session

1. Open Docker Desktop and confirm the `ollama` container is running (green dot in the container's list).
2. Open WSL (Ubuntu terminal). (search "Ubuntu" in Start, or run `wsl -d Ubuntu` from PowerShell)
3. Navigate to your project:

   ```bash
   cd /mnt/d/hotlanta_git/asciidoc-conversion
   opencode
   ```

4. OpenCode starts. The MCP servers (vale, git, filesystem) launch automatically
   as child processes — you do not need to start them manually.

   pick your model

   **Note**
   OpenCode supports the -m option.

    For example:
    ```
    opencode -m ollama/qwen3:4b-asciidoc-review
    ```
    or:

    ```
    opencode -m ollama/qwen2.5-coder:7b-instruct-16k
    ```

### Typical prompts for this workflow

Some tips to make the agent more efficient:

* To paste a prompt into the OpenCode window after using control-v, press Shift + Enter.

* When you name the tool explicitly, the agent skips the reasoning step of deciding which tool fits. Adding "don't use any other tools" or "only use the filesystem and Vale tools" at the end of a prompt is surprisingly effective at keeping the agent focused.
* 
* Multi-step prompts ("lint, fix, and commit") cause the agent to load more tools and more skill content. If token budget matters, split them.

* If you only need asciidoc-rules.md when working in asciidoc-conversion and never elsewhere, move it to a project-scoped skill instead of the global one

#### docx-to-asciidoc skill

```
Use the docx-to-asciidoc skill to convert sources/install-guide.docx to AsciiDoc. Save the output to sources/install-guide.adoc and give me a conversion report.
```

```
Use the docx-to-asciidoc skill to convert sources/release-notes.docx. The document has tracked changes already accepted and no text boxes. Save to sources/release-notes.adoc.
```

```
Use the docx-to-asciidoc skill to convert sources/api-reference.docx. After converting, run a full AsciiDoc structural validation pass and apply HPE style corrections before saving.
```

#### writing-style skill — HPE prose rules

```
Use the writing-style skill to review sources/config-guide.adoc for HPE prose style issues only. List all errors and warnings — don't edit the file yet.
```

```
Use the writing-style skill to fix all HPE style errors in sources/overview.adoc automatically. Flag warnings for my review and show me a before/after summary.
```

```
Use the writing-style skill to check this paragraph for HPE style issues:

"The administrator should ensure that all users will be able to utilize the new functionality prior to the end of the quarter."
```

#### writing-style skill — Microsoft, Google, proselint rules

```
Use the writing-style skill to check sources/quickstart.adoc for clichés, hedging language, and editorializing. List every instance with a suggested replacement.
```

```
Use the writing-style skill to review sources/release-notes.adoc for Oxford comma issues, heading punctuation errors, and unnecessary adverbs. Fix them all and save the file.
```

```
Use the writing-style skill to check sources/overview.adoc for gender-bias language including occupational terms. List every instance with a suggested neutral replacement.
```

#### writing-style skill — full combined pass

```
Use the writing-style skill to do a full review of sources/admin-guide.adoc — AsciiDoc structure, HPE prose style, and Microsoft/proselint rules. Apply all errors automatically, list warnings grouped by rule category, and save the corrected file.
```

```
Use the writing-style skill to review and correct sources/troubleshooting.adoc. After fixing, run Vale to confirm no remaining style violations, then commit the changes with an appropriate message.
```

#### Vale linting

```
Use the Vale MCP tool to lint sources/install-guide.adoc and list all errors and warnings grouped by severity.
```

```
Use the Vale MCP tool to lint every .adoc file under sources/ and give me a summary table: one row per file showing error count, warning count, and the top three rule violations.
```

```
Use the Vale MCP tool to lint sources/config-guide.adoc. For each violation, show the line number, rule name, severity, and the exact text that triggered it.
```

```
Use the Vale MCP tool to lint sources/release-notes.adoc. Then use the writing-style skill to fix every violation Vale found and lint again to confirm the file is clean.
```

#### More linting prompts

Lint a file:

```
Lint sources/my-topic.adoc with the Vale MCP tool. List all errors and warnings grouped by severity, showing line number and rule name for each.
```

Lint and fix in one pass:

```
Lint sources/my-topic.adoc with Vale, then apply all errors and warnings
automatically using the writing-style skill. Show me what changed.
```

Batch lint a folder:

```
Lint every .adoc file under sources/ with Vale and give me a summary table of filename, error count, and warning count. Sort by error count descending. Don't edit anything yet.
```

#### Check AsciiDoc syntax issues:

* Lint only — see what's wrong:
```
Use the writing-style skill to check sources/my-topic.adoc against the AsciiDoc rules and list all issues found, grouped by severity.
```

* Lint and fix in one pass:
```
Use the writing-style skill to review and fix sources/my-topic.adoc for AsciiDoc structural issues. Apply all errors and warnings automatically, flag anything needing manual review, and show me a summary of changes.
```

* Lint everything in the folder:
```
Use the writing-style skill to check every .adoc file under sources/ for AsciiDoc issues. Give me a summary table showing each file and its error/warning count. Don't edit anything yet.
```

* Combined prose + structure check:
```
Use the writing-style skill to review sources/my-topic.adoc for both HPE prose style and AsciiDoc structural issues. Fix all errors, flag warnings for my review, and write the corrected file back.
```

* After a docx conversion:
```
I've just converted a Word file to sources/output.adoc using the docx-to-asciidoc skill. Now use the writing-style skill to run a full AsciiDoc structural validation pass on it and fix any issues found.
```

**Note:** The key phrase that reliably triggers the skill is "use the writing-style skill" — OpenCode will then load SKILL.md, see the instruction to additionally load asciidoc-rules.md for .adoc content, and pull in the right reference file. Without naming the skill explicitly, the agent might answer from general knowledge instead of your curated rule set.

#### Git MCP server

```
Use the Git MCP server to show me the current status of the asciidoc-conversion repo.
```

```
Use the Git MCP server to show me the diff for sources/install-guide.adoc before I commit.
Use the Git MCP server to stage sources/install-guide.adoc and sources/config-guide.adoc, then commit with the message "docs: apply HPE style corrections".
Use the Git MCP server to show me the last five commits on this repo.
Use the Git MCP server to create a new branch called feature/style-cleanup and switch to it.
Review and fix sources/admin-guide.adoc using the writing-style skill, confirm it's clean with Vale, then use the Git MCP server to stage and commit it with the message "docs: admin guide style pass".


### Updating models

To pull a newer or different model without losing your saved variants:

```powershell
docker exec -it ollama ollama pull qwen3-coder:8b
docker exec -it ollama bash
# Then bake a context variant as in Step 1
```

### Updating OpenCode

```bash
curl -fsSL https://opencode.ai/install | bash
```

Run this inside WSL. It replaces the binary in place without touching your
config or skills.

### Updating MCP servers

**filesystem-mcp-server:**

```bash
cd ~/filesystem-mcp-server
git pull
npm install
node node_modules/typescript/bin/tsc
```

**Vale-MCP:**

```bash
cd /mnt/d/hotlanta_git/Vale-MCP
git pull
npm install
npm run build
```

**mcp-server-git (uvx):**

`uvx` fetches the latest version automatically. To force a refresh:

```bash
uv cache clean
```

### Updating the Agent

Two things need to change: where you launch OpenCode from, and the FS_BASE_DIRECTORY in opencode.json.

1 — **Launch OpenCode from the new folder**
OpenCode uses the directory you start it from as the project root. Just cd there before running it:
```bash
bashcd /mnt/d/hotlanta_git/your-new-repo
opencode
```

2 — **Update FS_BASE_DIRECTORY in opencode.json**
The filesystem-mcp-server sandbox is locked to whatever path you set. Change it to match your new target:
```bash
nano ~/.config/opencode/opencode.json
```

Find this line and update the path:
```jsonc
"FS_BASE_DIRECTORY": "/mnt/d/hotlanta_git/your-new-repo/sources"
```

Save and exit. The change takes effect the next time you start OpenCode — the MCP servers relaunch fresh each session.

If you switch between repos frequently, you can avoid editing opencode.json every time by using a project-scoped config instead. Create an opencode.json inside each repo:

```
D:\hotlanta_git\
├── asciidoc-conversion\
│   └── .opencode\
│       └── opencode.json    ← overrides FS_BASE_DIRECTORY for this repo only
├── your-other-repo\
│   └── .opencode\
│       └── opencode.json    ← different FS_BASE_DIRECTORY
```

Each project-scoped opencode.json only needs the keys it overrides — it merges with the global one, so you don't have to repeat the model or MCP server definitions:

```jsonc
{
  "mcp": {
    "filesystem": {
      "type": "local",
      "command": [
        "node",
        "/home/ericszegedi/filesystem-mcp-server/dist/index.js"
      ],
      "environment": {
        "FS_BASE_DIRECTORY": "/mnt/d/hotlanta_git/your-other-repo",
        "MCP_TRANSPORT_TYPE": "stdio",
        "MCP_LOG_LEVEL": "info"
      },
      "enabled": true
    }
  }
}
```

Afterwards, you just cd to the right repo and run opencode — it picks up the correct sandbox automatically.

---

## Troubleshooting

**OpenCode shows no Ollama models**

- Confirm `docker ps` shows the ollama container as `Up`.
- Confirm `curl http://localhost:11434` returns `"Ollama is running"`.
- Confirm `ollama list` (run via `docker exec -it ollama ollama list`) shows
  your baked variant (`qwen2.5-coder:7b-instruct-16k`).
- The model name in `opencode.json` under `models` must match the saved name
  exactly, including the tag.

**Tool calls do nothing / agent just outputs bash instead of editing files**

The model is running at 4k context. You did not save a high-context variant,
or you specified the base model name instead of the variant name in
`opencode.json`. Repeat the "bake a high-context variant" step in Step 1 and
update the `model` key in `opencode.json`.

**Vale-MCP: "cannot find vale binary"**

Vale is not on the WSL PATH. Run `which vale` — if it returns nothing, install
Vale as described in Step 5. Alternatively, set an explicit path in the
Vale-MCP environment:

```jsonc
"environment": {
  "VALE_CONFIG_PATH": "/mnt/d/hotlanta_git/vale_linter/.vale.ini",
  "VALE_BINARY": "/snap/bin/vale"
}
```

Check the Vale-MCP README for the exact env var name — it may be `VALE_PATH`
depending on the version.

**filesystem-mcp-server: permission denied / path outside root**

The `FS_BASE_DIRECTORY` is the sandbox boundary. Any path outside it is
rejected. If the agent needs to read a file in `vale_linter/` (for example, to
inspect a style rule), you need to add a second filesystem server instance
pointing to that directory:

```jsonc
"filesystem-vale": {
  "type": "local",
  "command": [
    "node",
    "/home/YOUR_USERNAME/filesystem-mcp-server/dist/index.js"
  ],
  "environment": {
    "FS_BASE_DIRECTORY": "/mnt/d/hotlanta_git/vale_linter",
    "MCP_TRANSPORT_TYPE": "stdio",
    "MCP_LOG_LEVEL": "info"
  },
  "enabled": true
}
```

**MCP servers not starting / "failed to connect"**

If Windows paths in `opencode.json` fail, try replacing `D:/` with `/mnt/d/`
in the relevant `command` arrays. WSL resolves both, but some Node.js versions
have inconsistent behavior with Windows-style paths when spawned from a Linux
process.

**Skill not appearing in /skills**

- The folder name must exactly match the `name` field in frontmatter.
- The file must be named `SKILL.md` (all caps, `.md` lowercase).
- The frontmatter must include both `name` and `description`.
- Run `opencode --debug` to see skill discovery logs.

---

## Directory reference

```
D:\hotlanta_git\                          (Windows — /mnt/d/hotlanta_git/ in WSL)
├── Vale-MCP\                             # Vale linter MCP server (already cloned)
│   └── build\index.js                    # Built entry point
├── vale_linter\                          # Vale config and style rules
│   ├── .vale.ini                         # Main Vale config
│   └── styles\                           # HPE, base, and other style packages
├── asciidoc-conversion\
│   ├── .opencode\
│   │   └── skills\                       # Project-scoped skills (optional)
│   ├── AGENTS.md                         # Created by /init, commit to git
│   └── sources\                          # ← filesystem-mcp sandbox root
│       └── *.adoc                        # AsciiDoc files the agent can edit

~ (WSL home — /home/YOUR_USERNAME/)
├── filesystem-mcp-server\                # Cloned here to avoid NTFS permission issues
│   └── dist\index.js                     # Built entry point

~/.config/opencode/
├── opencode.json                         # Global config (provider, MCP, permissions)
└── skills\
    └── writing-style\                    # Global writing-style skill
        ├── SKILL.md
        └── references\
            ├── hpe-rules.md
            ├── base-rules.md
            ├── additional-rules.md
            └── asciidoc-rules.md
    └── docx-to-asciidoc\                    # Global .docx to adoc skill
        ├── SKILL.md
        └── references\
            ├── pandoc-options.md
            ├── pandoc-cleanup.md
            └── conversion-process.md

```

To browse WSL files in Windows File Explorer, paste this in the address bar:

```
\\wsl.localhost\Ubuntu\home\YOUR_USERNAME\
```