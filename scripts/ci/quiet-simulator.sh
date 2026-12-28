#!/bin/sh
# Boots a simulator without the system services no test needs, and waits until it is ready.
#
#   scripts/ci/quiet-simulator.sh <udid>
#
# A new simulator's first boot starts everything a new iPhone does: wallpapers and widgets are rendered, photos and mail
# analysed, Health, News, Fitness and the App Store set up. On a runner's 3 cores that never ends: the load average stood at 300
# to 500 for the whole half hour of a UX lab shard, and the app under test had a fraction of a core. launchd keeps the list of
# disabled services with the device (`simctl boot --disabledJob` is documented for this and disables nothing in Xcode 27.3), so only
# a device made for one job gets this. The services are disabled while the first boot is still coming up and the device restarts
# at once, before most of them have begun; the second boot does the rest of a first boot's work without them.
# Kept: SpringBoard, keyboard, network, Keychain, Photos' library, notifications, Live Activities and the accessibility and test
# services.
set -eu

udid=${1:?usage: $0 <udid>}
services="
amsaccountsd amsengagementd amsondevicestoraged and ap.adprivacyd ap.promotedcontentd appstorecomponentsd appstored apsd
assistantd assistant_service assistant_cdmd activityawardsd activitysharingd avatarsd bird bookdatastored businessservicesd
calaccessd chronod cloudd cloudphotod contacts.postersyncd corespeechd dataaccess.dataaccessd
devicemanagementclient.managedappsd email.maild exchangesyncd familycircled fileindexerd financed findmy.findmylocated
finhealthd fitcore fitcore.session fitnesscoachingd fitnessintelligenced followupd gamed gamesaved generativeexperiencesd
geoanalyticsd geod healthappd healthcontentd healthd healtheventsd healthrecordsd homed homeeventsd hybridsearchd icloudmailagent
icloudsubscriptionoptimizerd identityservicesd ids_simd imageplaygroundd intelligencecontextd intelligenceflowd
intelligenceplatformd intelligencetasksd itunescloudd itunesstored knowledgeconstructiond linkd managedappdistributiond
managedassetsd Maps.geocorrectiond Maps.mapspushd Maps.mapssyncd maps.destinationd mediaanalysisd mediaanalysisd.service
mediastream.mstreamd merchantd mlhostd mlruntimed modelcatalogd modelmanagerd musicd nanotimekitcompaniond naturallanguaged navd
newsd parsec-fbf parsecd passd peopled photoanalysisd photosface PosterBoard proactiveeventtrackerd progressd rapportd relatived
remindd replicatord routined Safari.SafeBrowsing.Service SafariBookmarksSyncAgent ScreenTimeAgent searchd sensorkitd sharingd
shazamd shazameventsd siriactionsd siriinferenced siriknowledged sleepd sociallayerd spotlightknowledged
spotlightknowledged.updater StatusKitAgent stickersd storekitd suggestd synapse.contentlinkingd textunderstandingd tipsd
translationd triald UsageTrackingAgent videosubscriptionsd voicebankingd weatherd
"

xcrun simctl boot "$udid"
# launchd answers a moment after the boot began.
for _ in $(seq 1 60); do xcrun simctl spawn "$udid" launchctl list > /dev/null 2>&1 && break; sleep 1; done
# shellcheck disable=SC2086 # service names, split on purpose
printf 'system/com.apple.%s\n' $services | xargs -P 6 -I {} xcrun simctl spawn "$udid" launchctl disable {} 2> /dev/null
xcrun simctl shutdown "$udid"
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" > /dev/null
echo "disabled $(xcrun simctl spawn "$udid" launchctl print-disabled system | grep -c '=> disabled') services on $udid" >&2
