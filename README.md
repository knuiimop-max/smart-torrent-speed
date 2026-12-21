# Adaptive Torrent Limiter

A Bash script that automatically adjusts qBittorrent speed limits based on network latency.

When someone uses the internet, the script reduces torrent speeds to keep the connection responsive. When the network becomes stable again, it gradually increases the speed.

## Features

- Automatic speed adjustment
- Ping and packet loss monitoring
- Gradual speed recovery
- Configurable settings
- Restores previous speed limits when stopped

## Requirements

- Linux
- Bash
- qBittorrent with WebUI enabled
- curl
- ping

## Installation

```bash
git clone https://github.com/YOUR_USERNAME/adaptive-torrent-limiter.git
cd adaptive-torrent-limiter
chmod +x qb-throttle.sh
```

## Usage

Set your qBittorrent WebUI credentials:

```bash
export QB_USER=admin
read -rs QB_PASS
export QB_PASS
```

Run the script:

```bash
./qb-throttle.sh
```

Press `Ctrl+C` to stop the script.

## Configuration

You can change the speed limits and latency thresholds at the beginning of `qb-throttle.sh`.

## License

MIT License.
