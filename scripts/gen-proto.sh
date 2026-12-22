#!/bin/bash
# Regenerate the Swift message types from NetBird's daemon.proto.
# daemon.proto is NetBird's internal UI<->daemon API and can change between
# releases: regenerate for the tag matching the installed daemon, then run
# `swift test` (DaemonRPCTests checks our declared RPCs against the proto).
#
#   scripts/gen-proto.sh [tag]    default: the installed daemon's version
#
# Needs: brew install protobuf swift-protobuf
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-v$(netbird version 2>/dev/null)}"
OUT=Sources/NetBirdCore/Generated
mkdir -p "$OUT"
rm -f "$OUT"/*.swift

curl -fsSL "https://raw.githubusercontent.com/netbirdio/netbird/$TAG/client/proto/daemon.proto" -o "$OUT/daemon.proto"
protoc -I "$OUT" --swift_out="$OUT" --swift_opt=Visibility=Public "$OUT/daemon.proto"
echo "$TAG" > "$OUT/DAEMON_PROTO_VERSION"
echo "generated from $TAG into $OUT"
