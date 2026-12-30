#!/bin/bash
# Offline tests. Supply an unmodified ZIP from the release specified in install.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# == 1 && -f $1 ]] || { echo "Usage: Tests/InstallTests.sh /absolute/path/to/release.zip" >&2; exit 2; }
fixture=$1
scratch=$(mktemp -d "${TMPDIR:-/tmp}/shengbu-installer-test.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
export HOME="$scratch/用户 test"
mkdir -p "$HOME/Library/Preferences"
printf 'preserve\n' > "$HOME/Library/Preferences/local.shengbu.mixer.plist"

# Load just the installer functions. Simulate network, hardware and LaunchServices.
sed -e '/^main "\$@"$/d' -e 's|"/Applications/\$APP"|"\$scratch/system/\$APP"|g' install.sh > "$scratch/functions.sh"
source "$scratch/functions.sh"
dest="$HOME/Applications/$APP"
fetch_release() { cp "$fixture" "$1"; }
open() { printf '%s\n' "$*" >> "$scratch/opened"; }
uname() { if [[ $1 == -s ]]; then echo Darwin; else echo "${arch:-arm64}"; fi; }
sysctl() { echo "${arm:-1}"; }
sw_vers() { echo "${version:-14.2}"; }
pgrep() { return "${process_status:-1}"; }
run() { (main "$@"); }
expect_failure() {
    local pattern=$1 code
    set +e
    (set -e; main --no-open) >"$scratch/error" 2>&1
    code=$?
    set -e
    if (( code == 0 )) || ! grep -Fq "$pattern" "$scratch/error"; then
        cat "$scratch/error" >&2
        exit 1
    fi
}
version=14.1.2 expect_failure '14.2'
arch=x86_64 arm=0 expect_failure 'Intel'
[[ ! -e "$dest" ]]
arch=x86_64 arm=1 run --no-open
[[ ! -e "$scratch/opened" && -x "$dest/Contents/MacOS/Shengbu" ]]
first=$(stat -f %i "$dest")
version=27.3 run
[[ $(cat "$scratch/opened") == "$dest --args --show" && $(stat -f %i "$dest") == "$first" ]]
echo 'PASS: compatibility, Rosetta, initial install, repeated install, launch request'
printf broken > "$scratch/corrupt.zip"
fixture="$scratch/corrupt.zip" expect_failure 'SHA-256'
[[ $(stat -f %i "$dest") == "$first" ]]
mv "$dest" "$scratch/original"
ln -s "$scratch/original" "$dest"
expect_failure '符号链接'
unlink "$dest"
mkdir "$dest"
expect_failure '已保留原文件'
rmdir "$dest"
mv "$scratch/original" "$dest"
echo 'PASS: bad checksum, symbolic link and unrelated destination preserved'

# Model older and newer builds by changing a test copy and signing it locally.
stamp() {
    plutil -replace CFBundleVersion -string "$1" "$dest/Contents/Info.plist"
    codesign -f -s - --timestamp=none "$dest" >/dev/null 2>&1
}
stamp "$((BUILD + 1))"
expect_failure '更新版本'
stamp "$((BUILD - 1))"
process_status=0 expect_failure '退出声部'
[[ $(bundle_value "$dest" CFBundleVersion) == "$((BUILD - 1))" ]]
run --no-open
[[ $(bundle_value "$dest" CFBundleVersion) == "$BUILD" ]]
backups=("$HOME"/Applications/.shengbu-backup.*/声部-"$((BUILD - 1))".app.backup)
[[ ${#backups[@]} == 1 && -d ${backups[0]} ]]
[[ $(bundle_value "${backups[0]}" CFBundleVersion) == "$((BUILD - 1))" ]]
[[ $(cat "$HOME/Library/Preferences/local.shengbu.mixer.plist") == preserve ]]
[[ ! -e "$HOME/Applications/.shengbu-install.lock" ]]
echo 'PASS: downgrade protection, running old build, upgrade backup and settings'
