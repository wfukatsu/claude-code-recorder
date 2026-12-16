cask "ccrec" do
  arch arm: "arm64", intel: "x86_64"

  version "1.6.0"
  sha256 arm:   :no_check,
         intel: :no_check

  url "https://github.com/wfukatsu/claude-code-recorder/releases/download/v#{version}/CCRec-#{version}-#{arch}.dmg"
  name "CCRec"
  desc "Native macOS app and CLI for recording Claude Code exchanges via ScalarDB"
  homepage "https://github.com/wfukatsu/claude-code-recorder"

  depends_on macos: ">= :sonoma"

  app "CCRec.app"
  binary "#{appdir}/CCRec.app/Contents/Resources/bin/ccrec"

  zap trash: [
    "~/Library/Preferences/dev.ccrec.app.plist",
    "~/Library/Caches/dev.ccrec.app",
  ]
end
