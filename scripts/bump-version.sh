#!/usr/bin/env bash
# Bump MICS version consistently. Usage: bump-version.sh patch|minor|major|none
# Prints: <old> <new> <tag>
set -euo pipefail
bump="${1:-patch}"
old=$(sed -nE 's/^version = "([0-9]+\.[0-9]+\.[0-9]+)"/\1/p' engine/Cargo.toml | head -1)
[[ "$old" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || { echo "invalid current version: $old" >&2; exit 1; }
major=${BASH_REMATCH[1]}; minor=${BASH_REMATCH[2]}; patch=${BASH_REMATCH[3]}
case "$bump" in
  patch) patch=$((patch+1)) ;;
  minor) minor=$((minor+1)); patch=0 ;;
  major) major=$((major+1)); minor=0; patch=0 ;;
  none) ;;
  *) echo "unknown bump: $bump" >&2; exit 1 ;;
esac
new="$major.$minor.$patch"
if [ "$bump" != none ]; then
  build=$(sed -nE 's/^version: [^+]+\+([0-9]+).*/\1/p' pubspec.yaml | head -1); build=${build:-0}; build=$((build+1))
  perl -0pi -e "s/^version = \"$old\"/version = \"$new\"/m" engine/Cargo.toml shell/Cargo.toml
  perl -0pi -e "s/(name = \"(?:mics-engine|mics-shell)\"\nversion = )\"$old\"/\${1}\"$new\"/" engine/Cargo.lock shell/Cargo.lock
  perl -0pi -e "s/^version: $old\+[0-9]+/version: $new+$build/m" pubspec.yaml
  perl -0pi -e "s/!define VERSION \"$old\"/!define VERSION \"$new\"/g" installer/launcher.nsi installer/legacy.nsi
  perl -0pi -e "s/Assembly(File)?Version\(\"$old\.0\"\)/Assembly\${1}Version(\"$new.0\")/g" legacy/src/Program.cs
  perl -0pi -e "s/\\\$Version = '$old'/\\\$Version = '$new'/" scripts/make-legacy.ps1
  perl -0pi -e "s/\\\$Version = \"$old\.0\"/\\\$Version = \"$new.0\"/" scripts/make-shell-package.ps1
  perl -0pi -e "s/\"version\": \"$old\.0\"/\"version\": \"$new.0\"/" store/store.config.template.json
  [ -f store/store.config.json ] && perl -0pi -e "s/\"version\": \"$old\.0\"/\"version\": \"$new.0\"/" store/store.config.json || true
  perl -0pi -e "s/for MICS $old/for MICS $new/" THIRD-PARTY-NOTICES
  perl -0pi -e "s/pkg:generic\/mics\@$old/pkg:generic\/mics\@$new/" sbom.cdx.json
  perl -0pi -e "s/(\"name\": \"MICS\",\n\s*\"version\": )\"$old\"/\${1}\"$new\"/" sbom.cdx.json
fi
echo "$old $new v$new"
