# Hop

A lightweight macOS menu bar monitor for Clash / mihomo, with optional Tailscale peer status and ping checks.

![Hop](docs/screenshot.png)

## Requirements

- macOS 13+
- Clash / mihomo with `external-controller` enabled (defaults to `127.0.0.1:9090`)
- Optional: `tailscale` CLI for Tailnet status and latency probes

## Install

```sh
brew install --cask --no-quarantine cara4e/tap/hop
```

## Build & Run

```sh
./build.sh
./run.sh
```