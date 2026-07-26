# MoneyPrinterTurbo Company OpenAI OAuth Setup Design

## Purpose

Add a small Windows setup kit to the public MoneyPrinterTurbo fork so the user
can configure a second company computer to run MoneyPrinterTurbo with a local
`openai-oauth` gateway and the user's ChatGPT OAuth session.

This is deliberately MoneyPrinterTurbo-specific. The previously designed
general-purpose portable gateway is out of scope.

## User Flow

1. Clone or download the user's MoneyPrinterTurbo fork.
2. Complete the normal MoneyPrinterTurbo Python and FFmpeg installation.
3. Run one PowerShell setup command from `tools/openai-oauth-windows`.
4. The setup script prepares a pinned `openai-oauth` installation in a sibling
   directory, reuses or establishes the standard Codex OAuth login, starts the
   protected local gateway, updates `config.toml`, and runs a connection test.
5. The user starts MoneyPrinterTurbo normally.

## Repository Contents

```text
tools/openai-oauth-windows/
├── setup.ps1
├── login.ps1
├── start.ps1
├── stop.ps1
├── status.ps1
├── verify.ps1
├── configure-moneyprinter.ps1
├── scan-before-publish.ps1
├── gateway.mjs
├── package.json
└── README.zh-CN.md
```

Only reusable scripts, a pinned package manifest, and documentation are
committed. Runtime data is created outside the repository.

## Installation Behavior

- Default gateway installation root is an `openai-oauth` sibling directory next
  to the MoneyPrinterTurbo root. Both roots can be overridden with parameters.
- Use an existing Node.js 20 or newer when available.
- If Node.js is unavailable, download the pinned Node.js 24.18.0 LTS Windows x64
  portable ZIP from `nodejs.org`, verify it against the official
  `SHASUMS256.txt`, and use it without administrator privileges.
- Install exactly `openai-oauth@2.0.0`.
- Prefer public port `10531`.
- If `10531` already belongs to this protected gateway, reuse it.
- If another process occupies `10531`, choose the first free port from
  `10532` through `10550`.
- Choose a separate random loopback port for the inner `openai-oauth` process.
- Generate a cryptographically random bearer secret for the protected gateway.
- Restrict the local configuration file to the current Windows identity and
  `SYSTEM`.
- Re-running setup preserves the existing bearer secret, selected public port,
  and OAuth login.

## Authentication Boundary

Use the standard Codex auth location, honoring `CODEX_HOME` and otherwise using
the current Windows user's `.codex/auth.json`.

Scripts may check whether that path exists and pass the path to
`openai-oauth`. They must not read, copy, print, upload, or commit its contents.
If login is missing or expired, `login.ps1` runs the official browser OAuth
flow and writes through `openai-oauth` to the standard Codex location.

## Runtime Architecture

```text
MoneyPrinterTurbo
        |
        | OpenAI Base URL + local bearer key
        v
127.0.0.1:10531 (or selected fallback port)
protected gateway
        |
        v
127.0.0.1:<random inner port>
openai-oauth
        |
        v
ChatGPT OAuth
```

Both listeners are loopback-only. The protected gateway enforces bearer
authentication, rejects untrusted browser origins, limits request size, and
forwards streaming responses. No security monitor or background scanner is
installed.

## MoneyPrinterTurbo Configuration

`configure-moneyprinter.ps1`:

- resolves `config.toml` from the supplied MoneyPrinterTurbo root;
- creates a timestamped byte-identical backup;
- configures provider `openai`;
- writes the selected loopback Base URL;
- writes the locally generated bearer secret;
- defaults the model to `gpt-5.6-sol`;
- accepts reasoning effort `auto`, `low`, `medium`, `high`, `xhigh`, `max`, or
  `ultra`;
- defaults reasoning effort to `xhigh`;
- parses the final TOML with the MoneyPrinterTurbo Python environment before
  replacing the original;
- never prints the bearer secret.

## Verification and Failure Handling

- `setup.ps1` validates paths, Node version, download checksum, npm exit code,
  ports, configuration ACL, authentication presence, both health endpoints, and
  MoneyPrinterTurbo TOML before reporting success.
- `verify.ps1` checks health, missing/wrong bearer rejection, untrusted-origin
  rejection, oversized-body rejection, `/v1/models`, and one short Chinese
  response.
- Startup failure stops only processes launched by that attempt.
- Port conflicts do not stop unrelated processes.
- Download or checksum failure occurs before archive extraction or execution.
- MoneyPrinterTurbo configuration is replaced only after backup and parse
  validation.
- Logs omit Authorization, OAuth content, prompts, responses, and bearer
  secrets.

## Public Repository Safety

Repository ignore rules and `scan-before-publish.ps1` block:

- `auth.json`
- `gateway.json`
- `data/`, `logs/`, `run/`, `runtime/`, and `node_modules/`
- `.env` files
- OAuth tokens, cookies, bearer secrets, and API keys
- real Windows user-profile paths
- company hostnames, proxy addresses, and private network endpoints
- MoneyPrinterTurbo `config.toml` and its backups

The scan examines Git-tracked and staged files only and reports rule, file, and
line without echoing the matched value.

## Testing

- Parse every PowerShell file with the PowerShell parser.
- Check `gateway.mjs` with Node syntax validation.
- Run offline tests in a temporary directory containing spaces and Chinese
  characters.
- Prove setup is repeatable and preserves generated configuration.
- Prove the MoneyPrinterTurbo backup and TOML output are valid.
- Run gateway admission checks on alternate temporary ports.
- Run one live Chinese request through a temporary installation without
  stopping or changing the existing local gateway.
- Run the existing MoneyPrinterTurbo automated test suite.
- Run a final tracked-file and staged-file sensitive-content scan before push.

## Non-Goals

- Supporting arbitrary OpenAI-compatible applications.
- Supporting non-Windows operating systems.
- Supporting Windows ARM in the first version.
- Automatic updates or rollback version management.
- Offline Node.js or npm bundles.
- A graphical installer.
- GitHub Release ZIP generation.
- A long-running security monitoring process.

## Completion Criteria

- A Windows x64 user without administrator privileges can prepare the gateway
  with one setup command after the normal MoneyPrinterTurbo installation.
- MoneyPrinterTurbo receives a valid provider, Base URL, bearer key, model, and
  reasoning effort configuration.
- Only loopback listeners are created.
- Existing Codex authentication content is never read, copied, modified by
  helper code, logged, or uploaded.
- No runtime data or sensitive content is tracked by Git.
- Existing local MoneyPrinterTurbo and `openai-oauth` processes remain
  unaffected during development and testing.
