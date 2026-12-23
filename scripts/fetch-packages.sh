#!/bin/bash
# Downloads the app's packages (Sparkle) before a build in CI, trying again
# when GitHub doesn't answer. A whole run used to fail over one such miss.
for try in 1 2 3 4; do
  xcodebuild -resolvePackageDependencies -project LocalMind.xcodeproj -scheme LocalMind && exit 0
  echo "Packages not fetched (try $try)."
  sleep $((try * 15))
done
exit 1
