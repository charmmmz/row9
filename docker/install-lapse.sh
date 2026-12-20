#!/bin/sh
set -eu

# Keep the voice detector, runtime and licence next to the CLI.
version=2.6.0
case "$1" in
    amd64) sha256=7950052c700fc51435ad7a89aa07f2e9d798874be044489338df588d768a2403 ;;
    arm64) sha256=4b9d2c314a1e475c15784a0e721a01e44b79ce3a892be3539c66e932eda4cef5 ;;
    *) echo "Unsupported LAPSE architecture: $1" >&2; exit 1 ;;
esac

curl -fsSL --retry 3 "https://github.com/Schwponaco-org/lapse/releases/download/v$version/lapse-linux-musl-$1.tar.gz" -o /tmp/lapse.tar.gz
echo "$sha256  /tmp/lapse.tar.gz" | sha256sum -c -
mkdir -p /opt/lapse
tar -xzf /tmp/lapse.tar.gz -C /opt/lapse --strip-components=1
