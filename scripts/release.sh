#!/bin/sh
# Archives and exports Hermes for TestFlight / App Store Connect.
#
#   scripts/release.sh [--build N] [--no-bump] [--allow-dirty] [--upload]
#
#   --build N       use build number N, an integer or up to three dotted ones (16.42; CI); default: project.yml + 1
#   --no-bump       keep the build number in project.yml (local dry run)
#   --allow-dirty   do not refuse to run when tracked files have uncommitted changes
#   --upload        upload to App Store Connect (destination "upload", through the Xcode account signed in)
#                   instead of only exporting the IPA
#   --manual-signing  sign with the installed Apple Distribution identity and the App Store profiles named below (CI),
#                   never creating certificates or profiles: the API key then only uploads (Developer role is enough)
#   -h, --help      this text
#
# Automatic signing needs either an Apple ID signed in under Xcode -> Settings -> Accounts (team X6MQJZ5R84, Admin or App
# Manager role), or an App Store Connect API key (Users and Access -> Integrations -> Team Keys, App Manager role). For the
# key export all three, and both xcodebuild calls use it; setting only some of them is an error:
#   ASC_KEY_PATH    path to the AuthKey_<id>.p8 file
#   ASC_KEY_ID      the key's ID
#   ASC_ISSUER_ID   the issuer ID shown above the keys list
#
# Output (gitignored): .build/release/Hermes-<version>-<build>.xcarchive and .build/release/export-<build>/.
# The script edits project.yml (the build number) but never commits: commit the bump yourself.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

build=""
bump=1
allow_dirty=0
upload=0
manual=0
# The App Store profiles of --manual-signing (Certificates, Identifiers & Profiles -> Profiles, by name).
profile_app="Hermes App Store"
profile_widgets="Hermes Widgets App Store"
profile_share="Hermes Share App Store"
profile_watch="Hermes Watch App Store"
profile_watch_widgets="Hermes Watch Widgets App Store"
# Bundle id -> profile, for the export. Only the bundles the archive holds are passed on, so a target that is not built
# yet (the watch app before it lands) needs no special case.
profiles_by_bundle="xyz.kuvshynov.hermes=$profile_app
xyz.kuvshynov.hermes.widgets=$profile_widgets
xyz.kuvshynov.hermes.share=$profile_share
xyz.kuvshynov.hermes.watchkitapp=$profile_watch
xyz.kuvshynov.hermes.watchkitapp.widgets=$profile_watch_widgets"
ASC_KEY_PATH=${ASC_KEY_PATH:-}
ASC_KEY_ID=${ASC_KEY_ID:-}
ASC_ISSUER_ID=${ASC_ISSUER_ID:-}
missing=""
[ -n "$ASC_KEY_PATH" ] || missing="$missing ASC_KEY_PATH"
[ -n "$ASC_KEY_ID" ] || missing="$missing ASC_KEY_ID"
[ -n "$ASC_ISSUER_ID" ] || missing="$missing ASC_ISSUER_ID"
case "$missing" in
"" | " ASC_KEY_PATH ASC_KEY_ID ASC_ISSUER_ID") ;;
*)
    echo "App Store Connect API key is partly configured; missing:$missing" >&2
    exit 2
    ;;
esac

usage() {
    sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
    --build)
        [ $# -ge 2 ] || { echo "--build needs a number" >&2; exit 2; }
        build=$2
        shift
        ;;
    --no-bump) bump=0 ;;
    --allow-dirty) allow_dirty=1 ;;
    --upload) upload=1 ;;
    --manual-signing) manual=1 ;;
    -h | --help)
        usage
        exit 0
        ;;
    *)
        echo "unknown option: $1" >&2
        usage >&2
        exit 2
        ;;
    esac
    shift
done

if [ -n "$build" ] && ! printf '%s' "$build" | grep -Eq '^[0-9]+(\.[0-9]+){0,2}$'; then
    echo "--build must be a positive integer or up to three dot-separated integers (16.42)" >&2
    exit 2
fi
if [ -n "$build" ] && [ "$bump" -eq 0 ]; then
    echo "--build and --no-bump contradict each other" >&2
    exit 2
fi

# 1. Clean tree (untracked files are fine).
if [ "$allow_dirty" -eq 0 ] && [ -n "$(git status --porcelain --untracked-files=no)" ]; then
    echo "Tracked files have uncommitted changes (commit them or pass --allow-dirty):" >&2
    git status --short --untracked-files=no >&2
    exit 1
fi

# 2. Version and build number.
current=$(sed -n 's/^[[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*"\{0,1\}\([0-9][0-9.]*\)"\{0,1\}[[:space:]]*$/\1/p' project.yml | head -n 1)
version=$(sed -n 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"\{0,1\}\([^"[:space:]]*\)"\{0,1\}[[:space:]]*$/\1/p' project.yml | head -n 1)
[ -n "$current" ] || { echo "CURRENT_PROJECT_VERSION not found in project.yml" >&2; exit 1; }
[ -n "$version" ] || { echo "MARKETING_VERSION not found in project.yml" >&2; exit 1; }

if [ "$bump" -eq 1 ]; then
    [ -n "$build" ] || build=$((${current%%.*} + 1))
    # Keep the quoting style of the line as it is.
    sed -E -i '' "s/^([[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*\"?)[0-9.]+(\"?[[:space:]]*)\$/\1${build}\2/" project.yml
    now=$(sed -n 's/^[[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*"\{0,1\}\([0-9][0-9.]*\)"\{0,1\}[[:space:]]*$/\1/p' project.yml | head -n 1)
    [ "$now" = "$build" ] || { echo "could not write build $build into project.yml" >&2; exit 1; }
    echo "Build number: $current -> $build"
else
    build=$current
    echo "Build number: $build (unchanged)"
fi

# 3. Project.
xcodegen generate --quiet

# 4. Archive.
out="$root/.build/release"
archive="$out/Hermes-$version-$build.xcarchive"
export_path="$out/export-$build"
mkdir -p "$out"
rm -rf "$archive" "$export_path"

# xcodebuild with the App Store Connect API key when one is configured (see the header).
xb() {
    if [ -n "$ASC_KEY_PATH" ]; then
        xcodebuild "$@" \
            -authenticationKeyPath "$ASC_KEY_PATH" \
            -authenticationKeyID "$ASC_KEY_ID" \
            -authenticationKeyIssuerID "$ASC_ISSUER_ID"
    else
        xcodebuild "$@"
    fi
}

if [ "$manual" -eq 1 ]; then
    set -- HERMES_SIGN_STYLE=Manual "HERMES_SIGN_IDENTITY=Apple Distribution" \
        "HERMES_PROFILE_APP=$profile_app" "HERMES_PROFILE_WIDGETS=$profile_widgets" "HERMES_PROFILE_SHARE=$profile_share" \
        "HERMES_PROFILE_WATCH=$profile_watch" "HERMES_PROFILE_WATCH_WIDGETS=$profile_watch_widgets"
else
    set -- -allowProvisioningUpdates
fi

echo "==> Archiving $version ($build)"
xb archive \
    -project Hermes.xcodeproj -scheme Hermes -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath "$archive" \
    "$@"

# 5. Export (or upload).
options="$root/Config/ExportOptions.plist"
if [ "$upload" -eq 1 ] || [ "$manual" -eq 1 ]; then
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    cp "$options" "$tmp/ExportOptions.plist"
    options="$tmp/ExportOptions.plist"
fi
if [ "$manual" -eq 1 ]; then
    plutil -replace signingStyle -string manual "$options"
    plutil -replace signingCertificate -string "Apple Distribution" "$options"
    # Map every signed bundle in the archive (app, extensions, the watch app and its extensions) to its profile; a bundle
    # with no profile listed above stops the export with its id, instead of an opaque xcodebuild signing error.
    /usr/libexec/PlistBuddy -c 'Delete :provisioningProfiles' "$options" 2> /dev/null || true
    /usr/libexec/PlistBuddy -c 'Add :provisioningProfiles dict' "$options"
    find "$archive/Products/Applications" \( -name '*.app' -o -name '*.appex' \) -type d > "$tmp/bundles"
    while IFS= read -r bundle; do
        id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Info.plist")
        profile=$(printf '%s\n' "$profiles_by_bundle" | awk -F= -v id="$id" '$1 == id { print $2 }')
        if [ -z "$profile" ]; then
            echo "error: no App Store profile for $id: add it to profiles_by_bundle in $0" >&2
            exit 1
        fi
        /usr/libexec/PlistBuddy -c "Add :provisioningProfiles:$id string $profile" "$options"
    done < "$tmp/bundles"
fi
if [ "$upload" -eq 1 ]; then
    plutil -replace destination -string upload "$options"
    echo "==> Exporting and uploading to App Store Connect"
else
    echo "==> Exporting"
fi
# Homebrew rsync on PATH breaks Xcode's IPA copy (it spawns the PATH rsync as openrsync's remote end), so system tools go first.
(
    PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
    export PATH
    xb -exportArchive \
        -archivePath "$archive" \
        -exportOptionsPlist "$options" \
        -exportPath "$export_path" \
        "$@"
)

# 6. Report.
echo
echo "Version: $version"
echo "Build:   $build"
echo "Archive: $archive"
if [ "$upload" -eq 1 ]; then
    echo "Uploaded to App Store Connect (processing takes a few minutes; the build then appears in TestFlight)."
else
    ipa=$(ls "$export_path"/*.ipa 2>/dev/null | head -n 1 || true)
    echo "IPA:     ${ipa:-"(none found in $export_path)"}"
fi
if [ "$bump" -eq 1 ]; then
    echo
    echo "Commit the bump: git commit project.yml -m \"Release $version ($build)\""
fi
