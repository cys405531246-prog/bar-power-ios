#!/usr/bin/env bash
set -euo pipefail
# This runner contains only synthetic readings. No private user backups are used.
choose="$(xcrun simctl list devices available -j | python3 -c '
import sys,json
d=json.load(sys.stdin)["devices"]
pairs=[(k,x) for k,v in d.items() if "iOS-" in k for x in v if x["name"].startswith("iPhone")]
assert pairs, "No iPhone simulator installed"
print(max(pairs,key=lambda t:(t[0], "Pro" not in t[1]["name"], t[1]["name"]))[1]["udid"])')"
xcrun simctl boot "$choose" || true
mkdir -p preview
xcodebuild -project BarPower.xcodeproj -scheme BarPower -configuration Debug -destination "platform=iOS Simulator,id=$choose" -derivedDataPath sim-build CODE_SIGNING_ALLOWED=NO build > simulator.log 2>&1 || { tail -100 simulator.log; exit 1; }
xcrun simctl bootstatus "$choose" -b
xcrun simctl install "$choose" sim-build/Build/Products/Debug-iphonesimulator/BarPower.app
app=com.nightoffice.barpower
launch() {
    xcrun simctl launch --terminate-running-process "$choose" "$app" -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
    sleep 6
    xcrun simctl io "$choose" screenshot "preview/$1.png"
    xcrun simctl spawn "$choose" launchctl list | grep "$app" | grep -E '^[0-9]+' || { echo "App did not stay running"; exit 1; }
}
launch Welcome
xcrun simctl terminate "$choose" "$app"
container="$(xcrun simctl get_app_container "$choose" "$app" data)"
python3 - "$container" <<'PY'
from pathlib import Path
import json,uuid,sys,time
root=Path(sys.argv[1])/'Library'/'Application Support'/'BarPower'
root.mkdir(parents=True,exist_ok=True)
t=time.time()-978307200-60
reads=[]
for floor,value,usage in [('one',980,54),('two',88,39)]:
    for d in range(3,-1,-1):
        reads.append(dict(id=str(uuid.uuid4()),date=t-d*86400,floor=floor,balance=value+d*usage,source="manual"))
settings=dict(pricePerKWh=0.8,warningKWh=200,warningDays=3,urgentKWh=100,urgentDays=1,staleHours=72,notificationEnabled=False,openHour=19,closeHour=2,timeZoneIdentifier="Asia/Shanghai")
(root/'meter-book.json').write_text(json.dumps(dict(settings=settings,readings=reads,recharges=[])))
PY
launch Sample
xcrun simctl ui "$choose" appearance dark
sleep 2
xcrun simctl io "$choose" screenshot preview/Dark.png
xcrun simctl shutdown "$choose"
