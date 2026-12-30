#!/bin/sh
# Build outside the router. Do not overwrite Aether's managed companion.
set -eu
src=${1:?Usage: build-psiphon.sh PATH_TO_SHIRO_CORE amd64|arm64|arm OUTPUT}
arch=${2:?missing architecture}
out=${3:?missing output}
case "$arch" in amd64|arm64|arm) ;; *) exit 2 ;; esac
case "$out" in /*) ;; *) out=$PWD/$out ;; esac
rev=8d6342ec68dd6d6926939347d3372a28874a15c4
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git -C "$src" archive "$rev" >"$work/source.tar"
tar -xf "$work/source.tar" -C "$work"
cp "$(dirname "$0")/history.go" "$work/psiphon/aether_history.go"
cd "$work"
sed -i '/^func NoticeConnectedServerHash(.*{$/a\    recordAetherServer(hash, region, protocol)' psiphon/notice.go
grep -q 'recordAetherServer(hash' psiphon/notice.go
sed -i '/^func NoticeServerAlert(alert protocol.AlertRequest) {/a\    if alert.Reason == protocol.PSIPHON_API_ALERT_DISALLOWED_TRAFFIC { recordPolicyAlert() }' psiphon/notice.go
grep -q 'recordPolicyAlert()' psiphon/notice.go
export CGO_ENABLED=0 GOOS=linux GOARCH="$arch" GOARM=7
go build -mod=vendor -tags PSIPHON_ENABLE_INPROXY -trimpath \
    -ldflags "-s -w -X github.com/Psiphon-Labs/psiphon-tunnel-core/psiphon/common/buildinfo.buildRev=$rev" \
    -o "$out" ./ConsoleClient
