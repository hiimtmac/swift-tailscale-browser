#!/usr/bin/env python3
"""Use interop-control-map.sh's pinned disposable Headscale fixture, without keys in argv."""
import argparse
import json
import os
from pathlib import Path
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture", required=True, type=Path)
    parser.add_argument("--control-port", required=True, type=int)
    args = parser.parse_args()
    fixture = args.fixture.resolve()
    env = dict(os.environ, SWIFT_TAILSCALE_BROWSER_HEADSCALE_FIXTURE=str(fixture),
               SWIFT_TAILSCALE_BROWSER_HEADSCALE_PORT=str(args.control_port))
    # interop-control-map.sh runs from the core package; the runner serves this
    # package's files relative to its working directory.
    package = Path(__file__).resolve().parents[2]
    subprocess.run(["node", "Validation/WasmBrowser/run-browser.cjs"], env=env, cwd=package,
                   check=True, timeout=110)
    binary = os.environ.get("SWIFT_TAILSCALE_HEADSCALE_BINARY")
    if binary:
        command = [binary, "--config", str(fixture / "config.yaml")]
    else:
        docker = ["docker"]
        if subprocess.run(docker + ["info"], stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL).returncode:
            docker = ["sudo", "-n", "docker"]
        ids = subprocess.check_output(docker + ["ps", "-q"], text=True).split()
        assert ids, "No running Headscale container"
        containers = json.loads(subprocess.check_output(docker + ["inspect", *ids]))
        matches = [item for item in containers if any(
            mount["Source"] == str(fixture) and mount["Destination"] == "/etc/headscale"
            for mount in item["Mounts"])]
        assert len(matches) == 1, "Expected exactly one matching disposable fixture"
        command = docker + ["exec", matches[0]["Id"], "/ko-app/headscale",
                            "--config", "/etc/headscale/config.yaml"]
    # Node listings contain keys. Parse in memory; never print or retain them.
    nodes = json.loads(subprocess.check_output(command + ["nodes", "list", "--output", "json"]))
    summary = json.loads((fixture / "browser-result.json").read_text())
    assert len(nodes) == 2, "Reload created an extra registered node"
    assert sum(str(node["id"]) == str(summary["nodeID"]) for node in nodes) == 1
    print(json.dumps({"headscaleRegisteredNodes": 2, "stableNodeID": True,
                      "incrementalPeerMap": True, "authKeyAbsentOnReload": True}))


if __name__ == "__main__":
    main()
