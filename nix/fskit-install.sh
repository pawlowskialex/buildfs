# Signs the Nix-built BuildFS.app with a developer identity from the login keychain,
# installs it as ~/Applications/BuildFS.app and registers its FSKit module. Does
# nothing if that build, identity and profile are already installed.
#
# Usage: fskit-install <BuildFS.app> <identity> <provisioning profile> <entitlements>

src=$1
identity=$2
profile=$3
entitlements=$4

app="$HOME/Applications/BuildFS.app"
id=com.pawlowskialex.buildfs.fsmodule
stamp="$HOME/Library/Application Support/buildfs/fskit-installed"
lsregister=/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister
plistbuddy=/usr/libexec/PlistBuddy

want="$src $identity $(shasum -a 256 < "$profile" | cut -d' ' -f1)"
if [[ -d $app && -f $stamp && "$(< "$stamp")" == "$want" ]]; then
  exit 0
fi

if ! /usr/bin/security find-identity -v -p codesigning | grep -qF -- "$identity"; then
  echo "buildfs: no code signing identity \"$identity\" in the keychain. Valid identities:" >&2
  /usr/bin/security find-identity -v -p codesigning >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

/usr/bin/security cms -D -i "$profile" > "$work/profile.plist"
team=$("$plistbuddy" -c "Print :TeamIdentifier:0" "$work/profile.plist")
appid=$("$plistbuddy" -c "Print :Entitlements:com.apple.application-identifier" "$work/profile.plist")
if [[ $appid != "$team.$id" ]]; then
  echo "buildfs: $profile is for $appid, not $team.$id." >&2
  exit 1
fi
if ! "$plistbuddy" -c "Print :Entitlements:com.apple.developer.fskit.fsmodule" "$work/profile.plist" > /dev/null 2>&1; then
  echo "buildfs: $profile doesn't grant com.apple.developer.fskit.fsmodule; add the FSKit Module capability to the App ID." >&2
  exit 1
fi
if ! "$plistbuddy" -c "Print :ProvisionsAllDevices" "$work/profile.plist" > /dev/null 2>&1; then
  udid=$(/usr/sbin/system_profiler SPHardwareDataType | sed -nE 's/^ *Provisioning UDID: (.*)$/\1/p')
  if ! "$plistbuddy" -c "Print :ProvisionedDevices" "$work/profile.plist" | grep -qF -- "$udid"; then
    echo "buildfs: $profile doesn't include this Mac ($udid); register it and download the profile again." >&2
    exit 1
  fi
fi

cp -R "$src" "$work/BuildFS.app"
chmod -R u+w "$work/BuildFS.app"
appex="$work/BuildFS.app/Contents/Extensions/BuildFSExtension.appex"
cp "$profile" "$appex/Contents/embedded.provisionprofile"

cp "$entitlements" "$work/entitlements.plist"
chmod u+w "$work/entitlements.plist"
"$plistbuddy" -c "Add :com.apple.application-identifier string $appid" "$work/entitlements.plist"
"$plistbuddy" -c "Add :com.apple.developer.team-identifier string $team" "$work/entitlements.plist"

/usr/bin/codesign --force --sign "$identity" --entitlements "$work/entitlements.plist" "$appex"
/usr/bin/codesign --force --sign "$identity" "$work/BuildFS.app"
/usr/bin/codesign --verify --strict --deep "$work/BuildFS.app"

# Forget every other registered copy, such as one installed by fskit/install.sh
# into the same place or left in a build directory.
/usr/bin/pluginkit -m -v -i "$id" 2> /dev/null | sed -nE 's/^.*[[:space:]](\/.*\.appex)$/\1/p' | while read -r p; do
  /usr/bin/pluginkit -r "$p" 2> /dev/null || true
  "$lsregister" -u "${p%/Contents/Extensions/*}" 2> /dev/null || true
done

mkdir -p "$HOME/Applications"
rm -rf "$app"
mv "$work/BuildFS.app" "$app"
"$app/Contents/MacOS/BuildFS" > /dev/null
/usr/bin/pluginkit -a "$app/Contents/Extensions/BuildFSExtension.appex"
/usr/bin/pluginkit -e use -i "$id" 2> /dev/null || true
# Running volumes die with the old extension; the mount agents bring them back.
/usr/bin/pkill -f BuildFSExtension.appex 2> /dev/null || true

mkdir -p "$(dirname "$stamp")"
printf '%s\n' "$want" > "$stamp"
echo "buildfs: installed the FSKit module signed by \"$identity\"."
