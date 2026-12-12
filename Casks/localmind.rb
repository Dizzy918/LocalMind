# Homebrew cask for LocalMind.
#
# To publish your own tap:
#   1. Create a repo named `homebrew-localmind` (the `homebrew-` prefix is
#      required — the tap is then `<you>/localmind`).
#   2. Copy this file to `Casks/localmind.rb` in that repo.
#   3. After each release, update `version` and `sha256`: the release run's
#      summary prints both lines, ready to paste (the sha256 is also in the
#      `LocalMind.dmg.sha256` uploaded next to the DMG).
#
# Users then install with:
#   brew install --cask <you>/localmind/localmind
cask "localmind" do
  version "1.0.0"

  # The release DMG is universal (arm64 + x86_64): paste the value from the
  # release's LocalMind.dmg.sha256 here.
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/Dizzy918/LocalMind/releases/download/v#{version}/LocalMind.dmg"
  name "LocalMind"
  desc "Private, local-first AI assistant for macOS"
  homepage "https://github.com/Dizzy918/LocalMind"

  depends_on macos: ">= :sequoia"
  # Sparkle updates the app in place; this keeps `brew upgrade` from
  # reinstalling over it.
  auto_updates true

  app "LocalMind.app"

  zap trash: [
    "~/Library/Application Support/LocalMind",
    "~/Library/Caches/RS.LocalAIHelper",
    "~/Library/HTTPStorages/RS.LocalAIHelper",
    "~/Library/Preferences/RS.LocalAIHelper.plist",
    "~/Library/Saved Application State/RS.LocalAIHelper.savedState",
  ]
end
