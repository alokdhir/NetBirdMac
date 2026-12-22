#!/bin/bash
# Regenerate the Swift gRPC client from NetBird's daemon.proto.
# daemon.proto is NetBird's internal UI<->daemon API and can change between
# releases: regenerate for the tag matching the installed daemon.
#
#   scripts/gen-proto.sh [tag]    default: the installed daemon's version
#
# Needs: brew install protobuf swift-protobuf protoc-gen-grpc-swift
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-v$(netbird version 2>/dev/null)}"
OUT=Sources/NetBirdCore/Generated
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

curl -fsSL "https://raw.githubusercontent.com/netbirdio/netbird/$TAG/client/proto/daemon.proto" -o "$TMP/daemon.proto"
mkdir -p "$OUT"
protoc -I "$TMP" \
	--swift_out="$OUT" --swift_opt=Visibility=Public \
	--grpc-swift-2_out="$OUT" --grpc-swift-2_opt=Visibility=Public,Server=false \
	"$TMP/daemon.proto"
echo "$TAG" > "$OUT/DAEMON_PROTO_VERSION"
echo "generated from $TAG into $OUT"
