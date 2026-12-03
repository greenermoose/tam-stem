# Opt-in theme recovery proof worker: runs inside dbus-run-session with a
# private D-Bus and dconf profile. Paths come from the environment.
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ENGINE = Path(os.environ["TAMLINUX_THEME_ENGINE_PATH"])
ADAPTER = Path(os.environ["TAM_THEME_ADAPTER"])


def worker():
    spec = importlib.util.spec_from_file_location("theme_engine_proof", ENGINE)
    engine = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(engine)
    prefix = "/org/gnome/desktop/interface/"
    before = {prefix + "color-scheme": None, prefix + "gtk-theme": "'Personal'",
              prefix + "icon-theme": None}
    subprocess.run(["dconf", "write", prefix + "gtk-theme", "'Personal'"], check=True)
    assert (Path(os.environ["XDG_CONFIG_HOME"]) / "dconf/tamlinux_proof").is_file()
    assert engine.gtk_read(shutil.which("dconf")) == before
    settings = Path(os.environ["XDG_CONFIG_HOME"]) / "sample.conf"
    settings.write_text("original\n")
    try:
        with engine.transaction("real-dconf-proof", [settings],
                                shutil.which("dconf")) as journal:
            subprocess.run([str(ADAPTER)], check=True)
            observed = engine.gtk_read(shutil.which("dconf"))
            assert observed[prefix + "color-scheme"] == "'prefer-dark'"
            assert observed[prefix + "gtk-theme"] == "'Adwaita-dark'"
            assert observed[prefix + "icon-theme"] == "'Yaru-blue'"
            settings.write_text("later edit\n")
            raise ValueError("injected later failure")
    except ValueError as error:
        assert str(error) == "injected later failure", error
    assert engine.gtk_read(shutil.which("dconf")) == before
    assert settings.read_text() == "original\n"
    record = json.loads((journal.directory / "manifest.json").read_text())
    assert record["status"] == "restored-after-failure"
    assert record["gtkBefore"] == before
    assert record["gtkAfterFailure"] == observed
    assert (journal.directory / record["files"][0]["afterFailure"]["saved"]).read_text() == "later edit\n"
    print("isolated dconf and file recovery passed")


worker()
