# Company OpenAI OAuth Setup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a MoneyPrinterTurbo-specific, no-admin Windows setup kit that installs a protected local `openai-oauth` gateway, configures MoneyPrinterTurbo, and proves the complete Chinese generation path works.

**Architecture:** PowerShell scripts install or reuse Node.js, install pinned `openai-oauth`, generate local-only gateway configuration, manage the two loopback processes, and update MoneyPrinterTurbo TOML through a verified backup-and-replace flow. A small Node gateway enforces a local bearer key while preserving streaming.

**Tech Stack:** Windows PowerShell 5.1, Node.js 24.18.0 LTS x64 portable ZIP, `openai-oauth` 2.0.0, Node built-in HTTP modules, MoneyPrinterTurbo Python 3.11 `tomllib`, pytest.

## Global Constraints

- Windows x64 only; no administrator privileges.
- Default protected port `10531`; fallback range `10532` through `10550`.
- Both public and inner listeners must bind only to `127.0.0.1`.
- Never read, copy, print, log, upload, or commit Codex OAuth contents.
- Never track runtime, credentials, gateway secrets, logs, PID files, Node runtime, dependencies, `config.toml`, or config backups.
- Default model is `gpt-5.6-sol`; default reasoning effort is `xhigh`.
- Security verification runs only during setup or explicit verification; no monitoring daemon.
- Existing MoneyPrinterTurbo and gateway processes must remain untouched during development tests.

---

### Task 1: Public Guardrails and Offline Test Harness

**Files:**
- Modify: `.gitignore`
- Create: `tools/openai-oauth-windows/scan-before-publish.ps1`
- Create: `tools/openai-oauth-windows/tests/run-offline-tests.ps1`

**Interfaces:**
- `scan-before-publish.ps1 -RepositoryRoot <string>` scans Git tracked/staged paths and exits nonzero without printing matched values.
- `run-offline-tests.ps1 -ToolRoot <string>` parses scripts and executes isolated configuration tests.

- [ ] **Step 1: Add a failing test that forces a synthetic auth file into a temporary Git repository**

Construct fake values at runtime:

```powershell
$fakeToken = "gh" + "p_" + ("A" * 32)
$fakeOauth = '{"access_token":"' + ("x" * 40) + '"}'
```

Assert the scan reports `forbidden-file` and `token-pattern`, while a placeholder such as `Bearer <local-key>` passes.

- [ ] **Step 2: Run the offline test and confirm it fails because the scanner does not exist**

```powershell
.\tools\openai-oauth-windows\tests\run-offline-tests.ps1
```

Expected: nonzero exit identifying missing `scan-before-publish.ps1`.

- [ ] **Step 3: Add exact ignore rules**

```gitignore
/tools/openai-oauth-windows/runtime/
/tools/openai-oauth-windows/data/
/tools/openai-oauth-windows/logs/
/tools/openai-oauth-windows/run/
/tools/openai-oauth-windows/node_modules/
/tools/openai-oauth-windows/auth.json
/tools/openai-oauth-windows/gateway.json
/tools/openai-oauth-windows/*.zip
```

- [ ] **Step 4: Implement tracked/staged filename and high-confidence secret scanning**

Block forbidden basenames, OpenAI/GitHub token formats, long OAuth JSON values, non-placeholder bearer values, real `C:\Users\<name>` paths, private-network URLs, and `config.toml` backups. Return only rule, relative path, and line.

- [ ] **Step 5: Run the offline test and current repository scan**

```powershell
.\tools\openai-oauth-windows\tests\run-offline-tests.ps1
.\tools\openai-oauth-windows\scan-before-publish.ps1 -RepositoryRoot .
```

Expected: both exit `0`.

- [ ] **Step 6: Commit guardrails**

```powershell
git add .gitignore tools/openai-oauth-windows/scan-before-publish.ps1 tools/openai-oauth-windows/tests/run-offline-tests.ps1
git commit -m "feat: guard OAuth deployment files"
```

### Task 2: Setup and MoneyPrinterTurbo Configuration

**Files:**
- Create: `tools/openai-oauth-windows/package.json`
- Create: `tools/openai-oauth-windows/setup.ps1`
- Create: `tools/openai-oauth-windows/login.ps1`
- Create: `tools/openai-oauth-windows/configure-moneyprinter.ps1`
- Modify: `tools/openai-oauth-windows/tests/run-offline-tests.ps1`

**Interfaces:**
- `setup.ps1 -MoneyPrinterRoot <string> -InstallRoot <string?> -Model gpt-5.6-sol -ReasoningEffort xhigh -SkipLogin -SkipStart`
- `login.ps1 -InstallRoot <string>` invokes the installed CLI against the standard Codex auth path.
- `configure-moneyprinter.ps1 -MoneyPrinterRoot <string> -InstallRoot <string> -Model <string> -ReasoningEffort <string>`

- [ ] **Step 1: Add failing offline cases for port selection, repeated setup, backup, TOML parsing, and reasoning validation**

Use a temporary path containing `公司 工具`. Assert:

- occupied `10531` selects `10532`;
- existing generated config preserves port and bearer;
- invalid reasoning effort fails before write;
- backup SHA-256 equals original;
- resulting TOML parses with Python `tomllib`;
- command output omits the synthetic bearer.

- [ ] **Step 2: Run offline tests and confirm failure**

Expected: missing setup/configuration scripts.

- [ ] **Step 3: Add exact package pin**

```json
{
  "name": "moneyprinter-openai-oauth-local",
  "private": true,
  "version": "1.0.0",
  "type": "module",
  "dependencies": {
    "openai-oauth": "2.0.0"
  }
}
```

- [ ] **Step 4: Implement setup preflight and portable Node fallback**

Accept Node 20 or newer. Otherwise download:

```text
https://nodejs.org/dist/v24.18.0/node-v24.18.0-win-x64.zip
https://nodejs.org/dist/v24.18.0/SHASUMS256.txt
```

Verify SHA-256 before extraction. Default install root is a sibling `openai-oauth` directory. Install dependencies with `npm install --omit=dev --ignore-scripts --no-audit --no-fund`.

- [ ] **Step 5: Implement configuration generation and ACL**

Generate 32 random bytes with `RandomNumberGenerator`, Base64URL encode them, choose a random inner loopback port, select public port `10531` or the first free fallback, and write local JSON. Restrict it with `icacls` to the current identity and `SYSTEM`.

- [ ] **Step 6: Implement standard Codex auth login**

Resolve `CODEX_HOME\auth.json` or `%USERPROFILE%\.codex\auth.json`. Check only existence. Invoke:

```powershell
node.exe node_modules\openai-oauth\dist\cli.js login --oauth-file <resolved-path>
```

- [ ] **Step 7: Implement verified MoneyPrinterTurbo TOML replacement**

Create a timestamped backup, replace exactly one assignment for provider, API key, Base URL, model, and reasoning effort, write a staging file, parse it with the MoneyPrinterTurbo Python environment, then replace the original. Never print the key.

- [ ] **Step 8: Run offline tests and scan**

Expected: all tests and scan exit `0`.

- [ ] **Step 9: Commit setup and configuration**

```powershell
git add tools/openai-oauth-windows/package.json tools/openai-oauth-windows/setup.ps1 tools/openai-oauth-windows/login.ps1 tools/openai-oauth-windows/configure-moneyprinter.ps1 tools/openai-oauth-windows/tests/run-offline-tests.ps1
git commit -m "feat: configure company OAuth gateway"
```

### Task 3: Protected Gateway and Lifecycle

**Files:**
- Create: `tools/openai-oauth-windows/gateway.mjs`
- Create: `tools/openai-oauth-windows/start.ps1`
- Create: `tools/openai-oauth-windows/stop.ps1`
- Create: `tools/openai-oauth-windows/status.ps1`
- Modify: `tools/openai-oauth-windows/tests/run-offline-tests.ps1`

**Interfaces:**
- `gateway.mjs` reads `OPENAI_OAUTH_GATEWAY_CONFIG`.
- `start.ps1 -InstallRoot <string>` starts inner and outer processes hidden.
- `stop.ps1 -InstallRoot <string>` stops only verified installation-owned processes.
- `status.ps1 -InstallRoot <string>` returns sanitized health and ports.

- [ ] **Step 1: Add failing admission and lifecycle tests**

Use temporary loopback ports and a fake inner server. Assert public health, `401` for missing/wrong bearer, `403` for untrusted origin, `413` for oversized declared body, streaming passthrough, stripped outer authorization, repeated stop, and rejection of unrelated PID files.

- [ ] **Step 2: Run tests and confirm failure**

Expected: gateway and lifecycle files missing.

- [ ] **Step 3: Implement the native Node protected gateway**

Use `http`, `crypto.timingSafeEqual`, streaming request/response piping, a 32 MiB body limit, concurrency limit `1`, loopback origin allowlist, and sanitized event messages. `/health` is public; `/v1/*` requires the local bearer.

- [ ] **Step 4: Implement hidden start and bounded health waits**

Start the inner CLI with loopback host, random inner port, and standard OAuth path. Start the outer gateway on the selected public port. Redirect logs, wait at most 10 seconds per process, and stop only processes launched by a failed attempt.

- [ ] **Step 5: Implement ownership-safe stop and sanitized status**

Validate PID, executable, command line, and resolved install root before stopping. Status displays no bearer or OAuth content.

- [ ] **Step 6: Run offline tests, Node syntax check, and scan**

```powershell
node --check .\tools\openai-oauth-windows\gateway.mjs
.\tools\openai-oauth-windows\tests\run-offline-tests.ps1
.\tools\openai-oauth-windows\scan-before-publish.ps1 -RepositoryRoot .
```

Expected: all exit `0`.

- [ ] **Step 7: Commit gateway lifecycle**

```powershell
git add tools/openai-oauth-windows/gateway.mjs tools/openai-oauth-windows/start.ps1 tools/openai-oauth-windows/stop.ps1 tools/openai-oauth-windows/status.ps1 tools/openai-oauth-windows/tests/run-offline-tests.ps1
git commit -m "feat: run protected OAuth gateway"
```

### Task 4: Verification and Chinese Instructions

**Files:**
- Create: `tools/openai-oauth-windows/verify.ps1`
- Create: `tools/openai-oauth-windows/README.zh-CN.md`
- Modify: `tools/openai-oauth-windows/setup.ps1`
- Modify: `tools/openai-oauth-windows/tests/run-offline-tests.ps1`

**Interfaces:**
- `verify.ps1 -InstallRoot <string> -Online -ChineseResponse`
- Setup calls offline verification, optional live verification, then MoneyPrinterTurbo configuration.

- [ ] **Step 1: Add failing verification result tests**

Map health, `401`, `403`, `413`, model-list, and exact Chinese response outcomes to a sanitized result object and nonzero exit on failure.

- [ ] **Step 2: Implement gateway verification**

Use `Invoke-WebRequest` for health and authorization checks. Use `TcpClient` for an oversized declared body. In online mode choose `gpt-5.6-sol` when present and require the exact response `思考深度连接成功`.

- [ ] **Step 3: Add concise Chinese instructions**

Document setup, browser login, start, stop, status, verification, selected-port behavior, model/reasoning defaults, troubleshooting, and the explicit sensitive-data exclusion list.

- [ ] **Step 4: Run offline tests, syntax checks, and scan**

Expected: all exit `0`.

- [ ] **Step 5: Commit verification and documentation**

```powershell
git add tools/openai-oauth-windows/verify.ps1 tools/openai-oauth-windows/README.zh-CN.md tools/openai-oauth-windows/setup.ps1 tools/openai-oauth-windows/tests/run-offline-tests.ps1
git commit -m "docs: add company OAuth setup guide"
```

### Task 5: Full Validation and Publication

**Files:**
- Verify all changes from `fork/main`.
- Modify only files required by failed validation.

- [ ] **Step 1: Run full MoneyPrinterTurbo tests**

```powershell
.\.venv\Scripts\python.exe -m pytest -q
.\.venv\Scripts\ruff.exe check .
```

Expected: zero failures and zero Ruff errors.

- [ ] **Step 2: Run all deployment checks**

```powershell
.\tools\openai-oauth-windows\tests\run-offline-tests.ps1
node --check .\tools\openai-oauth-windows\gateway.mjs
.\tools\openai-oauth-windows\scan-before-publish.ps1 -RepositoryRoot .
git diff --check
```

Expected: all exit `0`.

- [ ] **Step 3: Run an isolated live smoke test**

Record the existing gateway PID, port, health, and Codex auth file hash without exposing content. Use a temporary install root and alternate public port, reference the standard auth path, run one exact Chinese request, and stop the temporary processes. Prove the existing gateway is unchanged; if `openai-oauth` refreshes the standard auth file, prove Codex CLI authentication still works after the compatible refresh.

- [ ] **Step 4: Inspect the exact Git publication set**

```powershell
git diff --name-status fork/main...HEAD
git status --short
git log --oneline fork/main..HEAD
```

Confirm config backups, runtime state, OAuth files, gateway configuration, logs, and dependencies are absent.

- [ ] **Step 5: Push the feature branch to the user's Fork**

```powershell
git push -u fork agent/company-openai-oauth-setup
```

- [ ] **Step 6: Verify remote commit and repository files**

Use GitHub API and `git ls-remote` to prove remote HEAD equals local HEAD, the target is `z7507058/MoneyPrinterTurbo`, and no sensitive path is present.
