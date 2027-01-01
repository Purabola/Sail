# Sail's name tags, in one place: sourced by bundle.sh, bundle-redesign.sh, release.sh, appcast.sh
# and check-release-version.sh. Nothing else in scripts/ repeats them.
BUNDLE_ID="io.github.purabola.sail"
# The id of the published Sail. appcast.sh refuses any other: an update with another id is another app
# to macOS (site sign-ins, default browser and permissions are lost).
PUBLISHED_BUNDLE_ID="io.github.purabola.sail"
VERSION="0.2.1"                     # raise it for every release: the tag and the download are v<version>
UPDATE_REPO="Purabola/Sail"         # GitHub repo that holds the releases
FEED_URL="https://github.com/$UPDATE_REPO/releases/latest/download/appcast.xml"
# The last DMG that had no updater. Until a feed exists, a release must be above this build.
LAST_BUILD_WITHOUT_UPDATES=142
LAST_TAG_WITHOUT_UPDATES="v0.2.0"
