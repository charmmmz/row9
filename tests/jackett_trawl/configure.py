"""Prepare the disposable Row 9 container's configuration from the repository template."""

from pathlib import Path

from ruamel.yaml import YAML

yaml = YAML()
config = yaml.load(Path("/nas-tools/config/config.yaml"))
config["app"].update(
    {"web_host": "127.0.0.1", "web_port": 3000, "lan_discovery": False, "debug": False}
)
config["trawl"]["host"] = "http://127.0.0.1:8191"
config["trawl"]["render_proxy"].update(
    {
        "enabled": True,
        "origin": "http://127.0.0.1:8712",
        "ready_selector": "#results li:nth-child(10) a",
    }
)
with Path("/config/config.yaml").open("x", encoding="utf-8") as output:
    yaml.dump(config, output)
