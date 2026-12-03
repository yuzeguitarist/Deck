#!/bin/sh
set -eu

if [ "${CONFIGURATION:-}" != "Release" ]; then
    exit 0
fi

if [ "${DEPLOYMENT_POSTPROCESSING:-}" != "YES" ] || \
   [ "${STRIP_INSTALLED_PRODUCT:-}" != "YES" ] || \
   [ "${STRIP_STYLE:-}" != "all" ] || \
   [ "${SWIFT_REFLECTION_METADATA_LEVEL:-}" != "all" ]; then
    echo "error: Release requires full stripping and nonempty Swift reflection metadata" >&2
    exit 1
fi

# Xcode generates dSYMs and strips symbols after this phase, then signs the app.
# Do not strip here: the unstripped binary is still the dSYM input.
/usr/bin/python3 -B "${SRCROOT}/Deck/.release-protection/scripts/macho_swift_scrub.py" \
    "${TARGET_BUILD_DIR}/${EXECUTABLE_PATH}" \
    --sources "${SRCROOT}/Deck" \
    --report "${TARGET_TEMP_DIR}/Deck-release-metadata.json"

exec /usr/bin/python3 -B "${SRCROOT}/Deck/.release-protection/scripts/macho_swift_scrub.py" \
    "${TARGET_BUILD_DIR}/${WRAPPER_NAME}" --audit-app --before-strip \
    --sources "${SRCROOT}/Deck" \
    --report "${TARGET_TEMP_DIR}/Deck-release-audit.json"
