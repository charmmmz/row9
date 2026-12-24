"""Prepare the disposable Row 9 container's configuration from the repository template."""

import socket
from pathlib import Path

from ruamel.yaml import YAML

yaml = YAML()
config = yaml.load(Path("/nas-tools/config/config.yaml"))
config["app"].update(
    {"web_host": "127.0.0.1", "web_port": 3000, "lan_discovery": False, "debug": False}
)
config["trawl"]["host"] = "http://trawl:8191"
config["jackett"]["host"] = "http://jackett:9117"
address = socket.gethostbyname("row9lab")
config["trawl"]["render_proxy"].update(
    {
        "enabled": True,
        "indexers": {"1337x": 8714, "uindex": 8715, "torrentdownload": 8716},
        "origin": f"http://{address}:8712",
        "bind": address,
        "ready_selector": "#results li:nth-child(10) a",
    }
)
with Path("/config/config.yaml").open("x", encoding="utf-8") as output:
    yaml.dump(config, output)
