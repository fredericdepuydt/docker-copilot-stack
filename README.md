# GitHub Copilot CLI Container

A Docker container that runs the [GitHub Copilot CLI](https://www.npmjs.com/package/@github/copilot) with a host codebase mounted for editing.

## Prerequisites

- [Docker](https://docs.docker.com/get-docker/)
- [Docker Compose](https://docs.docker.com/compose/install/)
- Linux: Bash 4.4+, Perl with the core `JSON::PP` module, and `realpath`
- Windows: PowerShell

## Quick Start

Build the default lightweight image (without .NET):

```bash
docker-compose build
```

### Linux

Install the launcher for the current user:

```bash
./install
source ~/.bashrc
copilot
```

The installer adds a `copilot` shell function to the current shell's profile.
That function invokes the launcher in this repository while preserving the
caller's current directory for `.code-workspace` discovery. Keep the repository
at the same path after installation. Bash, Zsh, Fish, and POSIX-style profile
files are supported.

### Windows

Install the PowerShell launcher:

```powershell
.\install.ps1
. $PROFILE
copilot
```

The PowerShell installer adds the same repository-bound `copilot` function to
the current user's PowerShell profile.

Arguments are forwarded to the Copilot CLI after the required access flags:

```bash
copilot chat
copilot --help
```

The effective CLI invocation always includes `--allow-all-paths --yolo`.
The launchers add either flag only when it was not already supplied.

For direct Compose usage:

```bash
docker-compose run --rm copilot copilot --help
```

## Root and Workspace

Both launchers treat the named folders in a VS Code `.code-workspace` file as two separate concepts:

- `Root`: the complete codebase bind-mounted at `/workspace`.
- `Workspace`: the project or solution directory where Copilot starts.

The names are matched case-insensitively. `Workspace` must be equal to or contained inside `Root`. Both paths are resolved relative to the `.code-workspace` file and must exist.

```jsonc
{
  "folders": [
    {
      "name": "Root",
      "path": "../.."
    },
    {
      "name": "Workspace",
      "path": "."
    }
  ],
  "settings": {
    "terminal.integrated.cwd": "${workspaceFolder:Workspace}"
  }
}
```

Comments and trailing commas in normal VS Code JSONC files are supported.

### .NET solution with shared libraries

For this Linux layout:

```text
/home/alice/Source/Codebase
|-- Libraries
|   `-- Shared
`-- Applications
    `-- MyApplication
        |-- MyApplication.sln
        `-- MyApplication.code-workspace
```

Put the example workspace file above in `MyApplication` and add
`"copilot.dockerBuildTarget": "dotnet"` to its `settings` to include the SDKs.
Launching `copilot` there produces:

```text
Host root:          /home/alice/Source/Codebase
Host workspace:     /home/alice/Source/Codebase/Applications/MyApplication
Docker mount:       /home/alice/Source/Codebase -> /workspace
Container cwd:      /workspace/Applications/MyApplication
Copilot workspace state: /workspace/Applications/MyApplication/.copilot
Container user:     1000:1000
```

Copilot starts beside `MyApplication.sln` but can read and edit
`Libraries/Shared` through the complete Root mount. Paths containing spaces are
passed to Docker as individual arguments.

### Workspace discovery

The launcher searches only the current directory for `*.code-workspace`.

- One file: it is selected automatically.
- Multiple files: the launcher asks which file to use.
- No files: the launcher prompts:

```text
No VS Code workspace file was found.
Create one with Root and Workspace both pointing to "."? [Y/n]
```

Accepting creates `<foldername>.code-workspace` with both named folders pointing to `"."`. Declining uses the current directory as both Root and Workspace for that run without creating a file. Root and Workspace may resolve to the same directory.

Before Docker starts, the resolved mapping is displayed:

```text
VS Code workspace: <workspace-file>
Docker build target: <base-or-dotnet>
Kerberos enabled:   <0-or-1>
Host root:          <resolved-root>
Host workspace:     <resolved-workspace>
Docker mount:       <resolved-root> -> /workspace
Container cwd:      <container-workspace>
Copilot workspace state: <container-workspace>/.copilot
Container user:     <host-uid>:<host-gid>
Container name:     copilot-<projectname>-<UTC timestamp>
Copilot mode:       YOLO, all paths allowed
```

When no workspace file is used, `VS Code workspace` displays `<current directory defaults>`.
`Container user` is shown by the Linux launcher; the PowerShell launcher uses
the Compose environment defaults. PowerShell displays Kerberos as `True` or `False`.

### Workspace-scoped state and central login

`COPILOT_CONFIG_DIR` points to `Workspace/.copilot` inside the mounted Root, so sessions, logs, command history, trusted folders, and other CLI state remain local to the selected workspace. Modern Copilot preferences in `settings.json` also remain workspace-local, including the default model, reasoning effort, agent mode, context tier, terminal behavior, and feature preferences. This prevents preferences selected for one workspace from affecting another.

On normal startup, central `config/copilot/config.json` values are merged into the workspace `config.json` and override matching workspace values; workspace-only values remain local. The central file is not modified during normal launches. Only `copilot login` temporarily links the workspace `config.json` to `config/copilot/config.json`, allowing the official CLI login flow to update shared GitHub credentials. The central file is seeded with exactly `trusted_folders: ["/workspace"]`; workspace-specific trust remains local.

Missing or empty config files are treated as uninitialized state, and startup
creates a valid workspace `config.json`. UTF-8 byte-order marks from Windows
editors and the leading `//` comment headers written by Copilot are accepted
in both workspace and central configuration, including during login.
Invalid nonempty JSON after the header stops startup and identifies the
central or workspace file without overwriting it or displaying its contents.

The container working directory is set to Workspace, so Copilot discovers the project-specific `AGENTS.md` relative to that directory. The launcher does not copy `AGENTS.md` to Root. Instructions closer to files in shared-library directories can still apply through Copilot's normal hierarchical instruction discovery.

## Security

Both launchers always enable `--allow-all-paths` and `--yolo`. Copilot can execute tools without confirmation and can read, create, modify, or delete files anywhere under the mounted Root, including sibling projects and shared libraries.

Only launch it from a trusted codebase, review the resolved directories printed before startup, and keep Root as narrow as practical. An incorrect Root grants edit access to more host files than intended; invalid or out-of-root workspace mappings are rejected rather than silently widened.

## Configuration

### Image variants and optional .NET SDK

The default `base` image includes Node.js, Python 3, Copilot CLI, common tools,
custom certificates, and the existing entrypoint. It contains neither the
.NET SDK nor Microsoft's package repository. The optional .NET feature adds
the Microsoft repository and .NET 10 SDK. A plain
`docker build ./build/copilot` produces the lightweight base image.

Opt in from the selected `.code-workspace` file:

```json
"settings": {
  "terminal.integrated.cwd": "${workspaceFolder:Workspace}",
  "copilot.dockerBuildTarget": "dotnet"
}
```

Both `copilot` and `copilot.ps1` resolve this setting using their existing JSONC
parsers before invoking Compose. An absent, null, empty, or whitespace-only
setting resolves to `base`; explicit `base` is also accepted. Other values are
rejected. No workspace file, newly generated workspaces, and stack authentication
commands use `base`. The repository's own workspace leaves the setting absent.

The launchers translate workspace settings to `CONTAINER_VARIANT`, overriding any
inherited value for that invocation. Compose uses it for both the build and image
tag, so switching workspaces cannot reuse the wrong variant. Compose builds a missing image on first launch; rebuild
explicitly after changing the Dockerfile, certificates, or Copilot version.

Direct Compose commands do not parse workspace files. Set `CONTAINER_VARIANT`
for **both build and run**. Supported values are `base` (the default when unset
or empty), `dotnet`, `kerberos`, and `kerberos-dotnet`. The tag matches the
selected value, for example `copilot-copilot:base` or
`copilot-copilot:kerberos-dotnet`. Unknown combinations fail the build.
For direct Compose use, `CONTAINER_VARIANT` replaces the former
`COPILOT_BUILD_TARGET` and `COPILOT_KERBEROS_ENABLED` variables; they no longer
select image features.

To select .NET:

```bash
CONTAINER_VARIANT=dotnet docker-compose build
CONTAINER_VARIANT=dotnet docker-compose run --rm copilot dotnet --list-sdks
```

```powershell
$env:CONTAINER_VARIANT = "dotnet"
docker-compose build
docker-compose run --rm copilot dotnet --list-sdks
Remove-Item Env:CONTAINER_VARIANT
```

### Optional Kerberos authentication for .NET databases

Enable the Kerberos client independently of the SDK selection in your
`.code-workspace` settings:

```json
"settings": {
  "copilot.dockerBuildTarget": "dotnet",
  "copilot.kerberosEnabled": true,
  "copilot.kerberosConfig": "./krb5.conf"
}
```

`copilot.kerberosEnabled` defaults to `false` when absent or null; otherwise it
must be a JSON boolean. Enabled images install `krb5-user` and
`libgssapi-krb5-2`; disabled images do not explicitly add these packages.
For example, the .NET image tag is `dotnet` without Kerberos and
`kerberos-dotnet` with it.
Stack authentication commands and workspaces without settings disable Kerberos.

When enabled, `copilot.kerberosConfig` is required. It must reference a readable
host file, either absolute or relative to the **`.code-workspace` file**, not
the selected Workspace folder. The launchers validate it and mount it read-only
at `/etc/krb5.conf`. Ensure the mapped container user can also read it. Keep
organization-specific configuration local; never store passwords, keytabs, or
ticket caches in source control or the image.

Obtain your actual AD realm, domain controllers, and domain mappings from your
AD team. The realm is **not necessarily `SIDMAR.BE`**. For example, replace all
placeholders in this local `krb5.conf` before use:

```ini
[libdefaults]
    default_realm = YOUR.AD.REALM
    rdns = false

[realms]
    YOUR.AD.REALM = {
        kdc = dc1.your.ad.domain
        kdc = dc2.your.ad.domain
    }

[domain_realm]
    .your.ad.domain = YOUR.AD.REALM
    your.ad.domain = YOUR.AD.REALM
```

The container must have corporate DNS and network access to the domain
controllers and SQL Server. Configure Docker/Compose DNS for your network if
necessary. The host (or Docker Desktop VM) clock must be synchronized; the
container shares that clock. Installing Kerberos does not configure any of these
infrastructure prerequisites.

Rebuild the selected variant explicitly (direct Compose commands do not read
workspace settings):

```bash
CONTAINER_VARIANT=kerberos-dotnet docker-compose build
```

```powershell
$env:CONTAINER_VARIANT = "kerberos-dotnet"
docker-compose build
Remove-Item Env:CONTAINER_VARIANT
```

Launch `copilot` from the directory containing the workspace file. While it
runs, open your own terminal in that **same container**, using the printed
container name and mapped UID/GID (PowerShell defaults to `1000:1000`):

```bash
docker exec -it --user 1000:1000 copilot-<project>-<timestamp> bash
```

Compose sets `KRB5CCNAME=FILE:/tmp/krb5cc_<PUID>` in the container environment.
The Linux launcher also sets it explicitly to match its UID override. This
makes the cache visible to the already-running Copilot process and subsequent
terminals; exporting a variable only in your terminal cannot update an existing
process's environment.

In that terminal, verify the Linux user and cache, then obtain a ticket:

```bash
id
echo "$KRB5CCNAME"   # Must match FILE:/tmp/krb5cc_$(id -u)
kinit your.username@YOUR.AD.REALM
klist
kvno MSSQLSvc/DBFTNTSDVLP.sidmar.be:1433
cd /workspace/path/to/generator
dotnet run --project FTNTS.CodeGenerator.csproj -c Release --no-build
```

`kinit` prompts for your password interactively: **do not paste it into chat**.
Use the actual SQL Server hostname and port in `kvno`; have your AD/DBA team
verify that SPN if it fails. No connection-string change is required for an
application already configured for integrated authentication. Copilot-issued
commands must use the same Linux user, container, and ticket cache. The Release
output must already exist for `--no-build`.

Tickets expire: renew or repeat `kinit` as permitted by your AD policy, and use
`kdestroy` to remove them when finished. The cache is container-local and is
removed when the launcher's `--rm` container exits; it is not shared across
launches. For direct Compose runs, use the same build variables and add
`-v /absolute/path/krb5.conf:/etc/krb5.conf:ro` yourself.

### User ID mapping

The Linux launcher automatically passes the current user's UID and GID as
`PUID` and `PGID`. Direct Compose usage defaults to `1000:1000`; override it
when needed:

```bash
PUID=$(id -u) PGID=$(id -g) docker-compose run --rm copilot copilot --help
```

### Copilot version

`COPILOT_VERSION` defaults to `latest`:

```bash
docker-compose build --build-arg COPILOT_VERSION=1.0.0
```

### Authentication and BYOK

Authentication is persistent but deliberately separate from workspace state:

| State | Host location | Container location |
| --- | --- | --- |
| Workspace sessions, logs, command history, and other CLI state | `<selected workspace>/.copilot` | `COPILOT_CONFIG_DIR` |
| Shared GitHub login | `config/copilot/config.json` | Temporary `COPILOT_CONFIG_DIR/config.json` symlink during `copilot login` only |
| Workspace settings and trusted folders | `<selected workspace>/.copilot/config.json` | `COPILOT_CONFIG_DIR/config.json` |
| Stack mode and BYOK settings | `config/copilot/auth.env` | `/copilot-stack-config/auth.env` |

On the first normal container start, when no `auth.env` exists, the entrypoint
opens an interactive configuration wizard. Non-interactive starts fail clearly
instead of waiting for input. Configure explicitly with either launcher:

```bash
copilot --stack-configure-auth
copilot --stack-show-auth
copilot --stack-reset-auth
```

```powershell
copilot --stack-configure-auth
copilot --stack-show-auth
copilot --stack-reset-auth
```

The equivalent direct Compose commands are:

```bash
docker compose run --rm copilot configure-auth
docker compose run --rm copilot show-auth
docker compose run --rm copilot reset-auth
docker compose run --rm copilot reset-auth --yes
```

`reset-auth` deletes only `config/copilot/auth.env`; it never deletes the shared
`config/copilot/config.json`, workspace session state, or signs out GitHub. The launcher-specific arguments are consumed by the launcher and are
never passed to Copilot CLI.

The wizard supports three explicit modes:

| Mode | Inference | GitHub features | Offline |
| --- | --- | --- | --- |
| `github` | GitHub-hosted Copilot models | Enabled | Not allowed |
| `byok` | External provider | Disabled unless the CLI can work without GitHub | Optional |
| `hybrid` | External provider | Enabled with a GitHub token | Not allowed |

For `github` and `hybrid`, the setup wizard opens the official `copilot login --device-code`
flow, which displays a code to enter in a browser. Copilot CLI writes its GitHub credentials centrally to
`config/copilot/config.json`; the stack never stores or exports a GitHub token through
`auth.env`. Existing token entries in `auth.env` are ignored and removed on the
next configuration save. A direct `copilot login` bypasses stack provider loading,
so it can repair GitHub credentials even if `auth.env` is stale or incomplete.
GitHub mode also ignores leftover BYOK fields. Run `copilot login` again from the
container if GitHub credentials need to be changed.

For BYOK, the currently supported provider types are `openai`, `azure`, and
`anthropic`. The `openai` type covers OpenAI and OpenAI Chat
Completions-compatible services, including LiteLLM, Ollama, vLLM, and Foundry
Local. Copilot requires a streaming model with tool/function-calling support.
The wizard validates the provider URL, model identifier, provider type, and
required key before saving. OpenAI-compatible local services may leave the API
key blank; Azure OpenAI and Anthropic require one.

Enter the provider type exactly (for example, `openai`, without a trailing
slash) and include `http://` or `https://` in the provider URL, such as
`http://litellm.automation:4000/v1`. The wizard retries invalid provider types
and URLs before requesting the model and hidden API key. Model identifiers
must match the aliases configured by your provider.

Example values, entered through the wizard rather than placed in a tracked
file:

| Service | Type | Base URL example | API key |
| --- | --- | --- | --- |
| LiteLLM | `openai` | `https://litellm.example.com/v1` | Required by typical deployments |
| Ollama | `openai` | `http://host.docker.internal:11434` | Usually blank |
| vLLM | `openai` | `http://host.docker.internal:8000/v1` | Deployment dependent |
| Azure OpenAI | `azure` | `https://RESOURCE.openai.azure.com/openai/deployments/DEPLOYMENT` | Required |
| Anthropic | `anthropic` | `https://api.anthropic.com` | Required |

When running a provider on the Docker host, use a host address reachable from
the container. `localhost` inside the container is not the host. On Linux,
this may require adding an appropriate Docker host gateway mapping or using a
network-reachable address.

BYOK-only mode can set `COPILOT_OFFLINE=true`, which prevents GitHub
communication and telemetry. It does not make prompts air-gapped when the
provider URL is remote: prompts and code context still go to that provider.
Hybrid mode always disables offline mode so GitHub-integrated features, such
as the GitHub MCP server, code search, and `/delegate`, remain available.

`config/copilot/auth.env` is generated with owner-only permissions where the
host filesystem supports them and is ignored by Git. It stores only the selected
mode and BYOK provider values, never GitHub credentials. The tracked
`config/copilot/auth.env.example` contains placeholders only and is never
loaded automatically. The mount is configured relative to this repository, so
both direct Compose and launchers invoked from another directory use the same
stack configuration.

#### Workspace trust

The stack no longer changes trusted folders during normal startup. Each workspace manages trust in its local `.copilot/config.json`. The central login configuration contains only `trusted_folders: ["/workspace"]`, which is sufficient while running the official `copilot login` command.

#### Security limitations

The generated BYOK configuration file is plaintext, not encrypted. Treat
`config/copilot/` as sensitive when it contains a provider key: secrets can
potentially be read by root, users with access to this repository directory,
users with access to the Docker daemon, and processes able to inspect the
running container environment. GitHub login credentials are held in the shared
`config/copilot/config.json`. Do not copy credential files into image build
arguments, Dockerfiles, logs, issue reports, or source control.

### Corporate or proxy networks

Place custom `.crt` certificate files in `build/copilot/certs/` before building. They are installed into the system trust store and configured for npm.

## Tests

```bash
./tests/copilot.Tests.sh
```

The existing PowerShell launcher tests remain available at
`tests/copilot.Tests.ps1`.
