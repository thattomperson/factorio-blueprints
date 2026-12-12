#!/usr/bin/env bash
# Push the mod portal page (title, summary, description, tags, ...) from portal/ to mods.factorio.com.
# Usage: FACTORIO_API_KEY=... tools/portal-details.sh [mod-name]
# Needs an API key with the "ModPortal: Edit Mods" usage. API: https://wiki.factorio.com/Mod_details_API
set -euo pipefail

cd "$(dirname "$0")/.."
MOD="${1:-$(jq -r .name info.json)}"
DETAILS=portal/details.json
: "${FACTORIO_API_KEY:?FACTORIO_API_KEY is not set}"

args=(--form-string "mod=$MOD")
for field in title summary category license homepage source_url deprecated; do
  value=$(jq -r --arg f "$field" '.[$f] // empty | tostring' "$DETAILS")
  [ -n "$value" ] && args+=(--form-string "$field=$value")
done
while IFS= read -r tag; do
  [ -n "$tag" ] && args+=(--form-string "tags=$tag")
done < <(jq -r '.tags // [] | .[]' "$DETAILS")
[ -f portal/description.md ] && args+=(--form-string "description=$(cat portal/description.md)")
[ -f portal/faq.md ] && args+=(--form-string "faq=$(cat portal/faq.md)")

RESULT=$(curl -sS -H "Authorization: Bearer $FACTORIO_API_KEY" "${args[@]}" \
  https://mods.factorio.com/api/v2/mods/edit_details)
echo "$RESULT"
if [ "$(echo "$RESULT" | jq -r '.success // false')" != "true" ]; then
  if [ "$(echo "$RESULT" | jq -r '.error // empty')" = "Forbidden" ]; then
    echo "::error::The mod portal refused to edit the mod page. FACTORIO_API_KEY needs the \"ModPortal: Edit Mods\" usage."
  else
    echo "::error::Updating the mod portal page failed: $RESULT"
  fi
  exit 1
fi
