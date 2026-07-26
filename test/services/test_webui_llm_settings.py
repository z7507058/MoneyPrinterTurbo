from pathlib import Path
from unittest.mock import patch

from streamlit.testing.v1 import AppTest

from app.config import config


ROOT_DIR = Path(__file__).parent.parent.parent
WEBUI_MAIN = ROOT_DIR / "webui" / "Main.py"


def _widget_by_key(elements, key: str):
    """使用稳定业务 key 定位会随界面语言增加后缀的 Streamlit 控件。"""
    return next(
        item
        for item in elements
        if str(getattr(item, "key", "")) == key
        or str(getattr(item, "key", "")).startswith(f"{key}_")
    )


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
        app.session_state["settings_dialog_open"] = True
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
        app.session_state["settings_dialog_open"] = True
        app.run()

    keys = [str(getattr(item, "key", "")) for item in app.selectbox]
    assert not any(key.startswith("openai_reasoning_effort_select") for key in keys)
    assert [str(item.value) for item in app.exception] == []
