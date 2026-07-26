# OpenAI Reasoning Effort Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a persistent OpenAI-only reasoning-effort dropdown and forward supported manual selections to Chat Completions requests.

**Architecture:** Keep the option vocabulary and normalization in the LLM provider model so the WebUI and service layer share one allowlist. The WebUI stores a stable business value in `config.app`; the OpenAI request path omits the parameter for `auto` and forwards it only for valid manual selections.

**Tech Stack:** Python 3.11, Streamlit 1.59, OpenAI Python SDK 2.24, TOML, unittest/pytest, Streamlit AppTest.

## Global Constraints

- The setting is visible only when `llm_provider = "openai"`.
- The stable option values are exactly `auto`, `low`, `medium`, `high`, `xhigh`, `max`, and `ultra`.
- Missing, blank, or unknown configuration values normalize to `auto`.
- `auto` must omit `reasoning_effort` from the SDK request.
- Manual values must be passed unchanged as `reasoning_effort`.
- Non-OpenAI providers must retain their current request arguments.
- Do not read, copy, or modify `C:\Users\<user>\.codex\auth.json`.
- Do not modify files under `E:\tools\openai-oauth`.
- Do not add a dependency or refactor the generic provider field system.

---

## File Structure

- `app/models/llm_provider.py`: owns the supported reasoning-effort values and normalization rule.
- `app/services/llm.py`: converts the normalized OpenAI setting into optional Chat Completions keyword arguments.
- `webui/Main.py`: renders and persists the OpenAI-only selectbox.
- `webui/i18n/*.json`: supplies the label, seven option names, and help text in all supported interface languages.
- `config.example.toml`: documents the new default configuration entry.
- `test/services/test_llm.py`: verifies normalization, omission, forwarding, and provider isolation.
- `test/services/test_webui_llm_settings.py`: verifies actual Streamlit rendering and persistence.

### Task 1: Define the Shared Configuration Contract

**Files:**
- Modify: `app/models/llm_provider.py:1-30`
- Modify: `config.example.toml:90-95`
- Test: `test/services/test_llm.py:12-18`
- Test: `test/services/test_llm.py:217-320`

**Interfaces:**
- Produces: `OPENAI_REASONING_EFFORT_OPTIONS: tuple[str, ...]`
- Produces: `normalize_openai_reasoning_effort(value: object) -> str`
- Consumes: no new interface.

- [ ] **Step 1: Write the failing normalization tests**

Add the new symbols to the import from `app.models.llm_provider`, then add:

```python
def test_openai_reasoning_effort_options_are_stable(self):
    self.assertEqual(
        OPENAI_REASONING_EFFORT_OPTIONS,
        ("auto", "low", "medium", "high", "xhigh", "max", "ultra"),
    )

def test_openai_reasoning_effort_normalization_is_fail_closed(self):
    for value in (None, "", "  ", "unexpected", 123):
        with self.subTest(value=value):
            self.assertEqual(normalize_openai_reasoning_effort(value), "auto")

    self.assertEqual(normalize_openai_reasoning_effort(" HIGH "), "high")
    self.assertEqual(normalize_openai_reasoning_effort("ultra"), "ultra")
```

- [ ] **Step 2: Run the tests and verify the missing-interface failure**

Run:

```powershell
.\.venv\Scripts\python.exe -m pytest test\services\test_llm.py -k "reasoning_effort_options or reasoning_effort_normalization" -v
```

Expected: collection fails because the two imported symbols do not exist.

- [ ] **Step 3: Add the allowlist and normalizer**

Add near `DEFAULT_LLM_PROVIDER_ID`:

```python
OPENAI_REASONING_EFFORT_OPTIONS = (
    "auto",
    "low",
    "medium",
    "high",
    "xhigh",
    "max",
    "ultra",
)


def normalize_openai_reasoning_effort(value: object) -> str:
    normalized = str(value or "").strip().lower()
    if normalized not in OPENAI_REASONING_EFFORT_OPTIONS:
        return "auto"
    return normalized
```

Add beneath the OpenAI model configuration in `config.example.toml`:

```toml
# Reasoning depth: auto, low, medium, high, xhigh, max, or ultra.
# "auto" keeps the selected model's own default.
openai_reasoning_effort = "auto"
```

- [ ] **Step 4: Run the focused tests**

Run:

```powershell
.\.venv\Scripts\python.exe -m pytest test\services\test_llm.py -k "reasoning_effort_options or reasoning_effort_normalization" -v
```

Expected: 2 passed.

- [ ] **Step 5: Commit the shared contract**

```powershell
git add -- app\models\llm_provider.py config.example.toml test\services\test_llm.py
git commit -m "feat: define OpenAI reasoning effort options"
```

### Task 2: Forward Manual Depth to OpenAI Requests

**Files:**
- Modify: `app/services/llm.py:12`
- Modify: `app/services/llm.py:130-145`
- Modify: `app/services/llm.py:377-384`
- Test: `test/services/test_llm.py:726-790`

**Interfaces:**
- Consumes: `normalize_openai_reasoning_effort(value: object) -> str`
- Produces: `_get_openai_reasoning_effort_kwargs(llm_provider: str) -> dict[str, str]`

- [ ] **Step 1: Write failing request-option tests**

Add this fake OpenAI client helper inside `TestLiteLLMProvider`:

```python
def _fake_openai_completion(self):
    class FakeCompletions:
        def create(self, **kwargs):
            self.kwargs = kwargs
            message = types.SimpleNamespace(content="hello")
            choice = types.SimpleNamespace(message=message)
            return types.SimpleNamespace(choices=[choice])

    fake_completions = FakeCompletions()
    fake_client = types.SimpleNamespace(
        chat=types.SimpleNamespace(completions=fake_completions)
    )
    return fake_completions, fake_client
```

Then add:

```python
def test_openai_manual_reasoning_effort_is_forwarded(self):
    for effort in OPENAI_REASONING_EFFORT_OPTIONS[1:]:
        with self.subTest(effort=effort):
            config.app["llm_provider"] = "openai"
            config.app["openai_api_key"] = "local-proxy"
            config.app["openai_base_url"] = "http://127.0.0.1:10531/v1"
            config.app["openai_model_name"] = "gpt-5.6-sol"
            config.app["openai_reasoning_effort"] = effort
            fake_completions, fake_client = self._fake_openai_completion()

            with (
                patch.object(llm, "OpenAI", return_value=fake_client),
                patch.object(llm, "ChatCompletion", types.SimpleNamespace),
            ):
                result = llm._generate_response("Say hello")

            self.assertEqual(fake_completions.kwargs["reasoning_effort"], effort)
            self.assertEqual(result, "hello")

def test_openai_auto_and_invalid_reasoning_effort_are_omitted(self):
    for effort in (None, "", "auto", "unsupported"):
        with self.subTest(effort=effort):
            config.app["llm_provider"] = "openai"
            config.app["openai_api_key"] = "local-proxy"
            config.app["openai_base_url"] = "http://127.0.0.1:10531/v1"
            config.app["openai_model_name"] = "gpt-5.6-sol"
            config.app["openai_reasoning_effort"] = effort
            fake_completions, fake_client = self._fake_openai_completion()

            with (
                patch.object(llm, "OpenAI", return_value=fake_client),
                patch.object(llm, "ChatCompletion", types.SimpleNamespace),
            ):
                llm._generate_response("Say hello")

            self.assertNotIn("reasoning_effort", fake_completions.kwargs)
```

- [ ] **Step 2: Run the request tests and verify failure**

Run:

```powershell
.\.venv\Scripts\python.exe -m pytest test\services\test_llm.py -k "manual_reasoning_effort or invalid_reasoning_effort" -v
```

Expected: the manual-value test fails because `reasoning_effort` is absent.

- [ ] **Step 3: Build optional request keyword arguments**

Import `normalize_openai_reasoning_effort` and add:

```python
def _get_openai_reasoning_effort_kwargs(llm_provider: str) -> dict[str, str]:
    if llm_provider != "openai":
        return {}

    effort = normalize_openai_reasoning_effort(
        config.app.get("openai_reasoning_effort", "auto")
    )
    if effort == "auto":
        return {}
    return {"reasoning_effort": effort}
```

Change the ordinary OpenAI-compatible request to:

```python
request_kwargs = {
    "model": model_name,
    "messages": [{"role": "user", "content": prompt}],
}
request_kwargs.update(_get_openai_reasoning_effort_kwargs(llm_provider))
response = client.chat.completions.create(**request_kwargs)
```

- [ ] **Step 4: Run request and provider-regression tests**

Run:

```powershell
.\.venv\Scripts\python.exe -m pytest test\services\test_llm.py -v
```

Expected: all tests pass, including existing exact-argument assertions for AIHubMix, AIML API, EvoLink, VolcEngine, Groq, Ollama, MiMo, Cloudflare, ModelScope, Azure, and LiteLLM.

- [ ] **Step 5: Commit request forwarding**

```powershell
git add -- app\services\llm.py test\services\test_llm.py
git commit -m "feat: forward OpenAI reasoning effort"
```

### Task 3: Add the OpenAI-Only WebUI Control

**Files:**
- Create: `test/services/test_webui_llm_settings.py`
- Modify: `webui/Main.py:31-36`
- Modify: `webui/Main.py:1957-1993`
- Modify: `webui/i18n/de.json`
- Modify: `webui/i18n/en.json`
- Modify: `webui/i18n/es.json`
- Modify: `webui/i18n/id.json`
- Modify: `webui/i18n/pt.json`
- Modify: `webui/i18n/ru.json`
- Modify: `webui/i18n/tr.json`
- Modify: `webui/i18n/vi.json`
- Modify: `webui/i18n/zh.json`

**Interfaces:**
- Consumes: `OPENAI_REASONING_EFFORT_OPTIONS`
- Consumes: `normalize_openai_reasoning_effort(value: object) -> str`
- Produces: persisted `config.app["openai_reasoning_effort"]`.

- [ ] **Step 1: Write failing Streamlit behavior tests**

Create `test/services/test_webui_llm_settings.py` with AppTest coverage that:

```python
def test_openai_reasoning_effort_control_defaults_and_persists():
    test_app = dict(
        config.app,
        llm_provider="openai",
        openai_reasoning_effort="",
    )
    with (
        patch.object(config, "app", test_app),
        patch.object(config, "save_config"),
    ):
        app = AppTest.from_file(str(WEBUI_MAIN), default_timeout=30)
        app.session_state["ui_language"] = "zh"
        app.run()

        control = _widget_by_key(
            app.selectbox,
            "openai_reasoning_effort_select",
        )
        assert control.value == "auto"
        assert list(control.options) == [
            "自动（模型默认）",
            "低",
            "中",
            "高",
            "超高",
            "最高",
            "极限",
        ]

        control.set_value("high").run()
        assert config.app["openai_reasoning_effort"] == "high"
        assert [str(item.value) for item in app.exception] == []


def test_reasoning_effort_control_is_hidden_for_non_openai_provider():
    test_app = dict(config.app, llm_provider="moonshot")
    with (
        patch.object(config, "app", test_app),
        patch.object(config, "save_config"),
    ):
        app = AppTest.from_file(str(WEBUI_MAIN), default_timeout=30)
        app.session_state["ui_language"] = "zh"
        app.run()

    keys = [str(getattr(item, "key", "")) for item in app.selectbox]
    assert not any(key.startswith("openai_reasoning_effort_select") for key in keys)
    assert [str(item.value) for item in app.exception] == []
```

The file also defines `_widget_by_key(elements, key)` using the stable-key pattern already used in `test_webui_tts_settings.py`.

- [ ] **Step 2: Run the WebUI test and verify failure**

Run:

```powershell
.\.venv\Scripts\python.exe -m pytest test\services\test_webui_llm_settings.py -v
```

Expected: the OpenAI test fails because no reasoning-effort selectbox exists.

- [ ] **Step 3: Add complete localized copy**

Add these static keys to every locale so the existing AST and locale-parity tests remain enforceable:

```json
"Reasoning Effort": "...",
"Reasoning Effort Auto": "...",
"Reasoning Effort Low": "...",
"Reasoning Effort Medium": "...",
"Reasoning Effort High": "...",
"Reasoning Effort XHigh": "...",
"Reasoning Effort Max": "...",
"Reasoning Effort Ultra": "...",
"Reasoning Effort Help": "..."
```

The Chinese values are respectively:

```text
思考深度
自动（模型默认）
低
中
高
超高
最高
极限
自动模式使用模型默认深度；深度越高，通常响应越慢、额度消耗越多。
```

Use these exact values for the remaining locales:

| Locale | Label | Auto | Low | Medium | High | XHigh | Max | Ultra | Help |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `en` | Reasoning Effort | Auto (Model Default) | Low | Medium | High | Extra High | Maximum | Ultra | Auto uses the model default. Higher depth usually takes longer and uses more quota. |
| `de` | Denktiefe | Automatisch (Modellstandard) | Niedrig | Mittel | Hoch | Sehr hoch | Maximum | Extrem | Automatisch verwendet den Modellstandard. Eine höhere Tiefe dauert meist länger und verbraucht mehr Kontingent. |
| `es` | Profundidad de razonamiento | Automático (predeterminado del modelo) | Baja | Media | Alta | Muy alta | Máxima | Extrema | El modo automático usa el valor predeterminado del modelo. Una mayor profundidad suele tardar más y consumir más cuota. |
| `id` | Kedalaman penalaran | Otomatis (bawaan model) | Rendah | Sedang | Tinggi | Sangat tinggi | Maksimum | Ekstrem | Mode otomatis menggunakan bawaan model. Kedalaman yang lebih tinggi biasanya lebih lambat dan memakai lebih banyak kuota. |
| `pt` | Profundidade de raciocínio | Automático (padrão do modelo) | Baixa | Média | Alta | Muito alta | Máxima | Extrema | O modo automático usa o padrão do modelo. Uma profundidade maior geralmente demora mais e consome mais cota. |
| `ru` | Глубина рассуждений | Авто (по умолчанию модели) | Низкая | Средняя | Высокая | Очень высокая | Максимальная | Предельная | Автоматический режим использует настройку модели по умолчанию. Большая глубина обычно работает дольше и расходует больше квоты. |
| `tr` | Akıl yürütme derinliği | Otomatik (model varsayılanı) | Düşük | Orta | Yüksek | Çok yüksek | En yüksek | Aşırı | Otomatik mod model varsayılanını kullanır. Daha yüksek derinlik genellikle daha uzun sürer ve daha fazla kota tüketir. |
| `vi` | Độ sâu suy luận | Tự động (mặc định của mô hình) | Thấp | Trung bình | Cao | Rất cao | Tối đa | Cực đại | Chế độ tự động dùng mặc định của mô hình. Độ sâu cao hơn thường phản hồi lâu hơn và dùng nhiều hạn mức hơn. |

- [ ] **Step 4: Render and persist the selectbox**

Import the shared constants and normalizer. Immediately after the model-name control, add an OpenAI-only block with a static translation map:

```python
if llm_provider == "openai":
    reasoning_effort_labels = {
        "auto": tr("Reasoning Effort Auto"),
        "low": tr("Reasoning Effort Low"),
        "medium": tr("Reasoning Effort Medium"),
        "high": tr("Reasoning Effort High"),
        "xhigh": tr("Reasoning Effort XHigh"),
        "max": tr("Reasoning Effort Max"),
        "ultra": tr("Reasoning Effort Ultra"),
    }
    saved_reasoning_effort = normalize_openai_reasoning_effort(
        config.app.get("openai_reasoning_effort", "auto")
    )
    with llm_form_panel:
        selected_reasoning_effort = stable_selectbox(
            tr("Reasoning Effort"),
            options=OPENAI_REASONING_EFFORT_OPTIONS,
            default_value=saved_reasoning_effort,
            key="openai_reasoning_effort_select",
            format_func=lambda value: reasoning_effort_labels[value],
            help=tr("Reasoning Effort Help"),
        )
    config.app["openai_reasoning_effort"] = normalize_openai_reasoning_effort(
        selected_reasoning_effort
    )
```

Keep the existing API Key, Base URL, model-name, generic extra-field, connection-test, and save behavior unchanged.

- [ ] **Step 5: Run WebUI and localization tests**

Run:

```powershell
.\.venv\Scripts\python.exe -m pytest test\services\test_webui_llm_settings.py test\services\test_webui_i18n.py -v
```

Expected: all tests pass.

- [ ] **Step 6: Commit the user interface**

```powershell
git add -- webui\Main.py webui\i18n test\services\test_webui_llm_settings.py
git commit -m "feat: add OpenAI reasoning effort selector"
```

### Task 4: Full Regression and Local Acceptance

**Files:**
- Verify: `config.toml`
- Verify: `storage/logs/`
- Verify: `C:\Users\<user>\.codex\auth.json`

**Interfaces:**
- Consumes: the complete UI-to-request configuration path.
- Produces: verified local runtime with the selector available at `http://127.0.0.1:8501`.

- [ ] **Step 1: Run formatting and focused regression checks**

Run:

```powershell
.\.venv\Scripts\python.exe -m black --check app\models\llm_provider.py app\services\llm.py webui\Main.py test\services\test_llm.py test\services\test_webui_llm_settings.py
.\.venv\Scripts\python.exe -m pytest test\services\test_llm.py test\services\test_webui_llm_settings.py test\services\test_webui_i18n.py -v
```

Expected: formatting and all selected tests pass.

- [ ] **Step 2: Capture the Codex credential hash without exposing content**

Run:

```powershell
Get-FileHash -LiteralPath 'C:\Users\<user>\.codex\auth.json' -Algorithm SHA256 | Select-Object -ExpandProperty Hash
```

Store only the hash for comparison; never print or read the credential content.

- [ ] **Step 3: Back up the MoneyPrinterTurbo configuration**

Create a timestamped copy of `E:\tools\MoneyPrinterTurbo\config.toml` in the same directory using `Copy-Item -LiteralPath`. Do not overwrite the existing `config.toml.backup-before-openai-oauth-20260725`.

- [ ] **Step 4: Restart only the two local application processes**

Resolve the exact process command lines and listening PIDs first. Stop only the process listening on `127.0.0.1:8501` whose command contains `MoneyPrinterTurbo`, and the process listening on `127.0.0.1:10531` whose command contains `openai-oauth`. Relaunch them hidden with their existing working directories and arguments.

- [ ] **Step 5: Verify runtime health and real model behavior**

Check:

```powershell
Invoke-WebRequest -UseBasicParsing -Uri 'http://127.0.0.1:8501' -TimeoutSec 15
Invoke-WebRequest -UseBasicParsing -Uri 'http://127.0.0.1:10531/health' -TimeoutSec 15
```

Then execute `app.services.llm.test_connection()` inside the MoneyPrinterTurbo virtual environment with the current provider, Base URL, API key, and model. Verify both `auto` and one supported manual value return success and Chinese text generation still works. Restore `auto` after the manual-value check unless the user explicitly selects another default.

- [ ] **Step 6: Verify persistence and credential isolation**

Reload `config.toml` as TOML and assert `openai_reasoning_effort` contains a valid stable value. Recompute the SHA-256 of `C:\Users\<user>\.codex\auth.json` and assert it matches Step 2.

- [ ] **Step 7: Inspect final repository state**

Run:

```powershell
git diff --check
git status --short
git log -4 --oneline
```

Expected: no tracked uncommitted implementation changes; only pre-existing or newly documented configuration backups may remain untracked.
