# The Share-menu entries 微信流 ships.
#
# macOS builds that menu from signed extension bundles: one entry is one
# `.appex`, and the list is therefore fixed when the app is built. What the user
# chooses is which of these to keep — in 微信流's own 设置 → 入口, which writes the
# same pkd election System Settings → General → Login Items & Extensions →
# Sharing does.
#
# All eight run the same executable and tell themselves apart by DKShareAction,
# so adding an entry costs a row here and a pair of InfoPlist.strings — not a
# second copy of the import code.
#
# slot | appex name | bundle id suffix | DKShareAction | default display name
APP_BUNDLE_NAME="${APP_BUNDLE_NAME:-微信流.app}"
SHARE_SLOTS=(
	"Folder|WeChatBridgeShareFolder|ShareFolder|folder|导出 Markdown"
	"Haiyin|WeChatBridgeShareHaiyin|ShareHaiyin|haiyin|到海印处理"
	"Collection|WeChatBridgeShareCollection|ShareCollection|collect|分批收集到微信流"
	"Codex|WeChatBridgeShareCodex|ShareCodex|codex|发给 Codex"
	"ClaudeCode|WeChatBridgeShareClaudeCode|ShareClaudeCode|claudeCode|发给 Claude Code"
	"Agy|WeChatBridgeShareAgy|ShareAgy|agy|发给 agy"
	"Clipboard|WeChatBridgeShareClipboard|ShareClipboard|clipboard|复制到剪贴板"
	"Custom|WeChatBridgeShareCustom|ShareCustom|custom|发送到自定义"
)

# Optional artwork copied into each extension that has a bundled logo.
share_logo_name() {
	case "$1" in
		Codex) printf '%s' "04-chatgpt.png" ;;
		ClaudeCode) printf '%s' "03-claude.png" ;;
		Haiyin) printf '%s' "08-haiyin.png" ;;
	esac
}
